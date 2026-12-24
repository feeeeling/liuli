import CryptoKit
import Foundation
import Security

public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let numbers: [Int]
    public let prerelease: String

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }
        let pieces = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = String(pieces[0])
        let pre = pieces.count > 1 ? String(pieces[1]) : ""
        let segs = core.split(separator: ".", omittingEmptySubsequences: false)
        guard !segs.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(segs.count)
        for seg in segs {
            guard !seg.isEmpty, seg.allSatisfy(\.isASCIIWholeNumber), let val = Int(seg) else {
                return nil
            }
            nums.append(val)
        }
        self.numbers = nums
        self.prerelease = pre
    }

    public var description: String {
        let base = numbers.map(String.init).joined(separator: ".")
        return prerelease.isEmpty ? base : "\(base)-\(prerelease)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.numbers.count, rhs.numbers.count)
        for idx in 0 ..< count {
            let a = idx < lhs.numbers.count ? lhs.numbers[idx] : 0
            let b = idx < rhs.numbers.count ? rhs.numbers[idx] : 0
            if a != b { return a < b }
        }
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false } // release > prerelease
        if rhs.prerelease.isEmpty { return true }
        return lhs.prerelease < rhs.prerelease
    }
}

private extension Character {
    var isASCIIWholeNumber: Bool {
        guard let ascii = asciiValue else { return false }
        return ascii >= 48 && ascii <= 57
    }
}

public enum UpdateVerificationError: LocalizedError, Equatable, Sendable {
    case invalidReleasePayload
    case missingMacAsset
    case missingChecksumAsset
    case emptyOrInvalidManifest
    case missingChecksumEntry(String)
    case checksumMismatch(expected: String, actual: String)
    case incompleteAppBundle(String)
    case swapFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidReleasePayload:
            return "GitHub Release 版本信息格式无效。"
        case .missingMacAsset:
            return "该版本未提供 macOS 预编译安装包。"
        case .missingChecksumAsset:
            return "该版本缺少 SHA256SUMS.txt 校验清单，已取消自动更新。"
        case .emptyOrInvalidManifest:
            return "SHA256SUMS.txt 校验清单为空或格式无效。"
        case .missingChecksumEntry(let name):
            return "校验清单中缺少 \(name) 的 SHA-256 记录。"
        case .checksumMismatch(let expected, let actual):
            return "安装包 SHA-256 校验未通过（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）。"
        case .incompleteAppBundle(let detail):
            return "更新包结构不完整（\(detail)），已保留当前版本。"
        case .swapFailed(let detail):
            return "应用替换失败并已回滚到原版本：\(detail)"
        }
    }
}

public struct ReleaseAssetDescriptor: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let size: Int64

    public init(name: String, downloadURL: URL, size: Int64) {
        self.name = name
        self.downloadURL = downloadURL
        self.size = size
    }
}

public struct ReleaseDescriptor: Equatable, Sendable {
    public let tag: String
    public let version: SemanticVersion
    public let htmlURL: URL
    public let notesSummary: String
    public let macZipAsset: ReleaseAssetDescriptor?
    public let macDeltaAssets: [String: ReleaseAssetDescriptor]
    public let checksumAsset: ReleaseAssetDescriptor?

