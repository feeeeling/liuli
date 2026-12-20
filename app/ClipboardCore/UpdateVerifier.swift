import CryptoKit
import Foundation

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
    public let checksumAsset: ReleaseAssetDescriptor?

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

        let macZip = parsedAssets.first { $0.name.lowercased() == "liuli-macos-arm64.zip" }
            ?? parsedAssets.first {
                let lower = $0.name.lowercased()
                return lower.hasSuffix(".zip") && lower.contains("liuli") && !lower.contains("windows")
            }
        let checksum = parsedAssets.first { $0.name.lowercased() == "sha256sums.txt" }

        return ReleaseDescriptor(
            tag: tag,
            version: version,
            htmlURL: htmlURL,
            notesSummary: notesSummary,
            macZipAsset: macZip,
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

public enum BundleSwapper {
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
            try dittoCopy(from: candidateAppURL, to: stagedCandidate)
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
