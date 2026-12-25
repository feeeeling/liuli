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
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.13"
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

    private struct PreparedUpdate {
        let version: SemanticVersion
        let workDir: URL
        let candidateAppURL: URL
    }

    private var lastDetectedRelease: ReleaseDescriptor?
    private var preparedUpdate: PreparedUpdate?
    private var backgroundPrepareTask: Task<PreparedUpdate, Error>?
    private var backgroundPreparingVersion: SemanticVersion?
    private var backgroundStageProgress: Double = 0
    private var backgroundStageVerifying = false
    private var userAwaitingInstall = false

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

    private static nonisolated func makeProxySession(
        proxyURLString: String?,
        requestTimeout: TimeInterval = 30,
        delegate: URLSessionDelegate? = nil
    ) -> URLSession? {
        guard let raw = proxyURLString,
              let proxyURL = URL(string: raw),
              let host = proxyURL.host,
              let port = proxyURL.port
        else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.httpMaximumConnectionsPerHost = 4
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

    private static nonisolated func makeDirectSession(
        requestTimeout: TimeInterval = 20,
        delegate: URLSessionDelegate? = nil
    ) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.connectionProxyDictionary = [:]
        return URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    /// Prefer explicit macOS System Proxy when enabled; when System Proxy is disabled (TUN / direct mode),
    /// prefer direct full-speed connection first so local HTTP proxy port 7890 does not throttle or drop HTTP/2 streams,
    /// falling back automatically to detected local Clash/Surge proxy if direct fails.
    private func fetchData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let explicitProxy = ProxyDiscovery.explicitSystemProxyURL(),
           let proxySession = Self.makeProxySession(proxyURLString: explicitProxy, requestTimeout: 15)
        {
            defer { proxySession.finishTasksAndInvalidate() }
            if let result = try? await proxySession.data(for: request) {
                return result
            }
        }

        let directSession = Self.makeDirectSession(requestTimeout: 10)
        defer { directSession.finishTasksAndInvalidate() }
        do {
            return try await directSession.data(for: request)
        } catch {
            if let fallbackProxy = ProxyDiscovery.fallbackLocalProxyURL(),
               let proxySession = Self.makeProxySession(proxyURLString: fallbackProxy, requestTimeout: 20)
            {
                defer { proxySession.finishTasksAndInvalidate() }
                return try await proxySession.data(for: request)
            }
            throw error
        }
    }

    private func downloadFile(
        _ request: URLRequest,
        expectedBytes: Int64,
        onProgress: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> (URL, URLResponse) {
        if let explicitProxy = ProxyDiscovery.explicitSystemProxyURL() {
            do {
                return try await Self.performStreamingDownload(
                    request: request,
                    expectedBytes: expectedBytes,
                    proxyURLString: explicitProxy,
                    requestTimeout: 25,
                    onProgress: onProgress
                )
            } catch {
                // Fall back to direct session below
            }
        }

        do {
            return try await Self.performStreamingDownload(
                request: request,
                expectedBytes: expectedBytes,
                proxyURLString: nil,
                requestTimeout: 15,
                onProgress: onProgress
            )
        } catch {
            if let fallbackProxy = ProxyDiscovery.fallbackLocalProxyURL() {
                return try await Self.performStreamingDownload(
                    request: request,
                    expectedBytes: expectedBytes,
                    proxyURLString: fallbackProxy,
                    requestTimeout: 30,
                    onProgress: onProgress
                )
            }
            throw error
        }
    }

    private static nonisolated func performStreamingDownload(
        request: URLRequest,
        expectedBytes: Int64,
        proxyURLString: String?,
        requestTimeout: TimeInterval,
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
            if let proxyURLString,
               let proxied = makeProxySession(proxyURLString: proxyURLString, requestTimeout: requestTimeout, delegate: delegate)
            {
                session = proxied
            } else {
                session = makeDirectSession(requestTimeout: requestTimeout, delegate: delegate)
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
            let current = SemanticVersion(currentVersionString) ?? SemanticVersion("0.5.13")!
            if release.version > current {
                lastDetectedRelease = release
                phase = .available(release)
                statusMessage = "发现新版本 v\(release.version)"
                startBackgroundPrepareIfNeeded(for: release)
            } else {
                clearPreparedUpdate()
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

    private func clearPreparedUpdate() {
        backgroundPrepareTask?.cancel()
        backgroundPrepareTask = nil
        backgroundPreparingVersion = nil
        backgroundStageProgress = 0
        backgroundStageVerifying = false
        if let prev = preparedUpdate {
            try? FileManager.default.removeItem(at: prev.workDir)
            preparedUpdate = nil
        }
    }

    /// Antigravity / Codex-style silent background pre-staging:
    /// As soon as a newer release is discovered, download, verify SHA-256, extract, hydrate `runtime/node`,
    /// and sign the candidate bundle silently in the background so clicking the blue `↑` badge swaps in < 0.2s.
    @discardableResult
    private func startBackgroundPrepareIfNeeded(for release: ReleaseDescriptor) -> Task<PreparedUpdate, Error>? {
        let targetAppURL = Bundle.main.bundleURL
        guard targetAppURL.pathExtension == "app" else { return nil }
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else { return nil }

        if let ready = preparedUpdate {
            if ready.version == release.version,
               FileManager.default.fileExists(atPath: ready.candidateAppURL.path)
            {
                return Task { ready }
            }
            clearPreparedUpdate()
        }

        if let existingTask = backgroundPrepareTask, backgroundPreparingVersion == release.version {
            return existingTask
        }

        backgroundPrepareTask?.cancel()
        backgroundPreparingVersion = release.version
        backgroundStageProgress = 0.02
        backgroundStageVerifying = false

        let task = Task { @MainActor [weak self] () throws -> PreparedUpdate in
            guard let self else { throw CancellationError() }
            let localNodeVersion = LocalNodeRuntime.detectVersion(in: targetAppURL)
            guard let primaryChoice = release.preferredMacAsset(localNodeVersion: localNodeVersion) else {
                throw UpdateVerificationError.missingMacAsset
            }
            guard let sumsAsset = release.checksumAsset else {
                throw UpdateVerificationError.missingChecksumAsset
            }

            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("liuli-update-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

                var sumsReq = URLRequest(url: sumsAsset.downloadURL)
                sumsReq.timeoutInterval = 25
                sumsReq.setValue("Liuli-Updater/\(self.currentVersionString)", forHTTPHeaderField: "User-Agent")
                let (sumsData, sumsResp) = try await self.fetchData(sumsReq)
                if let http = sumsResp as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
                    throw NSError(
                        domain: "LiuliUpdater",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "下载 SHA256SUMS.txt 失败（HTTP \(http.statusCode)）"]
                    )
                }
                let manifestText = String(data: sumsData, encoding: .utf8) ?? ""
                self.reportStageProgress(0.04, verifying: false, versionText: release.version.description)

                let releaseVersionText = release.version.description
                let extractedAppURL: URL
                do {
                    extractedAppURL = try await self.downloadVerifyAndPrepareCandidate(
                        asset: primaryChoice.asset,
                        isDelta: primaryChoice.isDelta,
                        manifestText: manifestText,
                        stageSubdir: workDir.appendingPathComponent("primary", isDirectory: true),
                        targetAppURL: targetAppURL,
                        releaseVersionText: releaseVersionText
                    )
                } catch {
                    if primaryChoice.isDelta,
                       let fullAsset = release.macZipAsset,
                       fullAsset.name != primaryChoice.asset.name
                    {
                        self.reportStageProgress(0.04, verifying: false, versionText: releaseVersionText)
                        extractedAppURL = try await self.downloadVerifyAndPrepareCandidate(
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

                let prepared = PreparedUpdate(
                    version: release.version,
                    workDir: workDir,
                    candidateAppURL: extractedAppURL
                )
                self.preparedUpdate = prepared
                self.backgroundPrepareTask = nil
                self.backgroundPreparingVersion = nil
                return prepared
            } catch {
                try? FileManager.default.removeItem(at: workDir)
                if self.backgroundPreparingVersion == release.version {
                    self.backgroundPrepareTask = nil
                    self.backgroundPreparingVersion = nil
                }
                throw error
            }
        }
        backgroundPrepareTask = task
        return task
    }

    private func reportStageProgress(_ fraction: Double, verifying: Bool, versionText: String) {
        let clamped = min(1.0, max(0.02, fraction))
        backgroundStageProgress = clamped
        backgroundStageVerifying = verifying
        guard userAwaitingInstall else { return }
        downloadProgress = clamped
        if verifying {
            phase = .verifying
            statusMessage = "下载完成，正在校验 SHA-256 并准备安装…"
        } else {
            phase = .downloading
            let pct = Int((clamped * 100).rounded())
            statusMessage = "正在下载 v\(versionText)（\(pct)%）…"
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
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            let msg = "当前应用所在目录（\(parentDir.path)）不可写，请先将 琉璃.app 移至「应用程序」目录后再更新。"
            phase = .failed(msg)
            statusMessage = msg
            onError?(msg)
            return
        }

        userAwaitingInstall = true
        defer { userAwaitingInstall = false }

        do {
            let prepared: PreparedUpdate
            if let ready = preparedUpdate,
               ready.version == release.version,
               FileManager.default.fileExists(atPath: ready.candidateAppURL.path)
            {
                prepared = ready
            } else {
                // Attach seamlessly to an already-running background pre-download (or start one if needed)
                let initialProgress = max(0.04, backgroundStageProgress)
                downloadProgress = initialProgress
                if backgroundStageVerifying {
                    phase = .verifying
                    statusMessage = "下载完成，正在校验 SHA-256 并准备安装…"
                } else {
                    phase = .downloading
                    let pct = Int((initialProgress * 100).rounded())
                    statusMessage = "正在下载 v\(release.version)（\(pct)%）…"
                }
                guard let task = startBackgroundPrepareIfNeeded(for: release) else {
                    throw UpdateVerificationError.missingMacAsset
                }
                prepared = try await task.value
            }

            downloadProgress = 1.0
            phase = .installing
            statusMessage = "校验通过，正在秒级替换并重启琉璃…"

            let candidateURL = prepared.candidateAppURL
            let workDir = prepared.workDir
            preparedUpdate = nil
            try await Task.detached(priority: .userInitiated) {
                try BundleSwapper.atomicReplace(
                    targetAppURL: targetAppURL,
                    with: candidateURL,
                    requireBundledNode: true,
                    consumeCandidate: true
                )
            }.value

            try? FileManager.default.removeItem(at: workDir)
            relaunchInstalledApp(at: targetAppURL)
        } catch {
            clearPreparedUpdate()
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
            guard let self else { return }
            self.reportStageProgress(fraction, verifying: false, versionText: releaseVersionText)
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

        reportStageProgress(1.0, verifying: true, versionText: releaseVersionText)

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