    public func preferredMacAsset(localNodeVersion: String?) -> (asset: ReleaseAssetDescriptor, isDelta: Bool)? {
        if let raw = localNodeVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let lower = raw.lowercased()
            let key = lower.hasPrefix("v") ? lower : "v\(lower)"
            if let delta = macDeltaAssets[key] {
                return (delta, true)
            }
        }
        if let full = macZipAsset {
            return (full, false)
        }
        return nil
    }

    public static func parse(gitHubReleaseData: Data) throws -> ReleaseDescriptor {
        guard let obj = try? JSONSerialization.jsonObject(with: gitHubReleaseData) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let version = SemanticVersion(tag)
        else {
            throw UpdateVerificationError.invalidReleasePayload
        }

        let htmlString = (obj["html_url"] as? String) ?? "https://github.com/feeeeling/liuli/releases/latest"
        let htmlURL = URL(string: htmlString) ?? URL(string: "https://github.com/feeeeling/liuli/releases")!
        let rawBody = (obj["body"] as? String) ?? ""
        let notesSummary = summarizeNotes(rawBody)

        let rawAssets = (obj["assets"] as? [[String: Any]]) ?? []
        var parsedAssets: [ReleaseAssetDescriptor] = []
        for item in rawAssets {
            guard let name = item["name"] as? String,
                  let urlStr = item["browser_download_url"] as? String,
                  let url = URL(string: urlStr)
            else { continue }
            let size = (item["size"] as? NSNumber)?.int64Value ?? 0
            parsedAssets.append(ReleaseAssetDescriptor(name: name, downloadURL: url, size: size))
        }

        let deltaPrefix = "liuli-delta-macos-arm64-node-"
        var deltaMap: [String: ReleaseAssetDescriptor] = [:]
        for asset in parsedAssets {
            let lower = asset.name.lowercased()
            if lower.hasPrefix(deltaPrefix), lower.hasSuffix(".zip") {
                let start = lower.index(lower.startIndex, offsetBy: deltaPrefix.count)
                let end = lower.index(lower.endIndex, offsetBy: -4)
                if start < end {
                    let nodeVer = String(lower[start ..< end])
                    let normalized = nodeVer.hasPrefix("v") ? nodeVer : "v\(nodeVer)"
                    deltaMap[normalized] = asset
                }
            }
        }

        let macZip = parsedAssets.first { $0.name.lowercased() == "liuli-macos-arm64.zip" }
            ?? parsedAssets.first {
                let lower = $0.name.lowercased()
                return lower.hasSuffix(".zip") && lower.contains("liuli") && !lower.contains("windows") && !lower.contains("delta")
            }
        let checksum = parsedAssets.first { $0.name.lowercased() == "sha256sums.txt" }

        return ReleaseDescriptor(
            tag: tag,
            version: version,
            htmlURL: htmlURL,
            notesSummary: notesSummary,
            macZipAsset: macZip,
            macDeltaAssets: deltaMap,
            checksumAsset: checksum
        )
    }

    private static func summarizeNotes(_ body: String) -> String {
        let lines = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("# ") }
        let joined = lines.joined(separator: "\n")
        if joined.count > 480 {
            return String(joined.prefix(480)) + "…"
        }
        return joined
    }
}

public enum SHA256Manifest {
    public static func normalizeAssetName(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("*") {
            cleaned.removeFirst()
        }
        let normalized = cleaned.replacingOccurrences(of: "\\", with: "/")
        return (normalized as NSString).lastPathComponent
    }

    public static func parse(_ text: String) -> [String: String] {
        var map: [String: String] = [:]
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true) {
                $0 == " " || $0 == "\t"
            }
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
            let name = normalizeAssetName(String(parts[1]))
            if !name.isEmpty {
                map[name] = hash
            }
        }
        return map
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    public static func verify(fileURL: URL, assetName: String, manifestText: String) throws -> String {
        let map = parse(manifestText)
        guard !map.isEmpty else {
            throw UpdateVerificationError.emptyOrInvalidManifest
        }
        let key = normalizeAssetName(assetName)
        guard let expected = map[key] else {
            throw UpdateVerificationError.missingChecksumEntry(key)
        }
        let actual = try sha256Hex(of: fileURL)
        guard actual == expected else {
            throw UpdateVerificationError.checksumMismatch(expected: expected, actual: actual)
        }
        return actual
    }
}

public enum LocalNodeRuntime {
    public static func detectVersion(in appURL: URL) -> String? {
        let fm = FileManager.default
        let runtimeDir = appURL.appendingPathComponent("Contents/Resources/runtime", isDirectory: true)
        let nodeURL = runtimeDir.appendingPathComponent("node")
        guard fm.isExecutableFile(atPath: nodeURL.path) else { return nil }
        let markerURL = runtimeDir.appendingPathComponent("node-version.txt")
        if let raw = try? String(contentsOf: markerURL, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidNodeVersion(trimmed) {
                return trimmed
            }
        }
        let proc = Process()
        proc.executableURL = nodeURL
        proc.arguments = ["-v"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  isValidNodeVersion(out)
            else { return nil }
            return out
        } catch {
            return nil
        }
    }

