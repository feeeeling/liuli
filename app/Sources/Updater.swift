import AppKit
import ClipboardCore
import Foundation
import Observation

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
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.1"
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
            let current = SemanticVersion(currentVersionString) ?? SemanticVersion("0.5.1")!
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
