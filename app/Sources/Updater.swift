import AppKit
import ClipboardCore
import Foundation
import Observation

enum LocalSigningIdentity {
    static let certificateName = "Liuli Developer"
    static let bundleIdentifier = "app.liuli.desktop"

    struct SigningTarget {
        let identity: String
        let keychainPath: String?
    }

    static func ensureSigningTarget() -> SigningTarget {
        if ProcessInfo.processInfo.environment["CI"] == "true" {
            return SigningTarget(identity: "-", keychainPath: nil)
        }
        if hasCodeSigningIdentity(named: certificateName, keychainPath: nil, validOnly: true) {
            return SigningTarget(identity: certificateName, keychainPath: nil)
        }

        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let dir = home.appendingPathComponent(".liuli/signing", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let keyPath = dir.appendingPathComponent("liuli.key").path
        let crtPath = dir.appendingPathComponent("liuli.crt").path
        let p12Path = dir.appendingPathComponent("liuli.p12").path
        let cnfPath = dir.appendingPathComponent("codesign.cnf").path
        let pwURL = dir.appendingPathComponent("keychain.pw")
        let kcPath = dir.appendingPathComponent("liuli-signing.keychain-db").path
        let openssl = ProcessInfo.processInfo.environment["OPENSSL_BIN"] ?? "/usr/bin/openssl"

        let kcPassword: String
        if let existing = (try? String(contentsOf: pwURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty
        {
            kcPassword = existing
        } else {
            let generated = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.prefix(16)
            kcPassword = String(generated)
            try? Data(kcPassword.utf8).write(to: pwURL, options: .atomic)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pwURL.path)

        if !nonEmptyFile(atPath: keyPath) {
            guard runQuiet(executable: openssl, arguments: ["genrsa", "-out", keyPath, "2048"]) == 0 else {
                return SigningTarget(identity: "-", keychainPath: nil)
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)

        var needCert = !nonEmptyFile(atPath: crtPath) || !nonEmptyFile(atPath: p12Path)
        if !needCert && !certHasCodeSigningExtension(openssl: openssl, crtPath: crtPath) {
            needCert = true
            try? fm.removeItem(atPath: kcPath)
        }

        if needCert {
            let cnf = """
            [req]
            distinguished_name = dn
            x509_extensions = v3_codesign
            prompt = no
            [dn]
            CN = Liuli Developer
            O = Liuli
            [v3_codesign]
            basicConstraints = critical,CA:FALSE
            keyUsage = critical,digitalSignature
            extendedKeyUsage = critical,codeSigning
            """
            try? Data(cnf.utf8).write(to: URL(fileURLWithPath: cnfPath), options: .atomic)
            defer { try? fm.removeItem(atPath: cnfPath) }

            guard runQuiet(
                executable: openssl,
                arguments: ["req", "-new", "-x509", "-key", keyPath, "-sha256", "-days", "3650", "-out", crtPath, "-config", cnfPath]
            ) == 0 else {
                return SigningTarget(identity: "-", keychainPath: nil)
            }

            guard runQuiet(
                executable: openssl,
                arguments: [
                    "pkcs12", "-export", "-out", p12Path,
                    "-inkey", keyPath, "-in", crtPath,
                    "-passout", "pass:liuli", "-name", certificateName,
                ]
            ) == 0 else {
                return SigningTarget(identity: "-", keychainPath: nil)
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12Path)

        if !nonEmptyFile(atPath: kcPath) {
            guard runQuiet(executable: "/usr/bin/security", arguments: ["create-keychain", "-p", kcPassword, kcPath]) == 0 else {
                return SigningTarget(identity: "-", keychainPath: nil)
            }
        }
        _ = runQuiet(executable: "/usr/bin/security", arguments: ["set-keychain-settings", kcPath])
        guard runQuiet(executable: "/usr/bin/security", arguments: ["unlock-keychain", "-p", kcPassword, kcPath]) == 0 else {
            return SigningTarget(identity: "-", keychainPath: nil)
        }

        if !hasCodeSigningIdentity(named: certificateName, keychainPath: kcPath, validOnly: false) {
            _ = runQuiet(
                executable: "/usr/bin/security",
                arguments: ["import", p12Path, "-k", kcPath, "-P", "liuli", "-T", "/usr/bin/codesign"]
            )
            _ = runQuiet(
                executable: "/usr/bin/security",
                arguments: ["set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", kcPassword, kcPath]
            )
        }

        if hasCodeSigningIdentity(named: certificateName, keychainPath: kcPath, validOnly: false) {
            return SigningTarget(identity: certificateName, keychainPath: kcPath)
        }
        return SigningTarget(identity: "-", keychainPath: nil)
    }

    static func resignBundlePreservingTCC(at appURL: URL) throws {
        _ = runQuiet(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", appURL.path]
        )

        let target = ensureSigningTarget()
        var signed = false
        if target.identity != "-" {
            var args = ["--force"]
            if let kc = target.keychainPath {
                args.append(contentsOf: ["--keychain", kc])
            }
            args.append(contentsOf: [
                "--sign", target.identity,
                "--identifier", bundleIdentifier,
                "--timestamp=none", appURL.path,
            ])
            signed = runQuiet(executable: "/usr/bin/codesign", arguments: args) == 0
        }
        if !signed {
            guard runQuiet(
                executable: "/usr/bin/codesign",
                arguments: [
                    "--force", "--sign", "-",
                    "--identifier", bundleIdentifier,
                    "--timestamp=none", appURL.path,
                ]
            ) == 0 else {
                throw UpdateVerificationError.swapFailed("无法对更新包完成本地代码签名。")
            }
        }
        guard runQuiet(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", appURL.path]
        ) == 0 else {
            throw UpdateVerificationError.swapFailed("更新包本地签名校验未通过。")
        }
    }

    private static func nonEmptyFile(atPath path: String) -> Bool {
        if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber {
            return size.int64Value > 0
        }
        return false
    }

    private static func certHasCodeSigningExtension(openssl: String, crtPath: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: openssl)
        proc.arguments = ["x509", "-in", crtPath, "-noout", "-text"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8)
            else { return false }
            return text.contains("Code Signing")
        } catch {
            return false
        }
    }

    private static func hasCodeSigningIdentity(named name: String, keychainPath: String?, validOnly: Bool) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        var args = ["find-identity"]
        if validOnly { args.append("-v") }
        args.append(contentsOf: ["-p", "codesigning"])
        if let keychainPath { args.append(keychainPath) }
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8)
            else { return false }
            return text.contains(name)
        } catch {
            return false
        }
    }