    private static func isValidNodeVersion(_ value: String) -> Bool {
        guard value.hasPrefix("v") || value.hasPrefix("V") else { return false }
        return SemanticVersion(value) != nil
    }
}

public enum BundleSwapper {
    public static func hydrateBundledRuntimeIfNeeded(
        into candidateAppURL: URL,
        from installedAppURL: URL
    ) throws {
        let fm = FileManager.default
        let candidateRuntimeDir = candidateAppURL.appendingPathComponent("Contents/Resources/runtime", isDirectory: true)
        let candidateNodeURL = candidateRuntimeDir.appendingPathComponent("node")
        if fm.isExecutableFile(atPath: candidateNodeURL.path) {
            return
        }
        let sourceNodeURL = installedAppURL.appendingPathComponent("Contents/Resources/runtime/node")
        guard fm.isExecutableFile(atPath: sourceNodeURL.path) else {
            throw UpdateVerificationError.incompleteAppBundle("本地缺少可复用的 Node 运行时")
        }
        try fm.createDirectory(at: candidateRuntimeDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: candidateNodeURL.path) {
            try fm.removeItem(at: candidateNodeURL)
        }
        try fm.copyItem(at: sourceNodeURL, to: candidateNodeURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: candidateNodeURL.path)
    }

    public static func validateCandidateBundle(at appURL: URL, requireBundledNode: Bool = false) throws {
        let fm = FileManager.default
        let exePath = appURL.appendingPathComponent("Contents/MacOS/Liuli").path
        guard fm.isExecutableFile(atPath: exePath) else {
            throw UpdateVerificationError.incompleteAppBundle("缺少可执行文件 Contents/MacOS/Liuli")
        }
        let plistPath = appURL.appendingPathComponent("Contents/Info.plist").path
        guard nonEmptyFile(atPath: plistPath) else {
            throw UpdateVerificationError.incompleteAppBundle("缺少 Contents/Info.plist")
        }
        let daemonPath = appURL.appendingPathComponent("Contents/Resources/daemon/index.mjs").path
        guard nonEmptyFile(atPath: daemonPath) else {
            throw UpdateVerificationError.incompleteAppBundle("缺少 daemon/index.mjs")
        }
        let mathBundleURL = appURL.appendingPathComponent("Contents/Resources/SwiftMath_SwiftMath.bundle")
        guard hasMathFont(in: mathBundleURL) else {
            throw UpdateVerificationError.incompleteAppBundle("缺少 SwiftMath 数学字体资源")
        }
        if requireBundledNode {
            let nodePath = appURL.appendingPathComponent("Contents/Resources/runtime/node").path
            guard fm.isExecutableFile(atPath: nodePath) else {
                throw UpdateVerificationError.incompleteAppBundle("缺少内置 Node 运行时")
            }
        }
    }

