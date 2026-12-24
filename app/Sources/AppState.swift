import AppKit
import ClipboardMac
import Foundation
import Observation

enum SettingsTab: String, Hashable {
    case general
    case shortcuts
    case models
    case accounts
    case privacy
}

@MainActor
@Observable
final class AppState {
    let clipboardHistory = ClipboardHistory()
    let speech = SpeechController()
    let updater = AppUpdater()
    var settingsTab: SettingsTab = .general
    var sourceFocusNonce = 0
    var followUpFocusNonce = 0
    var mode: TaskMode = .translate
    var targetLang: TargetLang = .zh
    var panelFontScale: PanelFontScale = .standard
    var enableDictionaryHighlight = true
    var enableContextAwareness = true
    var sourceText = ""
    var resultText = ""
    var isStreaming = false
    var isRecognizingLocalOCR = false
    var isPinned = false
    var isPanelVisible = false
    var needsKeyWindow = false
    var isEditingSource = false
    var screenshot: NSImage?
    var status = "启动中…"
    var lastError: String?
    var modelName = ""
    var daemonConnected = false
    var enhanceSilentOCR = true
    var providers: [ProviderInfo] = []
    var models: [ModelInfo] = []
    var isRefreshingModels = false
    var modelCatalogMessage = ""
    var selectedModelID = ""
    var history: [HistoryEntry] = []
    var loginPrompt: LoginPrompt?
    var loginMessage = ""
    var isLoggingIn = false
    var promptDraft = ""
    private var conversationID = UUID().uuidString
    var loginURL = ""
    var loginLinks: [LoginLink] = []
    var isSelectingRegion = false
    var accessibilityTrusted = false
    var screenRecordingTrusted = false
    var showAccessibilityRecovery = false
    var panelManualSize: CGSize?
    var panelLiveResizing = false
    var lockedStreamPanelWidth: CGFloat?
    var panelSizingGeneration = 0
    var followUpOpen = false
    var followUpDraft = ""
    var followUpMessages: [FollowUpMessage] = []
    var streamingFollowUp = false
    var canContinueSession = false
    var readingSnapshot = ReadingSnapshot()
    var contextDismissedForTurn = false
    var vocabItems: [VocabItem] = []
    var wikiRefs: [WikiRefItem] = []
    var isCapturingWiki = false
    var capturedWikiKeys: Set<String> = []
    var wikiRoot = ""
    var wikiRoots: [String] = []
    var defaultWikiRoot = ""

    var onShowPanel: (() -> Void)?
    var onHidePanel: ((Bool) -> Void)?
    var onFollowUpOpen: (() -> Void)?
    var onFocusFollowUp: (() -> Void)?
    var openSettings: (() -> Void)?
    var onHotKeysChanged: (() -> Void)?
    var onPanelResizeReset: (() -> Void)?
    var chords: [HotKeyAction: KeyChord] = [:]

    private var streamTask: Task<Void, Never>?
    private var streamGeneration = 0
    private var loginTask: Task<Void, Never>?
    private var loginGeneration = 0
    private var isCapturingSelection = false
    private let defaults = UserDefaults.standard
    private let historyStore = HistoryStore()