    @discardableResult
    static func runQuiet(executable: String, arguments: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }
}

@MainActor
@Observable
final class AppUpdater {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseDescriptor)
        case downloading
        case verifying
        case installing
        case failed(String)
    }

    var phase: Phase = .idle
    var statusMessage: String

    let currentVersionString: String
    private let repo: String

    init() {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.0"
        self.currentVersionString = version
        self.repo = ProcessInfo.processInfo.environment["LIULI_REPO"] ?? "feeeeling/liuli"
        self.statusMessage = "当前版本 v\(version)"
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .idle, .upToDate, .available, .failed:
            return false
        }
    }

    var availableRelease: ReleaseDescriptor? {
        if case .available(let release) = phase {
            return release
        }
        return lastDetectedRelease
    }

    private var lastDetectedRelease: ReleaseDescriptor?

    func checkForUpdates() async {
        guard !isBusy else { return }
        phase = .checking
        statusMessage = "正在检查 GitHub 最新版本…"
        do {
            guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
                throw UpdateVerificationError.invalidReleasePayload
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Liuli-Updater/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                throw NSError(
                    domain: "LiuliUpdater",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "检查更新失败（HTTP \(http.statusCode)）"]
                )
            }
            let release = try ReleaseDescriptor.parse(gitHubReleaseData: data)
            let current = SemanticVersion(currentVersionString) ?? SemanticVersion("0.5.0")!
            if release.version > current {
                lastDetectedRelease = release
                phase = .available(release)
                statusMessage = "发现新版本 v\(release.version)"
            } else {
                lastDetectedRelease = nil
                phase = .upToDate
                statusMessage = "已是最新版本（v\(currentVersionString)）"
            }
        } catch {
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
        }
    }

    func installUpdate() async {
        guard !isBusy else { return }
        guard let release = lastDetectedRelease else {
            await checkForUpdates()
            return
        }
        guard let zipAsset = release.macZipAsset else {
            let msg = UpdateVerificationError.missingMacAsset.localizedDescription
            phase = .failed(msg)
            statusMessage = msg
            return
        }
        guard let sumsAsset = release.checksumAsset else {
            let msg = UpdateVerificationError.missingChecksumAsset.localizedDescription
            phase = .failed(msg)
            statusMessage = msg
            return
        }

        let targetAppURL = Bundle.main.bundleURL
        guard targetAppURL.pathExtension == "app" else {
            let msg = "当前为命令行调试运行模式，请前往 GitHub Release 下载正式 .app 安装包。"
            phase = .failed(msg)
            statusMessage = msg
            return
        }
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            let msg = "当前应用所在目录（\(parentDir.path)）不可写，请先将 琉璃.app 移至「应用程序」目录后再更新。"
            phase = .failed(msg)
            statusMessage = msg
            return
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("liuli-update-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            phase = .downloading
            statusMessage = "正在下载校验清单与 v\(release.version) 安装包…"

            var sumsReq = URLRequest(url: sumsAsset.downloadURL)
            sumsReq.timeoutInterval = 30
            sumsReq.setValue("Liuli-Updater/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
            let (sumsData, sumsResp) = try await URLSession.shared.data(for: sumsReq)
            if let http = sumsResp as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                throw NSError(
                    domain: "LiuliUpdater",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "下载 SHA256SUMS.txt 失败（HTTP \(http.statusCode)）"]
                )
            }
            let manifestText = String(data: sumsData, encoding: .utf8) ?? ""

            var zipReq = URLRequest(url: zipAsset.downloadURL)
            zipReq.timeoutInterval = 300
            zipReq.setValue("Liuli-Updater/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
            let (downloadedTempURL, zipResp) = try await URLSession.shared.download(for: zipReq)
            if let http = zipResp as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                throw NSError(
                    domain: "LiuliUpdater",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "下载安装包失败（HTTP \(http.statusCode)）"]
                )
            }

            let safeName = SHA256Manifest.normalizeAssetName(zipAsset.name)
            let zipURL = workDir.appendingPathComponent(safeName.isEmpty ? "Liuli-macos.zip" : safeName)
            try FileManager.default.moveItem(at: downloadedTempURL, to: zipURL)

            phase = .verifying
            statusMessage = "正在校验 SHA-256 并解压重签（保留系统权限）…"

            let extractedAppURL = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                _ = try SHA256Manifest.verify(
                    fileURL: zipURL,
                    assetName: zipAsset.name,
                    manifestText: manifestText
                )

                let extractRoot = workDir.appendingPathComponent("extracted", isDirectory: true)
                try FileManager.default.createDirectory(at: extractRoot, withIntermediateDirectories: true)
                let unzipCode = LocalSigningIdentity.runQuiet(
                    executable: "/usr/bin/ditto",
                    arguments: ["-x", "-k", zipURL.path, extractRoot.path]
                )
                guard unzipCode == 0 else {
                    throw UpdateVerificationError.incompleteAppBundle("解压安装包失败")
                }

                let preferred = extractRoot.appendingPathComponent("Liuli.app", isDirectory: true)
                let candidateURL: URL
                if FileManager.default.fileExists(atPath: preferred.path) {
                    candidateURL = preferred
                } else if let found = (try? FileManager.default.contentsOfDirectory(
                    at: extractRoot,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ))?.first(where: { $0.pathExtension.lowercased() == "app" }) {
                    candidateURL = found
                } else {
                    throw UpdateVerificationError.incompleteAppBundle("未找到 Liuli.app")
                }

                try BundleSwapper.validateCandidateBundle(at: candidateURL, requireBundledNode: true)
                try LocalSigningIdentity.resignBundlePreservingTCC(at: candidateURL)
                return candidateURL
            }.value

            phase = .installing
            statusMessage = "校验通过，正在原子替换并重启琉璃…"

            try await Task.detached(priority: .userInitiated) {
                try BundleSwapper.atomicReplace(
                    targetAppURL: targetAppURL,
                    with: extractedAppURL,
                    requireBundledNode: true
                )
            }.value

            try? FileManager.default.removeItem(at: workDir)
            relaunchInstalledApp(at: targetAppURL)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
        }
    }

    func openReleasePage() {
        guard let url = availableRelease?.htmlURL
            ?? URL(string: "https://github.com/\(repo)/releases/latest")
        else { return }
        NSWorkspace.shared.open(url)
    }

    private func relaunchInstalledApp(at appURL: URL) {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            #"for _ in $(seq 1 100); do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done; /usr/bin/open "$2""#,
            "--",
            pid,
            appURL.path,
        ]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
        NSApp.terminate(nil)
    }
}
