import AppKit
import ClipboardMac
import Foundation
import Observation

@MainActor
@Observable
final class AppState {
    let clipboardHistory = ClipboardHistory()
    var mode: TaskMode = .translate
    var targetLang: TargetLang = .zh
    var sourceText = ""
    var resultText = ""
    var isStreaming = false
    var isPinned = false
    var isPanelVisible = false
    var needsKeyWindow = false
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
    var followUpOpen = false
    var followUpDraft = ""
    var followUpMessages: [FollowUpMessage] = []
    var streamingFollowUp = false
    var canContinueSession = false
    var readingSnapshot = ReadingSnapshot()
    var wikiRoot = ""

    var onShowPanel: (() -> Void)?
    var onHidePanel: (() -> Void)?
    var onFollowUpOpen: (() -> Void)?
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
        selectedModelID = defaults.string(forKey: "liuli.model") ?? ""
        enhanceSilentOCR = defaults.object(forKey: "liuli.enhanceSilentOCR") as? Bool ?? true
        wikiRoot = defaults.string(forKey: "liuli.wikiRoot") ?? WikiLookup.defaultRoot()
        history = historyStore.load()
        let storedW = defaults.double(forKey: "liuli.panelW")
        let storedH = defaults.double(forKey: "liuli.panelH")
        if storedW >= 320, storedH >= 140 {
            panelManualSize = CGSize(width: storedW, height: storedH)
        }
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
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", path]
        try? task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            NSApp.terminate(nil)
        }
    }

    func persist() {
        defaults.set(targetLang.rawValue, forKey: "liuli.targetLang")
        defaults.set(selectedModelID, forKey: "liuli.model")
        defaults.set(enhanceSilentOCR, forKey: "liuli.enhanceSilentOCR")
        defaults.set(wikiRoot, forKey: "liuli.wikiRoot")
        if let size = panelManualSize {
            defaults.set(size.width, forKey: "liuli.panelW")
            defaults.set(size.height, forKey: "liuli.panelH")
        } else {
            defaults.removeObject(forKey: "liuli.panelW")
            defaults.removeObject(forKey: "liuli.panelH")
        }
    }

    func persistPanelSize(_ size: CGSize) {
        panelManualSize = size
        persist()
    }

    func resetPanelSize() {
        panelManualSize = nil
        persist()
        onPanelResizeReset?()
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
        streamingFollowUp = false
        if abortDaemon && hadStream {
            Task { await DaemonClient.shared.abort() }
        }
    }

    func inputTranslate() {
        clipboardHistory.dismiss(restore: false)
        cancelStream()
        mode = .translate
        screenshot = nil
        sourceText = ""
        resultText = ""
        lastError = nil
        showAccessibilityRecovery = false
        resetFollowUp()
        captureReadingSnapshot()
        needsKeyWindow = true
        showPanel()
    }

    func silentOCR() {
        Task { await silentOCRAsync() }
    }

    func retry() {
        Task { await runCurrentTask() }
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

    func hideIfAllowed() {
        guard !isPinned, !isSelectingRegion else { return }
        cancelStream()
        resetFollowUp()
        isPanelVisible = false
        needsKeyWindow = false
        onHidePanel?()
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
        mode = entry.mode
        sourceText = entry.source
        resultText = entry.result
        lastError = nil
        showAccessibilityRecovery = false
        screenshot = nil
        resetFollowUp()
        showPanel()
    }

    func expandFollowUp() {
        guard !followUpOpen else { return }
        let hasContent = !resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasContent, !isStreaming else { return }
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

    private func resetFollowUp() {
        followUpOpen = false
        followUpDraft = ""
        followUpMessages = []
        streamingFollowUp = false
        canContinueSession = false
        conversationID = UUID().uuidString
        readingSnapshot = ReadingSnapshot()
    }

    private func captureReadingSnapshot() {
        let snap = ReadingCapture.snapshot()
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
        let wiki = wikiRoot.trimmingCharacters(in: .whitespacesAndNewlines)

        let request = DaemonClient.TaskRequest(
            id: UUID().uuidString,
            mode: mode,
            action: action,
            keepSession: canContinueSession,
            conversationId: conversationID,
            text: text,
            context: context.isEmpty ? nil : context,
            reading: readingSnapshot.formatted().isEmpty ? nil : readingSnapshot.formatted(),
            wikiRoot: wiki.isEmpty ? nil : wiki,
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
                try await DaemonClient.shared.stream(request) { delta in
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
        mode = .translate
        screenshot = nil
        resetFollowUp()
        needsKeyWindow = false
        refreshPermissions()
        clipboardHistory.beginInternalCopy()
        let captured = await SelectionCapture.readSelectedText(
            fromMenu: fromMenu,
            triggerKeyCode: triggerKeyCode.map { CGKeyCode($0) }
        )
        clipboardHistory.endInternalCopy()
        captureReadingSnapshot()
        switch captured {
        case .text(let text):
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
            lastError = "当前应用未获得「辅助功能」权限。若系统设置里已显示开启（通常是更新版本或路径变更导致旧签名残留，仅开关一次不会生效），请点击下方「重置并重新申请」，或在系统设置里选中「琉璃」点「-」删除后重新添加。"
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
        self.mode = mode
        resetFollowUp()
        needsKeyWindow = false
        captureReadingSnapshot()
        guard let image = await captureRegion() else { return }
        screenshot = image
        sourceText = mode == .latex ? "" : VisionOCR.recognize(image)
        resultText = ""
        lastError = nil
        showAccessibilityRecovery = false
        showPanel()
        await runCurrentTask()
    }

    private func silentOCRAsync() async {
        guard !isSelectingRegion else { return }
        needsKeyWindow = false
        hideIfAllowed()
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
        hideIfAllowed()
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

    private func runCurrentTask() async {
        cancelStream(abortDaemon: false)
        let token = streamGeneration
        await DaemonClient.shared.abort()
        guard streamGeneration == token else { return }
        followUpOpen = false
        followUpDraft = ""
        followUpMessages = []
        streamingFollowUp = false
        canContinueSession = false
        conversationID = UUID().uuidString
        let request = DaemonClient.TaskRequest(
            id: UUID().uuidString,
            mode: mode,
            conversationId: conversationID,
            text: sourceText.isEmpty ? nil : sourceText,
            imageBase64: screenshot.flatMap { ScreenCapture.jpegBase64($0) },
            mimeType: screenshot == nil ? nil : "image/jpeg",
            targetLang: targetLang.rawValue
        )
        guard request.text != nil || request.imageBase64 != nil else {
            lastError = "没有可处理的内容"
            return
        }

        isStreaming = true
        resultText = ""
        lastError = nil
        status = "生成中…"

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await DaemonClient.shared.stream(request) { delta in
                    await MainActor.run {
                        guard self.streamGeneration == token else { return }
                        self.resultText += delta
                    }
                }
                guard self.streamGeneration == token else { return }
                if self.mode == .ocrTranslate {
                    let split = OcrTranslateSplit.parse(self.resultText)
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