    init() {
        if let stored = defaults.string(forKey: "liuli.targetLang"),
           let lang = TargetLang(rawValue: stored)
        {
            targetLang = lang
        }
        if let storedScale = defaults.string(forKey: "liuli.panelFontScale"),
           let scale = PanelFontScale(rawValue: storedScale)
        {
            panelFontScale = scale
        }
        selectedModelID = defaults.string(forKey: "liuli.model") ?? ""
        enhanceSilentOCR = defaults.object(forKey: "liuli.enhanceSilentOCR") as? Bool ?? true
        enableDictionaryHighlight = defaults.object(forKey: "liuli.enableDictionaryHighlight") as? Bool ?? true
        enableContextAwareness = defaults.object(forKey: "liuli.enableContextAwareness") as? Bool ?? true
        let legacyWiki = (defaults.string(forKey: "liuli.wikiRoot") ?? WikiLookup.defaultRoot())
            .trimmingCharacters(in: .whitespacesAndNewlines)
        wikiRoot = legacyWiki
        if let storedRoots = defaults.stringArray(forKey: "liuli.wikiRoots") {
            wikiRoots = storedRoots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        } else if !legacyWiki.isEmpty {
            wikiRoots = [legacyWiki]
        }
        let storedDefault = (defaults.string(forKey: "liuli.defaultWikiRoot") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        defaultWikiRoot = !storedDefault.isEmpty ? storedDefault : (wikiRoots.first ?? "")
        history = historyStore.load()
        // Clear any legacy persisted manual panel dimensions so smart content-adaptive sizing always works fresh.
        defaults.removeObject(forKey: "liuli.panelW")
        defaults.removeObject(forKey: "liuli.panelH")
        refreshPermissions()
        for action in HotKeyAction.allCases {
            if let data = defaults.data(forKey: "liuli.hotkey.\(action.rawValue)"),
               let chord = try? JSONDecoder().decode(KeyChord.self, from: data)
            {
                chords[action] = chord
            } else {
                chords[action] = action.defaultChord
            }
        }
    }

    func chord(for action: HotKeyAction) -> KeyChord {
        chords[action] ?? action.defaultChord
    }

    func setChord(_ chord: KeyChord, for action: HotKeyAction) {
        chords[action] = chord
        if let data = try? JSONEncoder().encode(chord) {
            defaults.set(data, forKey: "liuli.hotkey.\(action.rawValue)")
        }
        onHotKeysChanged?()
    }

    func refreshPermissions() {
        accessibilityTrusted = Permissions.accessibilityTrusted
        screenRecordingTrusted = Permissions.screenRecordingTrusted
        if accessibilityTrusted {
            showAccessibilityRecovery = false
        }
    }

    func resetAndPromptAccessibility() {
        Permissions.resetAndPromptAccessibility()
        refreshPermissions()
    }

    func resetAndOpenScreenRecording() {
        Permissions.resetAndOpenScreenRecording()
        refreshPermissions()
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            #"for _ in $(seq 1 100); do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done; /usr/bin/open "$2""#,
            "--",
            pid,
            path,
        ]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
        NSApp.terminate(nil)
    }

    var activeWikiRoots: [String] {
        var result: [String] = []
        for item in wikiRoots {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !result.contains(trimmed) {
                result.append(trimmed)
            }
        }
        let legacy = wikiRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        if !legacy.isEmpty, !result.contains(legacy) {
            result.append(legacy)
        }
        return result
    }

    var effectiveDefaultWikiRoot: String {
        let def = defaultWikiRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        if !def.isEmpty, activeWikiRoots.contains(def) { return def }
        return activeWikiRoots.first ?? def
    }

