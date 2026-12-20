import ClipboardCore
import CryptoKit
import Foundation
import Testing

@Test func semanticVersionParsesAndComparesCorrectly() {
    #expect(SemanticVersion("") == nil)
    #expect(SemanticVersion("v1.2.x") == nil)
    #expect(SemanticVersion("v0.5.0")?.numbers == [0, 5, 0])
    #expect(SemanticVersion("v0.5.0")! > SemanticVersion("0.4.5")!)
    #expect(SemanticVersion("0.10.0")! > SemanticVersion("0.9.9")!)
    #expect(SemanticVersion("v0.5.0")! == SemanticVersion("0.5.0")!)
    #expect(SemanticVersion("0.5.0")! > SemanticVersion("0.5.0-rc.1")!)
}

@Test func sha256ManifestVerifiesAuthenticArchiveAndRejectsTampering() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("liuli-sha-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let payload = Data("authentic macOS release archive bytes".utf8)
    let zipURL = dir.appendingPathComponent("Liuli-macos-arm64.zip")
    try payload.write(to: zipURL)

    let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    let winDummy = String(repeating: "b", count: 64)
    let manifest = """
    # GitHub Release SHA-256 sums
    \(expected.uppercased())  release-assets/Liuli-macos-arm64.zip
    \(winDummy) *Liuli-windows-x64.zip
    """

    let parsed = SHA256Manifest.parse(manifest)
    #expect(parsed["Liuli-macos-arm64.zip"] == expected)
    #expect(parsed["Liuli-windows-x64.zip"] == winDummy)

    let verified = try SHA256Manifest.verify(
        fileURL: zipURL,
        assetName: "Liuli-macos-arm64.zip",
        manifestText: manifest
    )
    #expect(verified == expected)

    #expect(throws: UpdateVerificationError.emptyOrInvalidManifest) {
        try SHA256Manifest.verify(fileURL: zipURL, assetName: "Liuli-macos-arm64.zip", manifestText: "")
    }
    #expect(throws: UpdateVerificationError.missingChecksumEntry("Other.zip")) {
        try SHA256Manifest.verify(fileURL: zipURL, assetName: "Other.zip", manifestText: manifest)
    }

    try Data("tampered archive bytes".utf8).write(to: zipURL)
    do {
        _ = try SHA256Manifest.verify(fileURL: zipURL, assetName: "Liuli-macos-arm64.zip", manifestText: manifest)
        Issue.record("Expected checksumMismatch on tampered zip")
    } catch let error as UpdateVerificationError {
        if case .checksumMismatch(let exp, let act) = error {
            #expect(exp == expected)
            #expect(act != expected)
        } else {
            Issue.record("Unexpected error variant: \(error)")
        }
    }
}

@Test func releaseDescriptorSelectsMacAssetAndChecksums() throws {
    let json = """
    {
      "tag_name": "v0.5.0",
      "html_url": "https://github.com/feeeeling/liuli/releases/tag/v0.5.0",
      "body": "# 琉璃 v0.5.0\\n\\n- 单次流式双向高亮词典\\n- 多库 llm-wiki 闭环",
      "assets": [
        {
          "name": "Liuli-windows-x64.zip",
          "browser_download_url": "https://example.invalid/Liuli-windows-x64.zip",
          "size": 1024
        },
        {
          "name": "Liuli-macos-arm64.zip",
          "browser_download_url": "https://example.invalid/Liuli-macos-arm64.zip",
          "size": 2048
        },
        {
          "name": "SHA256SUMS.txt",
          "browser_download_url": "https://example.invalid/SHA256SUMS.txt",
          "size": 190
        }
      ]
    }
    """
    let release = try ReleaseDescriptor.parse(gitHubReleaseData: Data(json.utf8))
    #expect(release.version == SemanticVersion("0.5.0"))
    #expect(release.macZipAsset?.name == "Liuli-macos-arm64.zip")
    #expect(release.checksumAsset?.name == "SHA256SUMS.txt")
    #expect(release.notesSummary.contains("单次流式双向高亮词典"))
}

@Test func bundleSwapperReplacesAtomicallyAndRollsBackOnFailure() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("liuli-swap-test-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    func makeDummyBundle(at url: URL, marker: String, includeFont: Bool = true) throws {
        let macOS = url.appendingPathComponent("Contents/MacOS")
        let daemon = url.appendingPathComponent("Contents/Resources/daemon")
        let runtime = url.appendingPathComponent("Contents/Resources/runtime")
        let fonts = url.appendingPathComponent("Contents/Resources/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle")
        for dir in [macOS, daemon, runtime, fonts] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let exe = macOS.appendingPathComponent("Liuli")
        try Data("#!/bin/sh\necho \(marker)\n".utf8).write(to: exe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)

        let node = runtime.appendingPathComponent("node")
        try Data("#!/bin/sh\n".utf8).write(to: node)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)

        try Data("<plist>\(marker)</plist>".utf8).write(to: url.appendingPathComponent("Contents/Info.plist"))
        try Data("export default '\(marker)';".utf8).write(to: daemon.appendingPathComponent("index.mjs"))
        if includeFont {
            try Data("otf-font".utf8).write(to: fonts.appendingPathComponent("latinmodern-math.otf"))
        }
    }

    let installedURL = root.appendingPathComponent("Applications/Liuli.app")
    try makeDummyBundle(at: installedURL, marker: "old-v0.4.5")

    // 1. Incomplete candidate (missing SwiftMath font) must fail before touching existing bundle
    let brokenURL = root.appendingPathComponent("broken.app")
    try makeDummyBundle(at: brokenURL, marker: "broken", includeFont: false)
    #expect(throws: UpdateVerificationError.self) {
        try BundleSwapper.atomicReplace(targetAppURL: installedURL, with: brokenURL, requireBundledNode: true)
    }
    let stillOld = try String(contentsOf: installedURL.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
    #expect(stillOld.contains("old-v0.4.5"))

    // 2. Simulated swap failure must roll back to previous.app
    let validURL = root.appendingPathComponent("new.app")
    try makeDummyBundle(at: validURL, marker: "new-v0.5.0")
    #expect(throws: UpdateVerificationError.self) {
        try BundleSwapper.atomicReplace(
            targetAppURL: installedURL,
            with: validURL,
            requireBundledNode: true
        ) { _, _ in
            throw NSError(domain: "SimulatedDiskError", code: 28)
        }
    }
    let rolledBack = try String(contentsOf: installedURL.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
    #expect(rolledBack.contains("old-v0.4.5"))

    // 3. Successful atomic swap installs new bundle and cleans up staging directories
    try BundleSwapper.atomicReplace(targetAppURL: installedURL, with: validURL, requireBundledNode: true)
    let upgraded = try String(contentsOf: installedURL.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
    #expect(upgraded.contains("new-v0.5.0"))
    let siblings = try fm.contentsOfDirectory(atPath: installedURL.deletingLastPathComponent().path)
    #expect(siblings == ["Liuli.app"])
}
