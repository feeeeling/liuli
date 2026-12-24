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
          "name": "liuli-delta-macos-arm64-node-v24.14.1.zip",
          "browser_download_url": "https://example.invalid/liuli-delta-macos-arm64-node-v24.14.1.zip",
          "size": 512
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
    #expect(release.macDeltaAssets["v24.14.1"]?.name == "liuli-delta-macos-arm64-node-v24.14.1.zip")
    let matchedDelta = release.preferredMacAsset(localNodeVersion: "v24.14.1")
    #expect(matchedDelta?.isDelta == true)
    #expect(matchedDelta?.asset.name == "liuli-delta-macos-arm64-node-v24.14.1.zip")
    let mismatchedFallback = release.preferredMacAsset(localNodeVersion: "v22.0.0")
    #expect(mismatchedFallback?.isDelta == false)
    #expect(mismatchedFallback?.asset.name == "Liuli-macos-arm64.zip")
    let noNodeFallback = release.preferredMacAsset(localNodeVersion: nil)
    #expect(noNodeFallback?.isDelta == false)
    #expect(noNodeFallback?.asset.name == "Liuli-macos-arm64.zip")
    #expect(release.checksumAsset?.name == "SHA256SUMS.txt")
    #expect(release.notesSummary.contains("单次流式双向高亮词典"))
}

@Test func deltaBundleHydratesVerifiedLocalNodeRuntime() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("liuli-delta-test-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    func createApp(at url: URL, withNode: Bool, versionText: String?) throws {
        let macOS = url.appendingPathComponent("Contents/MacOS")
        let daemon = url.appendingPathComponent("Contents/Resources/daemon")
        let runtime = url.appendingPathComponent("Contents/Resources/runtime")
        let fonts = url.appendingPathComponent("Contents/Resources/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle")
        for dir in [macOS, daemon, runtime, fonts] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let exe = macOS.appendingPathComponent("Liuli")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        if withNode {
            let node = runtime.appendingPathComponent("node")
            try Data("#!/bin/sh\necho v24.14.1\n".utf8).write(to: node)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
        }
        if let versionText {
            try Data(versionText.utf8).write(to: runtime.appendingPathComponent("node-version.txt"))
        }
        try Data("<plist/>".utf8).write(to: url.appendingPathComponent("Contents/Info.plist"))
        try Data("export default 1;".utf8).write(to: daemon.appendingPathComponent("index.mjs"))
        try Data("font".utf8).write(to: fonts.appendingPathComponent("latinmodern-math.otf"))
    }

    let installed = root.appendingPathComponent("Installed.app")
    try createApp(at: installed, withNode: true, versionText: nil)
    #expect(LocalNodeRuntime.detectVersion(in: installed) == "v24.14.1")

    let deltaCandidate = root.appendingPathComponent("DeltaCandidate.app")
    try createApp(at: deltaCandidate, withNode: false, versionText: "v24.14.1")
    #expect(throws: UpdateVerificationError.self) {
        try BundleSwapper.validateCandidateBundle(at: deltaCandidate, requireBundledNode: true)
    }

    try BundleSwapper.hydrateBundledRuntimeIfNeeded(into: deltaCandidate, from: installed)
    try BundleSwapper.validateCandidateBundle(at: deltaCandidate, requireBundledNode: true)
    #expect(LocalNodeRuntime.detectVersion(in: deltaCandidate) == "v24.14.1")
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

    // 4. Instant O(1) APFS move swap (consumeCandidate: true) moves pre-staged bundle without copying 100+ MB
    let prestagedURL = root.appendingPathComponent("prestaged.app")
    try makeDummyBundle(at: prestagedURL, marker: "instant-v0.5.11")
    try BundleSwapper.atomicReplace(
        targetAppURL: installedURL,
        with: prestagedURL,
        requireBundledNode: true,
        consumeCandidate: true
    )
    let instantUpgraded = try String(contentsOf: installedURL.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
    #expect(instantUpgraded.contains("instant-v0.5.11"))
    #expect(!fm.fileExists(atPath: prestagedURL.path))
    let siblingsAfterInstant = try fm.contentsOfDirectory(atPath: installedURL.deletingLastPathComponent().path)
    #expect(siblingsAfterInstant == ["Liuli.app"])
}