    func addWikiRoot(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !wikiRoots.contains(trimmed) {
            wikiRoots.append(trimmed)
        }
        if defaultWikiRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaultWikiRoot = trimmed
        }
        wikiRoot = effectiveDefaultWikiRoot
        persist()
    }

    func removeWikiRoot(_ path: String) {
        wikiRoots.removeAll { $0 == path }
        if defaultWikiRoot == path {
            defaultWikiRoot = wikiRoots.first ?? ""
        }
        wikiRoot = effectiveDefaultWikiRoot
        persist()
    }

    func setDefaultWiki(_ path: String) {
        defaultWikiRoot = path
        if !wikiRoots.contains(path), !path.isEmpty {
            wikiRoots.insert(path, at: 0)
        }
        wikiRoot = effectiveDefaultWikiRoot
        persist()
    }

    func persist() {
        defaults.set(targetLang.rawValue, forKey: "liuli.targetLang")
        defaults.set(panelFontScale.rawValue, forKey: "liuli.panelFontScale")
        defaults.set(selectedModelID, forKey: "liuli.model")
        defaults.set(enhanceSilentOCR, forKey: "liuli.enhanceSilentOCR")
        defaults.set(enableDictionaryHighlight, forKey: "liuli.enableDictionaryHighlight")
        defaults.set(enableContextAwareness, forKey: "liuli.enableContextAwareness")
        defaults.set(activeWikiRoots, forKey: "liuli.wikiRoots")
        defaults.set(effectiveDefaultWikiRoot, forKey: "liuli.defaultWikiRoot")
        defaults.set(effectiveDefaultWikiRoot, forKey: "liuli.wikiRoot")
        defaults.removeObject(forKey: "liuli.panelW")
        defaults.removeObject(forKey: "liuli.panelH")
    }

    var preferredAutoPanelWidth: CGFloat {
        if followUpOpen {
            return LiuliTheme.widePanelWidth
        }
        if let lockedStreamPanelWidth {
            return lockedStreamPanelWidth
        }
        return LiuliTheme.smartPanelWidth(
            sourceText: sourceText,
            resultText: isStreaming ? "" : resultText,
            mode: mode,
            followUpOpen: followUpOpen,
            isEditingSource: isEditingSource,
            hasImage: screenshot != nil
        )
    }

    /// Stores a temporary edge-dragged panel size for the currently open session only.
    func persistPanelSize(_ size: CGSize) {
        panelManualSize = size
    }

    func resetPanelSize() {
        panelManualSize = nil
        onPanelResizeReset?()
    }

    private func beginFreshPanelSizing() {
        panelManualSize = nil
        lockedStreamPanelWidth = nil
        panelSizingGeneration &+= 1
    }

    func translateSelection(fromMenu: Bool = false, triggerKeyCode: UInt32? = nil) {
        Task { await translateSelectionAsync(fromMenu: fromMenu, triggerKeyCode: triggerKeyCode) }
    }

    func screenshotTranslate() {
        Task { await captureAndRun(mode: .ocrTranslate) }
    }

    func screenshotOCR() {
        Task { await captureAndRun(mode: .ocr) }
    }

    func formulaToLatex() {
        Task { await captureAndRun(mode: .latex) }
    }

    private func cancelStream(abortDaemon: Bool = true) {
        let hadStream = isStreaming
        streamGeneration += 1
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        isRecognizingLocalOCR = false
        streamingFollowUp = false
        speech.stop()
        if abortDaemon && hadStream {
            Task { await DaemonClient.shared.abort() }
        }
    }

    func inputTranslate() {
        clipboardHistory.dismiss(restore: false)
        cancelStream()
        beginFreshPanelSizing()
        mode = .translate
        screenshot = nil
        sourceText = ""
        resultText = ""
        lastError = nil
        showAccessibilityRecovery = false
        resetFollowUp()
        captureReadingSnapshot()
        isEditingSource = true
        needsKeyWindow = true
        sourceFocusNonce &+= 1
        showPanel()
    }

    func beginEditingSource() {
        isEditingSource = true
        needsKeyWindow = true
        sourceFocusNonce &+= 1
        NSApp.activate(ignoringOtherApps: true)
        showPanel()
    }

    func openSettingsTab(_ tab: SettingsTab) {
        settingsTab = tab
        openSettings?()
    }

    func silentOCR() {
        Task { await silentOCRAsync() }
    }

    func stopStreaming() {
        guard isStreaming else { return }
        cancelStream(abortDaemon: true)
        status = daemonConnected ? "已连接 \(modelName)" : "已停止"
    }

    func focusDirectFollowUpIfReady() {
        let hasResult = !(mode == .ocr && resultText.isEmpty ? sourceText : resultText)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard isPanelVisible, !isStreaming, !isEditingSource, hasResult else { return }
        needsKeyWindow = true
        followUpFocusNonce &+= 1
        onFocusFollowUp?()
    }

    func retry() {
        Task { await runCurrentTask(bypassCache: true) }
    }

    func openWikiPath(_ rawPath: String) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let fileURL = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL
        let ext = fileURL.pathExtension.lowercased()
        guard ["md", "markdown", "txt"].contains(ext) else { return }
        let allowed = activeWikiRoots.contains { root in
            let baseURL = URL(fileURLWithPath: (root as NSString).expandingTildeInPath).standardizedFileURL
            let prefix = baseURL.path.hasSuffix("/") ? baseURL.path : baseURL.path + "/"
            return fileURL.path.hasPrefix(prefix)
        }
        guard allowed else { return }
        NSWorkspace.shared.open(fileURL)
    }

    func openWikiRef(_ ref: WikiRefItem) {
        openWikiPath(ref.fullPath)
    }

    func dismissCurrentContext() {
        contextDismissedForTurn = true
    }

    func captureToWiki(term: String? = nil, content: String, feedbackKey: String) {
        guard !isCapturingWiki else { return }
        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        guard !effectiveDefaultWikiRoot.isEmpty else {
            lastError = "请先到「设置 → 通用 → 知识库」添加并指定默认 llm-wiki 目录"
            return
        }
        isCapturingWiki = true
        let payload = DaemonClient.WikiCapturePayload(
            term: term,
            content: clean,
            context: followUpContext(),
            reading: activeReadingText,
            wikiRoots: activeWikiRoots,
            defaultWikiRoot: effectiveDefaultWikiRoot,
            targetLang: targetLang.rawValue
        )
        Task {
            defer { isCapturingWiki = false }
            do {
                let res = try await DaemonClient.shared.captureWiki(payload)
                capturedWikiKeys.insert(feedbackKey)
                let verb = res.action == "updated" ? "已合并更新" : "已新建词条"
                let targetPath = res.fullPath
                Toast.show("\(verb)：\(res.title)（点击打开）", action: targetPath.isEmpty ? nil : { [weak weakSelf = self] in
                    weakSelf?.openWikiPath(targetPath)
                })
                let ref = WikiRefItem(vault: res.vault, path: res.path, fullPath: res.fullPath, title: res.title)
                if !wikiRefs.contains(where: { $0.id == ref.id }) {
                    wikiRefs.append(ref)
                }
            } catch {
                lastError = "记入 Wiki 失败：\(error.localizedDescription)"
            }
        }
    }

    func copyResult() {
        let text = mode == .ocr && resultText.isEmpty ? sourceText : resultText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copySource() {
        guard !sourceText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sourceText, forType: .string)
    }

    func hideIfAllowed(restoreFocus: Bool = true) {
        guard !isPinned, !isSelectingRegion else { return }
        cancelStream()
        resetFollowUp()
        panelManualSize = nil
        lockedStreamPanelWidth = nil
        isPanelVisible = false
        needsKeyWindow = false
        isEditingSource = false
        onHidePanel?(restoreFocus)
    }

    func showClipboardHistory() {
        guard !isSelectingRegion else { return }
        clipboardHistory.toggle()
    }

    func showPanel() {
        clipboardHistory.dismiss(restore: false)
        isPanelVisible = true
        onShowPanel?()
    }

    func restore(_ entry: HistoryEntry) {
        cancelStream()
        beginFreshPanelSizing()
        mode = entry.mode
        sourceText = entry.source
        resultText = entry.result
        lastError = nil
        showAccessibilityRecovery = false
        screenshot = nil
        isEditingSource = false
        resetFollowUp()
        needsKeyWindow = true
        followUpFocusNonce &+= 1
        showPanel()
        onFocusFollowUp?()
    }

    func expandFollowUp() {
        guard !followUpOpen else { return }
        let hasContent = !resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasContent, !isStreaming else { return }
        lockedStreamPanelWidth = LiuliTheme.widePanelWidth
        followUpOpen = true
        needsKeyWindow = true
        NSApp.activate(ignoringOtherApps: true)
        showPanel()
        onFollowUpOpen?()
        Task { await runFollowUp(action: "explain") }
    }

    func submitFollowUp() {
        let question = followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isStreaming else { return }
        followUpDraft = ""
        if !followUpOpen {
            lockedStreamPanelWidth = LiuliTheme.widePanelWidth
            followUpOpen = true
            needsKeyWindow = true
            NSApp.activate(ignoringOtherApps: true)
            showPanel()
            onFollowUpOpen?()
        }
        followUpMessages.append(
            FollowUpMessage(id: UUID().uuidString, role: .user, text: question)
        )
        Task { await runFollowUp(action: "followup", text: question) }
    }

    func refreshHealth() async {
        do {
            let health = try await DaemonClient.shared.health()
            daemonConnected = true
            modelName = [health.provider, health.model].compactMap { $0 }.joined(separator: "/")
            if health.ok {
                status = "已连接 \(modelName)"
                lastError = nil
            } else {
                status = health.error ?? "守护进程未就绪"
                lastError = health.error
            }
        } catch {
            daemonConnected = false
            status = "守护进程未连接"
            lastError = error.localizedDescription
        }
        await refreshCatalog()
    }

    func refreshCatalog() async {
        guard !isRefreshingModels else { return }
        isRefreshingModels = true
        defer { isRefreshingModels = false }
        providers = (try? await DaemonClient.shared.providers()) ?? providers
        do {
            let catalog = try await DaemonClient.shared.models()
            models = catalog.models
            modelCatalogMessage = catalog.warning ?? "模型列表已更新"
            if selectedModelID.isEmpty, let current = catalog.current {
                selectedModelID = current
            }
        } catch {
            modelCatalogMessage = "模型列表刷新失败：\(error.localizedDescription)"
        }
        if !selectedModelID.isEmpty {
            persist()
        }
    }

    func applyModel(_ id: String) async {
        do {
            let health = try await DaemonClient.shared.setModel(id)
            modelName = [health.provider, health.model].compactMap { $0 }.joined(separator: "/")
            selectedModelID = modelName
            persist()
            status = health.ok ? "已连接 \(modelName)" : (health.error ?? status)
        } catch {
            if let current = try? await DaemonClient.shared.health(), current.ok {
                modelName = [current.provider, current.model].compactMap { $0 }.joined(separator: "/")
                selectedModelID = modelName
                persist()
            }
            lastError = error.localizedDescription
        }
    }

    func login(providerId: String, type: AuthKind, apiKey: String? = nil) {
        loginGeneration += 1
        let token = loginGeneration
        loginTask?.cancel()
        promptDraft = ""
        isLoggingIn = true
        loginMessage = "正在登录…"
        loginURL = ""
        loginLinks = []
        loginPrompt = nil
        loginTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await DaemonClient.shared.login(
                    providerId: providerId,
                    type: type,
                    apiKey: apiKey
                ) { event in
                    await MainActor.run {
                        guard self.loginGeneration == token else { return }
                        self.handleLoginEvent(event)
                    }
                }
                guard self.loginGeneration == token else { return }
                self.isLoggingIn = false
                self.loginPrompt = nil
                self.loginURL = ""
                self.loginLinks = []
                self.loginMessage = "已登录"
                self.promptDraft = ""
                await self.refreshHealth()
            } catch is CancellationError {
                guard self.loginGeneration == token else { return }
                self.isLoggingIn = false
            } catch {
                guard self.loginGeneration == token else { return }
                self.isLoggingIn = false
                self.promptDraft = ""
                self.loginPrompt = nil
                self.loginMessage = error.localizedDescription
            }
        }
    }

    func answerLogin(_ value: String) {
        guard let prompt = loginPrompt else { return }
        let token = loginGeneration
        promptDraft = ""
        loginPrompt = nil
        Task {
            do {
                try await DaemonClient.shared.answerPrompt(id: prompt.id, value: value)
            } catch {
                guard token == loginGeneration, isLoggingIn, loginPrompt == nil else { return }
                loginPrompt = prompt
                loginMessage = error.localizedDescription
            }
        }
    }

    func cancelLogin() {
        loginGeneration += 1
        loginTask?.cancel()
        promptDraft = ""
        loginTask = nil
        isLoggingIn = false
        loginPrompt = nil
        loginURL = ""
        loginLinks = []
        Task { await DaemonClient.shared.cancelLogin() }
    }

    func logout(providerId: String) async {
        do {
            try await DaemonClient.shared.logout(providerId: providerId)
            await refreshHealth()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func openBrowser(_ url: URL) {
        NSApp.activate(ignoringOtherApps: true)
        let opened = NSWorkspace.shared.open(url)
        if !opened {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            task.arguments = [url.absoluteString]
            try? task.run()
        }
    }

    private func handleLoginEvent(_ event: LoginSSEEvent) {
        switch event.event {
        case "auth_url", "open-url":
            if let urlString = event.url, let url = URL(string: urlString) {
                loginURL = urlString
                loginMessage = event.instructions ?? "请在浏览器中完成登录"
                openBrowser(url)
            }
        case "device_code":
            loginMessage = "设备码 \(event.userCode ?? "")"
            if let uri = event.verificationUri, let url = URL(string: uri) {
                loginURL = uri
                openBrowser(url)
            }
        case "prompt":
            promptDraft = ""
            loginPrompt = event.prompt
        case "progress", "info":
            loginMessage = event.message ?? loginMessage
            if !event.links.isEmpty {
                loginLinks = event.links
            }
        default:
            break
        }
    }

    private var activeReadingText: String? {
        guard enableContextAwareness, !contextDismissedForTurn else { return nil }
        let formatted = readingSnapshot.formatted()
        return formatted.isEmpty ? nil : formatted
    }

    var activeContextBadge: String? {
        guard enableContextAwareness, !contextDismissedForTurn, !readingSnapshot.isEmpty else { return nil }
        let label = readingSnapshot.badgeLabel
        return label.isEmpty ? nil : label
    }

    private func resetFollowUp() {
        followUpOpen = false
        followUpDraft = ""
        followUpMessages = []
        streamingFollowUp = false
        canContinueSession = false
        conversationID = UUID().uuidString
        readingSnapshot = ReadingSnapshot()
        contextDismissedForTurn = false
        vocabItems = []
        wikiRefs = []
        capturedWikiKeys = []
    }

    private func captureReadingSnapshot(selectedHint: String? = nil) {
        guard enableContextAwareness else {
            readingSnapshot = ReadingSnapshot()
            return
        }
        let snap = ReadingCapture.snapshot(around: selectedHint)
        if !snap.isEmpty {
            readingSnapshot = snap
        }
    }

    private func followUpContext() -> String {
        var parts: [String] = []
        let source = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !source.isEmpty {
            parts.append("原文：\n\(source)")
        }
        if !result.isEmpty {
            let label = mode == .ocr ? "识别" : (mode == .latex ? "LaTeX" : "译文")
            parts.append("\(label)：\n\(result)")
        }
        return parts.joined(separator: "\n\n")
    }

    private func runFollowUp(action: String, text: String? = nil) async {
        cancelStream(abortDaemon: false)
        let token = streamGeneration
        await DaemonClient.shared.abort()
        guard streamGeneration == token else { return }
        if readingSnapshot.isEmpty {
            captureReadingSnapshot()
        }
        let context = followUpContext()
        guard action != "followup" || !(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) else {
            return
        }
        guard action == "followup" || !context.isEmpty else {
            lastError = "没有可解释的内容"
            return
        }
        let roots = activeWikiRoots
        let defRoot = effectiveDefaultWikiRoot

        let request = DaemonClient.TaskRequest(
            id: UUID().uuidString,
            mode: mode,
            action: action,
            keepSession: canContinueSession,
            conversationId: conversationID,
            text: text,
            context: context.isEmpty ? nil : context,
            reading: activeReadingText,
            wikiRoot: defRoot.isEmpty ? nil : defRoot,
            wikiRoots: roots.isEmpty ? nil : roots,
            defaultWikiRoot: defRoot.isEmpty ? nil : defRoot,
            targetLang: targetLang.rawValue
        )

        isStreaming = true
        streamingFollowUp = true
        lastError = nil
        status = "生成中…"
        followUpMessages.append(
            FollowUpMessage(id: UUID().uuidString, role: .assistant, text: "")
        )
        let assistantID = followUpMessages.last?.id

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await DaemonClient.shared.stream(
                    request,
                    onWikiRefs: { refs in
                        await MainActor.run {
                            guard self.streamGeneration == token,
                                  let assistantID,
                                  let index = self.followUpMessages.firstIndex(where: { $0.id == assistantID })
                            else { return }
                            self.followUpMessages[index].wikiRefs = refs
                            for ref in refs where !self.wikiRefs.contains(where: { $0.id == ref.id }) {
                                self.wikiRefs.append(ref)
                            }
                        }
                    }
                ) { delta in
                    await MainActor.run {
                        guard self.streamGeneration == token,
                              let assistantID,
                              let index = self.followUpMessages.firstIndex(where: { $0.id == assistantID })
                        else { return }
                        self.followUpMessages[index].text += delta
                    }
                }
                guard self.streamGeneration == token else { return }
                self.isStreaming = false
                self.streamingFollowUp = false
                self.canContinueSession = true
                self.status = self.daemonConnected ? "已连接 \(self.modelName)" : "完成"
                self.focusDirectFollowUpIfReady()
            } catch is CancellationError {
                guard self.streamGeneration == token else { return }
                self.isStreaming = false
                self.streamingFollowUp = false
            } catch {
                guard self.streamGeneration == token else { return }
                self.isStreaming = false
                self.streamingFollowUp = false
                self.lastError = error.localizedDescription
                self.status = "出错"
            }
        }
        await streamTask?.value
    }

    private func translateSelectionAsync(fromMenu: Bool = false, triggerKeyCode: UInt32? = nil) async {
        guard !isCapturingSelection else { return }
        isCapturingSelection = true
        defer { isCapturingSelection = false }
        cancelStream()
        beginFreshPanelSizing()
        mode = .translate
        screenshot = nil
        resetFollowUp()
        isEditingSource = false
        needsKeyWindow = false
        refreshPermissions()
        clipboardHistory.beginInternalCopy()
        let captured = await SelectionCapture.readSelectedText(
            fromMenu: fromMenu,
            triggerKeyCode: triggerKeyCode.map { CGKeyCode($0) }
        )
        clipboardHistory.endInternalCopy()
        switch captured {
        case .text(let text):
            captureReadingSnapshot(selectedHint: text)
            sourceText = text
            resultText = ""
            lastError = nil
            showAccessibilityRecovery = false
            showPanel()
            await runCurrentTask()
        case .accessibilityDenied:
            sourceText = ""
            resultText = ""
            showAccessibilityRecovery = true
            lastError = "当前应用未获得「辅助功能」权限。请在系统设置中授权（macOS 26/27+ 位于「隐私与安全 → 系统与 App 保护覆盖」，点击左下角「+ → 最近请求」添加琉璃）；若已开启仍报错，请点下方「重置并重新申请」。"
            showPanel()
        case .passwordField:
            sourceText = ""
            resultText = ""
            showAccessibilityRecovery = false
            lastError = "不能读取密码输入框。"
            showPanel()
        case .empty:
            sourceText = ""
            resultText = ""
            showAccessibilityRecovery = false
            lastError = "没有读取到选中文字。请先用光标选中文字后再按快捷键。"
            showPanel()
        }
    }

    private func captureAndRun(mode: TaskMode) async {
        clipboardHistory.dismiss(restore: false)
        beginFreshPanelSizing()
        self.mode = mode
        resetFollowUp()
        isEditingSource = false
        needsKeyWindow = false
        captureReadingSnapshot()
        guard let image = await captureRegion() else { return }
        screenshot = image
        sourceText = ""
        resultText = ""
        lastError = nil
        showAccessibilityRecovery = false
        isRecognizingLocalOCR = mode != .latex
        // Show panel immediately with skeleton state while VisionOCR runs off-main
        showPanel()
        if mode != .latex {
            let recognized = await Task.detached(priority: .userInitiated) {
                VisionOCR.recognize(image)
            }.value
            if screenshot === image, sourceText.isEmpty {
                sourceText = recognized
            }
        }
        isRecognizingLocalOCR = false
        await runCurrentTask()
    }

    private func silentOCRAsync() async {
        guard !isSelectingRegion else { return }
        needsKeyWindow = false
        hideIfAllowed(restoreFocus: false)
        guard let image = await captureRegion(showErrorPanel: false) else { return }
        var copy = OCRCopy()
        let draft = VisionOCR.recognize(image)
        if copy.publish(draft) { Toast.show("已复制（本地 OCR）") }
        guard enhanceSilentOCR, let jpeg = ScreenCapture.jpegBase64(image) else { return }
        let id = UUID().uuidString
        let request = DaemonClient.TaskRequest(
            id: id, mode: .ocr, conversationId: id, text: draft.isEmpty ? nil : draft,
            imageBase64: jpeg, mimeType: "image/jpeg", targetLang: targetLang.rawValue
        )
        do {
            // A background task must never consume another panel's partial output.
            let result = try await DaemonClient.shared.completedText(request)
            guard !result.isEmpty else { return }
            record(HistoryEntry(id: id, timestamp: Date(), mode: .ocr, source: draft,
                                result: result, targetLang: request.targetLang))
            if copy.publish(result) { Toast.show("已精修并复制") }
        } catch {
            if draft.isEmpty { Toast.show("OCR 未完成") }
        }
    }

    private func captureRegion(showErrorPanel: Bool = true) async -> NSImage? {
        hideIfAllowed(restoreFocus: false)
        isPinned = false
        isSelectingRegion = true
        defer {
            isSelectingRegion = false
            ScreenshotOverlayController.shared.dismiss()
        }
        try? await Task.sleep(for: .milliseconds(150))
        guard let rect = await ScreenshotOverlayController.shared.selectRegion() else { return nil }
        let windowNumbers = ScreenshotOverlayController.shared.windowNumbers
        if let image = await ScreenCapture.image(rect: rect, excludingWindowNumbers: windowNumbers) {
            return image
        }
        ScreenshotOverlayController.shared.dismiss()
        try? await Task.sleep(for: .milliseconds(80))
        if let image = await ScreenCapture.image(rect: rect) {
            return image
        }
        lastError = screenRecordingTrusted
            ? "截图失败。可到系统设置 → 隐私与安全性 → 屏幕录制里确认已打开琉璃，然后重试。"
            : "截图失败：当前进程还没有屏幕录制权限。请在系统设置里打开琉璃，然后到设置页点「重启琉璃使权限生效」。"
        if showErrorPanel { showPanel() }
        return nil
    }

    private func record(_ entry: HistoryEntry) {
        if let first = history.first, first.mode == entry.mode,
           first.source == entry.source, first.result == entry.result { return }
        history.insert(entry, at: 0)
        history = Array(history.prefix(HistoryStore.limit))
        do { try historyStore.save(history) }
        catch { lastError = "翻译历史保存失败" }
    }

    func clearHistory() {
        do {
            try historyStore.clear()
            history = []
        } catch { lastError = "翻译历史清空失败" }
    }

    private func runCurrentTask(bypassCache: Bool = false) async {
        cancelStream(abortDaemon: false)
        let token = streamGeneration
        await DaemonClient.shared.abort()
        guard streamGeneration == token else { return }
        followUpOpen = false
        followUpDraft = ""
        followUpMessages = []
        streamingFollowUp = false
        canContinueSession = false
        vocabItems = []
        wikiRefs = []
        capturedWikiKeys = []
        conversationID = UUID().uuidString
        let roots = activeWikiRoots
        let defRoot = effectiveDefaultWikiRoot
        let wantVocab = enableDictionaryHighlight && (mode == .translate || mode == .ocrTranslate)
        let request = DaemonClient.TaskRequest(
            id: UUID().uuidString,
            mode: mode,
            conversationId: conversationID,
            text: sourceText.isEmpty ? nil : sourceText,
            reading: activeReadingText,
            wikiRoot: defRoot.isEmpty ? nil : defRoot,
            wikiRoots: roots.isEmpty ? nil : roots,
            defaultWikiRoot: defRoot.isEmpty ? nil : defRoot,
            includeVocab: wantVocab,
            noCache: bypassCache,
            imageBase64: screenshot.flatMap { ScreenCapture.jpegBase64($0) },
            mimeType: screenshot == nil ? nil : "image/jpeg",
            targetLang: targetLang.rawValue
        )
        guard request.text != nil || request.imageBase64 != nil else {
            lastError = "没有可处理的内容"
            return
        }

        isStreaming = true
        isEditingSource = false
        lockedStreamPanelWidth = LiuliTheme.smartPanelWidth(
            sourceText: sourceText,
            resultText: "",
            mode: mode,
            followUpOpen: false,
            isEditingSource: false,
            hasImage: screenshot != nil
        )
        panelSizingGeneration &+= 1
        resultText = ""
        lastError = nil
        status = "生成中…"

        streamTask = Task { [weak self] in
            guard let self else { return }
            var rawStream = ""
            do {
                try await DaemonClient.shared.stream(
                    request,
                    onVocab: { items in
                        await MainActor.run {
                            guard self.streamGeneration == token else { return }
                            self.vocabItems = items
                        }
                    },
                    onWikiRefs: { refs in
                        await MainActor.run {
                            guard self.streamGeneration == token else { return }
                            self.wikiRefs = refs
                        }
                    }
                ) { delta in
                    await MainActor.run {
                        guard self.streamGeneration == token else { return }
                        rawStream += delta
                        if self.mode == .ocrTranslate {
                            let live = OcrTranslateSplit.parseStreaming(rawStream)
                            if let src = live.source, !src.isEmpty {
                                self.sourceText = src
                            }
                            self.resultText = live.translation
                        } else {
                            self.resultText = rawStream
                        }
                    }
                }
                guard self.streamGeneration == token else { return }
                if self.mode == .ocrTranslate {
                    let split = OcrTranslateSplit.parse(rawStream)
                    self.sourceText = split.source.isEmpty ? self.sourceText : split.source
                    self.resultText = split.translation.isEmpty ? split.raw : split.translation
                }
                if self.mode == .latex, !self.resultText.isEmpty {
                    self.resultText = LatexSanitize.forCopy(self.resultText)
                }
                self.isStreaming = false
                self.canContinueSession = true
                self.status = self.daemonConnected ? "已连接 \(self.modelName)" : "完成"
                if !self.resultText.isEmpty {
                    self.record(HistoryEntry(
                        id: request.id, timestamp: Date(), mode: request.mode,
                        source: self.sourceText, result: self.resultText, targetLang: request.targetLang
                    ))
                }
                self.focusDirectFollowUpIfReady()
            } catch is CancellationError {
                guard self.streamGeneration == token else { return }
                self.isStreaming = false
            } catch {
                guard self.streamGeneration == token else { return }
                self.isStreaming = false
                self.lastError = error.localizedDescription
                self.status = "出错"
            }
        }
        await streamTask?.value
    }
}