    public static func atomicReplace(
        targetAppURL: URL,
        with candidateAppURL: URL,
        requireBundledNode: Bool = false,
        consumeCandidate: Bool = false,
        moveItem: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) throws {
        try validateCandidateBundle(at: candidateAppURL, requireBundledNode: requireBundledNode)
        let fm = FileManager.default
        let parentDir = targetAppURL.deletingLastPathComponent()
        let stageDir = parentDir.appendingPathComponent(".liuli-upgrade-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)

        let stagedCandidate = stageDir.appendingPathComponent("Liuli.app")
        let backupURL = stageDir.appendingPathComponent("previous.app")

        do {
            if consumeCandidate {
                do {
                    try fm.moveItem(at: candidateAppURL, to: stagedCandidate)
                } catch {
                    try dittoCopy(from: candidateAppURL, to: stagedCandidate)
                }
            } else {
                try dittoCopy(from: candidateAppURL, to: stagedCandidate)
            }
        } catch {
            try? fm.removeItem(at: stageDir)
            throw UpdateVerificationError.swapFailed(error.localizedDescription)
        }

        let hadExisting = fm.fileExists(atPath: targetAppURL.path)
        if hadExisting {
            do {
                try fm.moveItem(at: targetAppURL, to: backupURL)
            } catch {
                try? fm.removeItem(at: stageDir)
                throw UpdateVerificationError.swapFailed(error.localizedDescription)
            }
        }

        do {
            try moveItem(stagedCandidate, targetAppURL)
        } catch {
            if hadExisting, !fm.fileExists(atPath: targetAppURL.path), fm.fileExists(atPath: backupURL.path) {
                try? fm.moveItem(at: backupURL, to: targetAppURL)
            }
            try? fm.removeItem(at: stageDir)
            throw UpdateVerificationError.swapFailed(error.localizedDescription)
        }

        try? fm.removeItem(at: stageDir)
    }

    private static func dittoCopy(from sourceURL: URL, to destinationURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = [sourceURL.path, destinationURL.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw UpdateVerificationError.incompleteAppBundle("ditto 复制安装包失败（状态码 \(proc.terminationStatus)）")
        }
    }

    private static func nonEmptyFile(atPath path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber
        else { return false }
        return size.int64Value > 0
    }

    private static func hasMathFont(in bundleURL: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "latinmodern-math.otf" {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               (values.fileSize ?? 0) > 0
            {
                return true
            }
        }
        return false
    }
}

public enum LocalSigningIdentity {
    public static let certificateName = "Liuli Developer"
    public static let bundleIdentifier = "app.liuli.desktop"

    public struct SigningTarget: Equatable, Sendable {
        public let identity: String
        public let keychainPath: String?
        public let certificateSHA1: String?
    }

    public static func ensureSigningTarget(
        signingDirectory: URL? = nil,
        ignoreCI: Bool = false
    ) -> SigningTarget {
        if !ignoreCI, ProcessInfo.processInfo.environment["CI"] == "true" {
            return SigningTarget(identity: "-", keychainPath: nil, certificateSHA1: nil)
        }

        let fm = FileManager.default
        let dir = signingDirectory ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".liuli/signing", isDirectory: true)
        let kcPath = dir.appendingPathComponent("liuli-signing.keychain-db").path
        let loginKeychainPath = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains/login.keychain-db").path

        if signingDirectory == nil,
           !fm.fileExists(atPath: kcPath),
           nonEmptyFile(atPath: loginKeychainPath),
           let loginSHA1 = findIdentitySHA1(named: certificateName, keychainPath: loginKeychainPath, validOnly: true)
        {
            return SigningTarget(identity: certificateName, keychainPath: loginKeychainPath, certificateSHA1: loginSHA1)
        }

        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let keyPath = dir.appendingPathComponent("liuli.key").path
        let crtPath = dir.appendingPathComponent("liuli.crt").path
        let p12Path = dir.appendingPathComponent("liuli.p12").path
        let cnfPath = dir.appendingPathComponent("codesign.cnf").path
        let pwURL = dir.appendingPathComponent("keychain.pw")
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
                unregisterKeychainFromUserSearchList(kcPath)
                return SigningTarget(identity: "-", keychainPath: nil, certificateSHA1: nil)
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)

        var needCert = !nonEmptyFile(atPath: crtPath) || !nonEmptyFile(atPath: p12Path)
        if !needCert && !certHasCodeSigningExtension(openssl: openssl, crtPath: crtPath) {
            needCert = true
            _ = runQuiet(executable: "/usr/bin/security", arguments: ["delete-keychain", kcPath])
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
                unregisterKeychainFromUserSearchList(kcPath)
                return SigningTarget(identity: "-", keychainPath: nil, certificateSHA1: nil)
            }

            guard runQuiet(
                executable: openssl,
                arguments: [
                    "pkcs12", "-export", "-out", p12Path,
                    "-inkey", keyPath, "-in", crtPath,
                    "-passout", "pass:liuli", "-name", certificateName,
                ]
            ) == 0 else {
                unregisterKeychainFromUserSearchList(kcPath)
                return SigningTarget(identity: "-", keychainPath: nil, certificateSHA1: nil)
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12Path)