@Test func localSigningIdentityProducesValidDesignatedRequirement() throws {
    let fm = FileManager.default
    let originalKeychains = LocalSigningIdentity.currentUserKeychainSearchList()
    let root = fm.temporaryDirectory.appendingPathComponent("liuli-sign-test-\(UUID().uuidString)")
    let signDir = root.appendingPathComponent("signing", isDirectory: true)
    let appURL = root.appendingPathComponent("Liuli.app", isDirectory: true)
    try fm.createDirectory(at: signDir, withIntermediateDirectories: true)
    defer {
        let kcPath = signDir.appendingPathComponent("liuli-signing.keychain-db").path
        _ = LocalSigningIdentity.runQuiet(executable: "/usr/bin/security", arguments: ["delete-keychain", kcPath])
        if !originalKeychains.isEmpty {
            LocalSigningIdentity.setUserKeychainSearchList(originalKeychains)
        }
        try? fm.removeItem(at: root)
    }

    let macOS = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
    let runtime = appURL.appendingPathComponent("Contents/Resources/runtime", isDirectory: true)
    try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
    try fm.createDirectory(at: runtime, withIntermediateDirectories: true)

    let cSourceURL = root.appendingPathComponent("stub.c")
    try Data("int main(void) { return 0; }\n".utf8).write(to: cSourceURL)
    let exeURL = macOS.appendingPathComponent("Liuli")
    #expect(LocalSigningIdentity.runQuiet(executable: "/usr/bin/clang", arguments: [cSourceURL.path, "-o", exeURL.path]) == 0)

    let nodeURL = runtime.appendingPathComponent("node")
    try fm.copyItem(at: exeURL, to: nodeURL)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nodeURL.path)

    let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>CFBundleExecutable</key><string>Liuli</string>
      <key>CFBundleIdentifier</key><string>app.liuli.desktop</string>
      <key>CFBundleName</key><string>Liuli</string>
      <key>CFBundlePackageType</key><string>APPL</string>
      <key>CFBundleShortVersionString</key><string>0.5.1</string>
      <key>CFBundleVersion</key><string>15</string>
    </dict>
    </plist>
    """
    try Data(plist.utf8).write(to: appURL.appendingPathComponent("Contents/Info.plist"))

    let target = LocalSigningIdentity.ensureSigningTarget(signingDirectory: signDir, ignoreCI: true)
    #expect(target.identity == LocalSigningIdentity.certificateName)
    #expect(target.certificateSHA1?.count == 40)

    try LocalSigningIdentity.resignBundlePreservingTCC(at: appURL, signingDirectory: signDir, ignoreCI: true)
    #expect(LocalSigningIdentity.verifyDesignatedRequirement(at: appURL))

    func readDesignatedRequirement(of bundle: URL) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-d", "-r-", bundle.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
        return out
    }

    let out = try readDesignatedRequirement(of: appURL)
    #expect(out.contains("certificate leaf = H\"\(target.certificateSHA1!)\""))

    // Regression 1: Locking liuli-signing.keychain-db must silently unlock (never prompting via set-keychain-settings)
    // and preserve the identical certificate SHA-1 Designated Requirement.
    let kcPath = signDir.appendingPathComponent("liuli-signing.keychain-db").path
    #expect(LocalSigningIdentity.runQuiet(executable: "/usr/bin/security", arguments: ["lock-keychain", kcPath]) == 0)
    try LocalSigningIdentity.resignBundlePreservingTCC(at: appURL, signingDirectory: signDir, ignoreCI: true)
    #expect(LocalSigningIdentity.verifyDesignatedRequirement(at: appURL))
    let afterLockOut = try readDesignatedRequirement(of: appURL)
    #expect(afterLockOut.contains("certificate leaf = H\"\(target.certificateSHA1!)\""))

    // Regression 2: If keychain.pw falls out of sync with a locked liuli-signing.keychain-db, ensureSigningTarget
    // must self-heal by rebuilding the keychain from liuli.p12 without any UI prompt and with identical SHA-1!
    try Data("brand-new-rotated-keychain-passphrase-123456".utf8).write(
        to: signDir.appendingPathComponent("keychain.pw"),
        options: .atomic
    )
    #expect(LocalSigningIdentity.runQuiet(executable: "/usr/bin/security", arguments: ["lock-keychain", kcPath]) == 0)
    let healedTarget = LocalSigningIdentity.ensureSigningTarget(signingDirectory: signDir, ignoreCI: true)
    #expect(healedTarget.identity == LocalSigningIdentity.certificateName)
    #expect(healedTarget.certificateSHA1 == target.certificateSHA1)
    try LocalSigningIdentity.resignBundlePreservingTCC(at: appURL, signingDirectory: signDir, ignoreCI: true)
    #expect(LocalSigningIdentity.verifyDesignatedRequirement(at: appURL))
    let afterHealOut = try readDesignatedRequirement(of: appURL)
    #expect(afterHealOut.contains("certificate leaf = H\"\(target.certificateSHA1!)\""))
}
