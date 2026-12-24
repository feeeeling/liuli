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
    var downloadProgress: Double = 0
    var statusMessage: String
    var onError: ((String) -> Void)?

    let currentVersionString: String
    private let repo: String
    private var autoCheckTask: Task<Void, Never>?
    private var lastCheckedAt: Date?

    init() {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.10"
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

    var isInstallingUpdate: Bool {
        switch phase {
        case .downloading, .verifying, .installing:
            return true
        default:
            return false
        }
    }

    var shortProgressLabel: String {
        switch phase {
        case .downloading: "下载中…"
        case .verifying: "校验中…"
        case .installing: "重启中…"
        default: "升级中…"
        }
    }

    var availableRelease: ReleaseDescriptor? {
        if case .available(let release) = phase {
            return release
        }
        return lastDetectedRelease
    }

    private var lastDetectedRelease: ReleaseDescriptor?

    func startAutomaticChecks() {
        guard autoCheckTask == nil else { return }
        autoCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            while !Task.isCancelled {
                guard let self else { return }
                await self.checkForUpdates(silent: true)
                try? await Task.sleep(for: .seconds(7200))
            }
        }
    }

    func checkIfStale(maxAge: TimeInterval = 1800) {
        guard !isBusy, availableRelease == nil else { return }
        if let last = lastCheckedAt, Date().timeIntervalSince(last) < maxAge {
            return
        }
        Task { await checkForUpdates(silent: true) }
    }

    private static nonisolated func makeProxySession(delegate: URLSessionDelegate? = nil) -> URLSession? {
        guard let raw = ProxyDiscovery.environment()["HTTPS_PROXY"] ?? ProxyDiscovery.environment()["HTTP_PROXY"],
              let proxyURL = URL(string: raw),
              let host = proxyURL.host,
              let port = proxyURL.port
        else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": host,
            "HTTPPort": port,
            "HTTPSEnable": 1,
            "HTTPSProxy": host,
            "HTTPSPort": port,
        ]
        return URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    private func fetchData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let proxySession = Self.makeProxySession() {
            defer { proxySession.finishTasksAndInvalidate() }
            do {
                return try await proxySession.data(for: request)
            } catch {
                // Fall back to direct/system session below
            }
        }
        return try await URLSession.shared.data(for: request)
    }

    private func downloadFile(
        _ request: URLRequest,
        expectedBytes: Int64,
        onProgress: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> (URL, URLResponse) {
        if ProxyDiscovery.environment()["HTTPS_PROXY"] != nil || ProxyDiscovery.environment()["HTTP_PROXY"] != nil {
            do {
                return try await Self.performStreamingDownload(
                    request: request,
                    expectedBytes: expectedBytes,
                    useDetectedProxy: true,
                    onProgress: onProgress
                )
            } catch {
                // Fall back to direct URLSession if local proxy fails
            }
        }
        return try await Self.performStreamingDownload(
            request: request,
            expectedBytes: expectedBytes,
            useDetectedProxy: false,
            onProgress: onProgress
        )
    }

    private static nonisolated func performStreamingDownload(
        request: URLRequest,
        expectedBytes: Int64,
        useDetectedProxy: Bool,
        onProgress: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = StreamingDownloadDelegate(
                fallbackExpectedBytes: expectedBytes,
                onProgress: onProgress,
                completion: { result in
                    continuation.resume(with: result)
                }
            )
            let session: URLSession
            if useDetectedProxy, let proxied = makeProxySession(delegate: delegate) {
                session = proxied
            } else {
                session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            }
            delegate.attach(session: session)
            let task = session.downloadTask(with: request)
            task.resume()
        }
    }

    func checkForUpdates(silent: Bool = false) async {
        guard !isBusy else { return }
        let previousPhase = phase
        let previousStatus = statusMessage
        if !silent {
            phase = .checking
            statusMessage = "正在检查 GitHub 最新版本…"
        }
        do {
            guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
                throw UpdateVerificationError.invalidReleasePayload
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Liuli-Updater/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await fetchData(request)
            if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                throw NSError(
                    domain: "LiuliUpdater",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "检查更新失败（HTTP \(http.statusCode)）"]
                )
            }
            let release = try ReleaseDescriptor.parse(gitHubReleaseData: data)
            lastCheckedAt = Date()
            let current = SemanticVersion(currentVersionString) ?? SemanticVersion("0.5.10")!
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
            if silent {
                phase = previousPhase
                statusMessage = previousStatus
            } else {
                phase = .failed(error.localizedDescription)
                statusMessage = error.localizedDescription
            }
        }
    }

    func installUpdate() async {
        guard !isBusy else { return }
        guard let release = lastDetectedRelease else {
            await checkForUpdates()
            return
        }
        let targetAppURL = Bundle.main.bundleURL
        guard targetAppURL.pathExtension == "app" else {
            let msg = "当前为命令行调试运行模式，请前往 GitHub Release 下载正式 .app 安装包。"
            phase = .failed(msg)
            statusMessage = msg
            onError?(msg)
            return
        }
        let localNodeVersion = LocalNodeRuntime.detectVersion(in: targetAppURL)
        guard let primaryChoice = release.preferredMacAsset(localNodeVersion: localNodeVersion) else {
            let msg = UpdateVerificationError.missingMacAsset.localizedDescription
            phase = .failed(msg)
            statusMessage = msg
            onError?(msg)
            return
        }
        guard let sumsAsset = release.checksumAsset else {
            let msg = UpdateVerificationError.missingChecksumAsset.localizedDescription
            phase = .failed(msg)
            statusMessage = msg
            onError?(msg)
            return
        }
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            let msg = "当前应用所在目录（\(parentDir.path)）不可写，请先将 琉璃.app 移至「应用程序」目录后再更新。"
            phase = .failed(msg)
            statusMessage = msg
            onError?(msg)
            return
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("liuli-update-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            phase = .downloading
            downloadProgress = 0.02
            statusMessage = "正在下载 v\(release.version)（0%）…"

            var sumsReq = URLRequest(url: sumsAsset.downloadURL)
            sumsReq.timeoutInterval = 30
            sumsReq.setValue("Liuli-Updater/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
            let (sumsData, sumsResp) = try await fetchData(sumsReq)
            if let http = sumsResp as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                throw NSError(
                    domain: "LiuliUpdater",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "下载 SHA256SUMS.txt 失败（HTTP \(http.statusCode)）"]
                )
            }
            let manifestText = String(data: sumsData, encoding: .utf8) ?? ""
            downloadProgress = max(downloadProgress, 0.04)

            let releaseVersionText = release.version.description
            let extractedAppURL: URL
            do {
                extractedAppURL = try await downloadVerifyAndPrepareCandidate(
                    asset: primaryChoice.asset,
                    isDelta: primaryChoice.isDelta,
                    manifestText: manifestText,
                    stageSubdir: workDir.appendingPathComponent("primary", isDirectory: true),
                    targetAppURL: targetAppURL,
                    releaseVersionText: releaseVersionText
                )
            } catch {
                if primaryChoice.isDelta, let fullAsset = release.macZipAsset, fullAsset.name != primaryChoice.asset.name {
                    phase = .downloading
                    downloadProgress = 0.04
                    statusMessage = "正在下载完整更新包 v\(releaseVersionText)（4%）…"
                    extractedAppURL = try await downloadVerifyAndPrepareCandidate(
                        asset: fullAsset,
                        isDelta: false,
                        manifestText: manifestText,
                        stageSubdir: workDir.appendingPathComponent("fallback-full", isDirectory: true),
                        targetAppURL: targetAppURL,
                        releaseVersionText: releaseVersionText
                    )
                } else {
                    throw error
                }
            }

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
            downloadProgress = 0
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
            onError?(error.localizedDescription)
        }
    }

    private func downloadVerifyAndPrepareCandidate(
        asset: ReleaseAssetDescriptor,
        isDelta: Bool,
        manifestText: String,
        stageSubdir: URL,
        targetAppURL: URL,
        releaseVersionText: String
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: stageSubdir, withIntermediateDirectories: true)
        var zipReq = URLRequest(url: asset.downloadURL)
        zipReq.timeoutInterval = 300
        zipReq.setValue("Liuli-Updater/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
        let (downloadedTempURL, zipResp) = try await downloadFile(
            zipReq,
            expectedBytes: asset.size
        ) { [weak self] fraction in
            guard let self, self.phase == .downloading else { return }
            let clamped = min(1.0, max(0.04, fraction))
            self.downloadProgress = clamped
            let pct = Int((clamped * 100).rounded())
            self.statusMessage = "正在下载 v\(releaseVersionText)（\(pct)%）…"
        }
        if let http = zipResp as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: downloadedTempURL)
            throw NSError(
                domain: "LiuliUpdater",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "下载安装包失败（HTTP \(http.statusCode)）"]
            )
        }

        let safeName = SHA256Manifest.normalizeAssetName(asset.name)
        let zipURL = stageSubdir.appendingPathComponent(safeName.isEmpty ? "Liuli-macos.zip" : safeName)
        try FileManager.default.moveItem(at: downloadedTempURL, to: zipURL)

        downloadProgress = 1.0
        phase = .verifying
        statusMessage = "下载完成，正在校验 SHA-256 并重签安装…"

        return try await Task.detached(priority: .userInitiated) { () throws -> URL in
            _ = try SHA256Manifest.verify(
                fileURL: zipURL,
                assetName: asset.name,
                manifestText: manifestText
            )

            let extractRoot = stageSubdir.appendingPathComponent("extracted", isDirectory: true)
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

            if isDelta {
                try BundleSwapper.hydrateBundledRuntimeIfNeeded(into: candidateURL, from: targetAppURL)
            }
            try BundleSwapper.validateCandidateBundle(at: candidateURL, requireBundledNode: true)
            try LocalSigningIdentity.resignBundlePreservingTCC(at: candidateURL)
            return candidateURL
        }.value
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