        // CRITICAL: Always unlock BEFORE calling set-keychain-settings. Calling set-keychain-settings
        // on a locked keychain triggers an interactive SecurityAgent password dialog.
        // If unlocking fails (e.g. password out of sync or corrupted keychain), rebuild the keychain
        // from liuli.p12 so the exact same certificate SHA-1 (and TCC grants) is preserved silently.
        var keychainUnlocked = false
        if nonEmptyFile(atPath: kcPath),
           runQuiet(executable: "/usr/bin/security", arguments: ["unlock-keychain", "-p", kcPassword, kcPath]) == 0
        {
            keychainUnlocked = true
        }
        if !keychainUnlocked {
            _ = runQuiet(executable: "/usr/bin/security", arguments: ["delete-keychain", kcPath])
            try? fm.removeItem(atPath: kcPath)
            if runQuiet(executable: "/usr/bin/security", arguments: ["create-keychain", "-p", kcPassword, kcPath]) == 0,
               runQuiet(executable: "/usr/bin/security", arguments: ["unlock-keychain", "-p", kcPassword, kcPath]) == 0
            {
                keychainUnlocked = true
            }
        }
        guard keychainUnlocked else {
            unregisterKeychainFromUserSearchList(kcPath)
            return SigningTarget(identity: "-", keychainPath: nil, certificateSHA1: nil)
        }

        _ = runQuiet(executable: "/usr/bin/security", arguments: ["set-keychain-settings", kcPath])
        registerKeychainInUserSearchList(kcPath)

        if findIdentitySHA1(named: certificateName, keychainPath: kcPath, validOnly: false) == nil {
            _ = runQuiet(
                executable: "/usr/bin/security",
                arguments: ["import", p12Path, "-k", kcPath, "-P", "liuli", "-T", "/usr/bin/codesign"]
            )
        }
        _ = runQuiet(
            executable: "/usr/bin/security",
            arguments: ["set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", kcPassword, kcPath]
        )