private final class StreamingDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let fallbackExpectedBytes: Int64
    private let onProgress: @MainActor @Sendable (Double) -> Void
    private let lock = NSLock()
    private var completion: ((Result<(URL, URLResponse), Error>) -> Void)?
    private weak var session: URLSession?
    private var downloadedFileURL: URL?
    private var lastReportedFraction: Double = 0
    private var lastReportedTime: CFAbsoluteTime = 0

    init(
        fallbackExpectedBytes: Int64,
        onProgress: @escaping @MainActor @Sendable (Double) -> Void,
        completion: @escaping (Result<(URL, URLResponse), Error>) -> Void
    ) {
        self.fallbackExpectedBytes = fallbackExpectedBytes
        self.onProgress = onProgress
        self.completion = completion
    }

    func attach(session: URLSession) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackExpectedBytes
        guard expected > 0 else { return }
        let fraction = min(0.99, max(0.0, Double(totalBytesWritten) / Double(expected)))
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let shouldEmit = (fraction - lastReportedFraction >= 0.005) || (now - lastReportedTime >= 0.03)
        if shouldEmit {
            lastReportedFraction = fraction
            lastReportedTime = now
        }
        lock.unlock()
        if shouldEmit {
            let emit = onProgress
            Task { @MainActor in emit(fraction) }
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("liuli-dl-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: staged)
            lock.lock()
            downloadedFileURL = staged
            lock.unlock()
            let emit = onProgress
            Task { @MainActor in emit(1.0) }
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            lock.lock()
            let staged = downloadedFileURL
            downloadedFileURL = nil
            lock.unlock()
            if let staged {
                try? FileManager.default.removeItem(at: staged)
            }
            finish(with: .failure(error))
            return
        }
        lock.lock()
        let staged = downloadedFileURL
        downloadedFileURL = nil
        lock.unlock()
        guard let staged, let response = task.response else {
            finish(with: .failure(UpdateVerificationError.invalidReleasePayload))
            return
        }
        finish(with: .success((staged, response)))
    }

    private func finish(with result: Result<(URL, URLResponse), Error>) {
        lock.lock()
        let cb = completion
        completion = nil
        let s = session
        session = nil
        lock.unlock()
        s?.finishTasksAndInvalidate()
        cb?(result)
    }
}