        let canonicalKcPath = URL(fileURLWithPath: kcPath).resolvingSymlinksInPath().path
        if let kcSHA1 = findIdentitySHA1(named: certificateName, keychainPath: canonicalKcPath, validOnly: false)
            ?? certificateSHA1FromFile(openssl: openssl, crtPath: crtPath)
        {
            return SigningTarget(identity: certificateName, keychainPath: canonicalKcPath, certificateSHA1: kcSHA1)
        }
        unregisterKeychainFromUserSearchList(kcPath)
        return SigningTarget(identity: "-", keychainPath: nil, certificateSHA1: nil)
    }

    public static func resignBundlePreservingTCC(
        at appURL: URL,
        signingDirectory: URL? = nil,
        ignoreCI: Bool = false
    ) throws {
        _ = runQuiet(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", appURL.path]
        )

        let bundledNodeURL = appURL.appendingPathComponent("Contents/Resources/runtime/node")
        if FileManager.default.isExecutableFile(atPath: bundledNodeURL.path),
           runQuiet(executable: "/usr/bin/codesign", arguments: ["--verify", "--strict", bundledNodeURL.path]) != 0
        {
            _ = runQuiet(
                executable: "/usr/bin/codesign",
                arguments: ["--force", "--sign", "-", "--timestamp=none", bundledNodeURL.path]
            )
        }

        let target = ensureSigningTarget(signingDirectory: signingDirectory, ignoreCI: ignoreCI)
        var signed = false
        if target.identity != "-", let sha1 = target.certificateSHA1, sha1.count == 40 {
            let requirement = "=designated => identifier \"\(bundleIdentifier)\" and certificate leaf = H\"\(sha1)\""
            var args = ["--force"]
            if let kc = target.keychainPath {
                args.append(contentsOf: ["--keychain", kc])
            }
            args.append(contentsOf: [
                "--sign", target.identity,
                "--identifier", bundleIdentifier,
                "--requirements", requirement,
                "--timestamp=none", appURL.path,
            ])
            signed = runQuiet(executable: "/usr/bin/codesign", arguments: args) == 0
                && verifyDesignatedRequirement(at: appURL)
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
            guard verifyDesignatedRequirement(at: appURL) else {
                throw UpdateVerificationError.swapFailed("更新包本地签名或 Designated Requirement 校验未通过。")
            }
        }
    }

    public static func verifyDesignatedRequirement(at appURL: URL) -> Bool {
        guard runQuiet(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--verbose=4", "--deep", "--strict", appURL.path]
        ) == 0 else {
            return false
        }
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode
        else {
            return false
        }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess,
              let designatedReq = requirement
        else {
            return false
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidityWithErrors(code, flags, designatedReq, nil) == errSecSuccess
    }

    public static func currentUserKeychainSearchList() -> [String] {
        guard let out = captureStdout(executable: "/usr/bin/security", arguments: ["list-keychains", "-d", "user"]) else {
            return []
        }
        return out
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .compactMap { line -> String? in
                guard !line.isEmpty else { return nil }
                if line.hasPrefix("\""), line.hasSuffix("\""), line.count >= 2 {
                    return String(line.dropFirst().dropLast())
                }
                return line
            }
    }

    public static func setUserKeychainSearchList(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        _ = runQuiet(executable: "/usr/bin/security", arguments: ["list-keychains", "-d", "user", "-s"] + paths)
    }

    private static func registerKeychainInUserSearchList(_ kcPath: String) {
        let canonical = URL(fileURLWithPath: kcPath).resolvingSymlinksInPath().path
        var current = currentUserKeychainSearchList()
        if !current.contains(kcPath) && !current.contains(canonical) {
            current.append(canonical)
            setUserKeychainSearchList(current)
        }
    }

    private static func unregisterKeychainFromUserSearchList(_ kcPath: String) {
        let canonical = URL(fileURLWithPath: kcPath).resolvingSymlinksInPath().path
        let current = currentUserKeychainSearchList()
        let filtered = current.filter { $0 != kcPath && $0 != canonical }
        if filtered.count != current.count, !filtered.isEmpty {
            setUserKeychainSearchList(filtered)
        }
    }

    private static func nonEmptyFile(atPath path: String) -> Bool {
        if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber {
            return size.int64Value > 0
        }
        return false
    }

    private static func certHasCodeSigningExtension(openssl: String, crtPath: String) -> Bool {
        guard let text = captureStdout(executable: openssl, arguments: ["x509", "-in", crtPath, "-noout", "-text"]) else {
            return false
        }
        return text.contains("Code Signing")
    }

    private static func certificateSHA1FromFile(openssl: String, crtPath: String) -> String? {
        guard let text = captureStdout(executable: openssl, arguments: ["x509", "-in", crtPath, "-noout", "-fingerprint", "-sha1"]),
              let eqIdx = text.firstIndex(of: "=")
        else {
            return nil
        }
        let hex = text[text.index(after: eqIdx)...]
            .replacingOccurrences(of: ":", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return (hex.count == 40 && hex.allSatisfy(\.isHexDigit)) ? hex : nil
    }

    private static func findIdentitySHA1(named name: String, keychainPath: String?, validOnly: Bool) -> String? {
        var args = ["find-identity"]
        if validOnly { args.append("-v") }
        args.append(contentsOf: ["-p", "codesigning"])
        if let keychainPath { args.append(keychainPath) }
        guard let text = captureStdout(executable: "/usr/bin/security", arguments: args) else {
            return nil
        }
        let quoted = "\"\(name)\""
        for line in text.components(separatedBy: "\n") where line.contains(quoted) {
            for token in line.split(whereSeparator: \.isWhitespace) {
                let candidate = token.lowercased()
                if candidate.count == 40, candidate.allSatisfy(\.isHexDigit) {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func captureStdout(executable: String, arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    @discardableResult
    public static func runQuiet(executable: String, arguments: [String]) -> Int32 {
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
