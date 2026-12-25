import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class OverlayPanelController {
    private let state: AppState
    private var panel: FloatingGlassPanel?
    private var hosting: NSHostingView<FloatingPanelSurface<OverlayRoot>>?
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private var visibilityToken = 0
    private var lastAutoHeight: CGFloat = 180
    private var appliedSizingGeneration = -1
    private var taskPeakHeight: CGFloat = 0

    var windowForTesting: NSPanel? { panel }

    init(state: AppState) {
        self.state = state
        state.onShowPanel = { [weak self] in self?.show() }
        state.onHidePanel = { [weak self] restoreFocus in self?.hide(restoreFocus: restoreFocus) }
        state.onFollowUpOpen = { [weak self] in
            self?.openFollowUpLayout()
        }
        state.onFocusFollowUp = { [weak self] in
            self?.activateAndFocusFollowUp()
        }
    }

    func show() {
        visibilityToken += 1
        state.updater.checkIfStale()
        let panel = ensurePanel()
        let alreadyOpen = panel.isVisible && panel.alphaValue > 0.5
        if !alreadyOpen {
            let myPID = ProcessInfo.processInfo.processIdentifier
            if let front = NSWorkspace.shared.frontmostApplication,
               front.processIdentifier != myPID
            {
                previousApp = front
                previousWindow = nil
            } else if let key = NSApp.keyWindow, key !== panel {
                previousWindow = key
            }
            position(panel)
        }
        panel.allowKey = state.needsKeyWindow
        if state.needsKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            if state.isEditingSource {
                focusSourceEditorIfNeeded(in: panel)
            } else {
                focusFollowUpFieldIfNeeded(in: panel)
            }
        }
        if panel.alphaValue < 1 || !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.orderFrontRegardless()
        }
        if state.needsKeyWindow {
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let self, let panel, self.state.isPanelVisible else { return }
                if self.state.isEditingSource {
                    self.focusSourceEditorIfNeeded(in: panel)
                } else {
                    self.focusFollowUpFieldIfNeeded(in: panel)
                }
            }
        }
    }

    func activateAndFocusFollowUp() {
        guard state.isPanelVisible, !state.isEditingSource else { return }
        let panel = ensurePanel()
        panel.allowKey = true
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        focusFollowUpFieldIfNeeded(in: panel)
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.state.isPanelVisible, !self.state.isEditingSource else { return }
            self.focusFollowUpFieldIfNeeded(in: panel)
        }
    }

    private func focusFollowUpFieldIfNeeded(in panel: OverlayPanel) {
        guard !state.isEditingSource, !state.isStreaming else { return }
        panel.contentView?.layoutSubtreeIfNeeded()
        if let editor = panel.firstResponder as? NSTextView,
           let owner = editor.delegate as? NSTextField,
           owner.placeholderString == "继续追问"
        {
            return
        }
        if let tf = Self.findFollowUpTextField(in: hosting) {
            panel.makeFirstResponder(tf)
        }
    }

    private static func findFollowUpTextField(in root: NSView?) -> NSTextField? {
        guard let root else { return nil }
        if let tf = root as? NSTextField, tf.placeholderString == "继续追问" {
            return tf
        }
        for sub in root.subviews {
            if let found = findFollowUpTextField(in: sub) {
                return found
            }
        }
        return nil
    }

    private func focusSourceEditorIfNeeded(in panel: OverlayPanel) {
        panel.contentView?.layoutSubtreeIfNeeded()
        if let tv = panel.firstResponder as? NSTextView, tv.isEditable {
            return
        }
        if let tv = Self.findEditableTextView(in: hosting) {
            panel.makeFirstResponder(tv)
        }
    }

    private static func findEditableTextView(in root: NSView?) -> NSTextView? {
        guard let root else { return nil }
        if let tv = root as? NSTextView, tv.isEditable {
            return tv
        }
        for sub in root.subviews {
            if let found = findEditableTextView(in: sub) {
                return found
            }
        }
        return nil
    }

    func hide(restoreFocus: Bool = true) {
        visibilityToken += 1
        let token = visibilityToken
        VocabFloatingCardController.shared.dismiss()
        state.panelManualSize = nil
        state.lockedStreamPanelWidth = nil
        taskPeakHeight = 0
        guard let panel, panel.isVisible else { return }
        let canRestore = restoreFocus && NSApp.isActive && panel.isKeyWindow
        panel.minCardSize = NSSize(width: LiuliTheme.minPanelWidth, height: 140)
        if canRestore {
            panel.alphaValue = 0
            panel.orderOut(nil)
            let myPID = ProcessInfo.processInfo.processIdentifier
            if let app = previousApp, app.processIdentifier != myPID, !app.isTerminated {
                app.activate(options: [])
            } else if let win = previousWindow, win.isVisible {
                win.makeKeyAndOrderFront(nil)
            }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.visibilityToken == token, !self.state.isPanelVisible else { return }
                panel.orderOut(nil)
            }
        }
    }

    private func ensurePanel() -> FloatingGlassPanel {
        if let panel { return panel }
        let panel = GlassChrome.makePanel(
            kind: .translationOverlay,
            contentRect: NSRect(x: 0, y: 0, width: LiuliTheme.panelWidth, height: 220),
            level: .floating,
            allowKey: false,
            locksSize: false,
            movableByBackground: true,
            sharingType: .none
        )
        panel.minCardSize = NSSize(width: 320, height: state.followUpOpen ? 300 : 140)
        panel.maxCardSize = NSSize(width: 900, height: 900)

        state.onPanelResizeReset = { [weak self] in self?.resetToAutoSize() }

        let root = OverlayRoot(state: state) { [weak self] metric in
            self?.applyContentMetric(metric)
        }
        let hosting = GlassChrome.installContent(root, into: panel, cornerRadius: LiuliTheme.panelRadius)
        self.panel = panel
        self.hosting = hosting
        updateHostingSizing()
        panel.onLiveResizeWillStart = { [weak self] in
            VocabFloatingCardController.shared.dismiss()
            self?.liveResizeStarted()
        }
        panel.onLiveResizeDidEnd = { [weak self] in
            self?.liveResizeEnded()
        }
        panel.onResizeReset = { [weak self] in
            self?.state.resetPanelSize()
        }
        panel.onWindowDragStarted = {
            VocabFloatingCardController.shared.dismiss()
        }
        return panel
    }

    private var applyingSize = false

    private func updateHostingSizing() {
        guard #available(macOS 13.0, *) else { return }
        // Never allow NSHostingView to auto-resize the NSPanel from bottom-left;
        // OverlayPanelController manages top-anchored frame transitions explicitly.
        hosting?.sizingOptions = []
    }

    private func resetToAutoSize() {
        state.panelLiveResizing = false
        state.panelManualSize = nil
        taskPeakHeight = 0
        updateHostingSizing()
        if state.followUpOpen {
            openFollowUpLayout()
        } else if lastAutoHeight > 0 {
            resizePanel(to: lastAutoHeight, growOnly: false)
        }
    }

    private func liveResizeStarted() {
        applyingSize = true
        state.panelLiveResizing = true
        if #available(macOS 13.0, *) {
            hosting?.sizingOptions = []
        }
    }

    private func liveResizeEnded() {
        applyingSize = false
        state.panelLiveResizing = false
        if let panel {
            state.persistPanelSize(panel.cardFrame.size)
        }
        updateHostingSizing()
    }

    private func applyContentMetric(_ metric: PanelLayoutMetric) {
        guard !state.panelLiveResizing, !state.followUpOpen else { return }
        guard metric.size.width > 0, metric.size.height > 0 else { return }
        lastAutoHeight = metric.size.height
        if appliedSizingGeneration != state.panelSizingGeneration {
            appliedSizingGeneration = state.panelSizingGeneration
            taskPeakHeight = 0
        }
        guard state.panelManualSize == nil else { return }
        // While primary translation streams, grow monotonically within the current task so skeleton -> line-1
        // never bounces upward, while a brand-new task can still start from a compact height.
        if metric.isStreaming {
            taskPeakHeight = max(taskPeakHeight, metric.size.height)
            resizePanel(to: taskPeakHeight, growOnly: false)
        } else {
            taskPeakHeight = 0
            resizePanel(to: metric.size.height, growOnly: false)
        }
    }

    private func targetAutoWidth(for visible: NSRect) -> CGFloat {
        min(max(state.preferredAutoPanelWidth, LiuliTheme.minPanelWidth), max(LiuliTheme.minPanelWidth, visible.width - 24))
    }

    private func openFollowUpLayout() {
        guard state.followUpOpen else { return }
        let panel = ensurePanel()
        updateHostingSizing()
        let screen = panel.screen?.visibleFrame
            ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.visibleFrame, false) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let cap = LiuliTheme.followUpMaxHeight(for: screen.height)
        panel.minCardSize = NSSize(width: LiuliTheme.minPanelWidth, height: min(300, cap))
        let targetHeight: CGFloat
        if let manual = state.panelManualSize {
            targetHeight = min(max(manual.height, 360), cap)
        } else {
            let base = max(panel.cardFrame.height, lastAutoHeight)
            targetHeight = min(max(base + 210, 460), cap)
        }
        // Expand once synchronously when follow-up opens and keep the window frame locked
        // so the composer box at the bottom never bounces during streaming or typing.
        resizePanel(to: targetHeight, growOnly: true)
    }

    private func resizePanel(to rawHeight: CGFloat, growOnly: Bool) {
        guard let panel, !applyingSize else { return }
        let screen = panel.screen?.visibleFrame
            ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.visibleFrame, false) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let width: CGFloat
        if let manual = state.panelManualSize {
            width = min(max(manual.width, LiuliTheme.minPanelWidth), max(LiuliTheme.minPanelWidth, screen.width - 24))
        } else {
            width = targetAutoWidth(for: screen)
        }
        let cap = state.followUpOpen
            ? LiuliTheme.followUpMaxHeight(for: screen.height)
            : screen.height - 24
        let minH: CGFloat = state.followUpOpen ? min(300, cap) : 120
        var height = min(max(ceil(rawHeight), minH), cap)
        if growOnly {
            height = max(height, min(panel.cardFrame.height, cap))
            height = min(height, cap)
        }
        panel.minCardSize = NSSize(width: LiuliTheme.minPanelWidth, height: state.followUpOpen ? min(300, cap) : 140)
        var frame = panel.cardFrame
        let top = frame.height > 40 ? frame.maxY : NSEvent.mouseLocation.y + 12
        frame.size = NSSize(width: width, height: height)
        frame.origin.x = min(max(frame.origin.x, screen.minX + 12), screen.maxX - width - 12)
        frame.origin.y = top - height
        if frame.minY < screen.minY + 12 { frame.origin.y = screen.minY + 12 }
        if frame.maxY > screen.maxY - 12 { frame.origin.y = screen.maxY - 12 - height }
        if abs(frame.height - panel.cardFrame.height) > 0.5 || abs(frame.width - panel.cardFrame.width) > 0.5
            || abs(frame.origin.x - panel.cardFrame.origin.x) > 0.5
        {
            applyingSize = true
            panel.applyProgrammaticFrame(frame, display: true)
            applyingSize = false
        }
    }

    private func position(_ panel: FloatingGlassPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.visibleFrame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        var frame = panel.cardFrame
        let autoWidth = targetAutoWidth(for: visible)
        if let manual = state.panelManualSize {
            frame.size = NSSize(
                width: min(max(manual.width, LiuliTheme.minPanelWidth), max(LiuliTheme.minPanelWidth, visible.width - 24)),
                height: min(max(manual.height, 140), max(140, visible.height - 24))
            )
        } else if !state.followUpOpen {
            lastAutoHeight = 160
            taskPeakHeight = 0
            frame.size = NSSize(width: autoWidth, height: 160)
        } else if frame.width < 100 {
            frame.size = NSSize(width: autoWidth, height: 460)
        }
        var origin = NSPoint(x: mouse.x + 18, y: mouse.y - frame.height - 12)
        origin.x = min(max(origin.x, visible.minX + 12), visible.maxX - frame.width - 12)
        origin.y = min(max(origin.y, visible.minY + 12), visible.maxY - frame.height - 12)
        applyingSize = true
        panel.applyProgrammaticFrame(NSRect(origin: origin, size: frame.size), display: false)
        applyingSize = false
    }
}

private struct EditorChromeStripper: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { GlassChrome.stripFocusAndScrollChrome(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { GlassChrome.stripFocusAndScrollChrome(from: nsView) }
    }
}

struct PanelLayoutMetric: Equatable {
    var size: CGSize = .zero
    var isStreaming: Bool = false
}

private struct PanelSizeKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue = PanelLayoutMetric()
    static func reduce(value: inout PanelLayoutMetric, nextValue: () -> PanelLayoutMetric) {
        let next = nextValue()
        if next.size.width > 0 && next.size.height > 0 {
            value = next
        }
    }
}

struct OverlayRoot: View {
    @Bindable var state: AppState
    var onMetric: (PanelLayoutMetric) -> Void

    private var fillsWindow: Bool {
        state.panelManualSize != nil || state.panelLiveResizing || state.followUpOpen
    }

    private var targetAutoWidth: CGFloat {
        let visibleWidth = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.visibleFrame, false) }
            ?? NSScreen.main)?.visibleFrame.width ?? 1440
        return min(max(state.preferredAutoPanelWidth, LiuliTheme.minPanelWidth), max(LiuliTheme.minPanelWidth, visibleWidth - 24))
    }

    var body: some View {
        Group {
            if fillsWindow {
                OverlayView()
                    .environment(state)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                OverlayView()
                    .environment(state)
                    .frame(width: targetAutoWidth, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: PanelSizeKey.self,
                                value: PanelLayoutMetric(size: geo.size, isStreaming: state.isStreaming)
                            )
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .onPreferenceChange(PanelSizeKey.self, perform: onMetric)
    }
}

struct OverlayView: View {
    @Environment(AppState.self) private var state
    @FocusState private var sourceFocused: Bool
    @FocusState private var followUpFocused: Bool
    @State private var followUpMiddleHeight: CGFloat = 0
    @State private var activeVocabID: String?

    private var fillsWindow: Bool {
        state.panelManualSize != nil || state.panelLiveResizing || state.followUpOpen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LiuliTheme.sectionSpacing) {
            header
            if state.followUpOpen {
                followUpMiddle
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if let error = state.lastError, !error.isEmpty {
                    errorBanner(error)
                }
                followUpComposer
                footer
            } else {
                translateBody
                if fillsWindow {
                    Spacer(minLength: 0)
                }
                if showsInlineFollowUpComposer {
                    followUpComposer
                }
                if let error = state.lastError, !error.isEmpty {
                    errorBanner(error)
                } else if state.daemonConnected, state.models.isEmpty, state.modelName.isEmpty {
                    modelOnboardingBanner
                }
                footer
            }
        }
        .padding(LiuliTheme.panelPadding)
        .overlay(alignment: .top) {
            // Top 16pt padding strip above header is also a native window-drag zone
            PanelDragHandle {
                if state.panelManualSize != nil {
                    state.resetPanelSize()
                }
            }
            .frame(height: LiuliTheme.panelPadding)
        }
        .frame(
            minWidth: LiuliTheme.minPanelWidth,
            maxWidth: fillsWindow ? .infinity : state.preferredAutoPanelWidth,
            minHeight: fillsWindow ? 140 : nil,
            maxHeight: fillsWindow ? .infinity : nil,
            alignment: .topLeading
        )
        .transaction { tx in
            // Disable implicit layout animations inside the floating panel so streaming lines never spring/bounce.
            tx.animation = nil
        }
        .task {
            await state.refreshCatalog()
        }
        .focusable(false)
        .focusEffectDisabled()
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var translateBody: some View {
        screenshotBlock
        if showsSource {
            sourceBlock
            Divider().opacity(0.12)
        }
        resultBlock
    }

    @ViewBuilder
    private var followUpMiddle: some View {
        GeometryReader { viewportGeo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: LiuliTheme.sectionSpacing) {
                        screenshotBlock
                        if showsSource {
                            sourceBlockWithoutInnerScroll
                            Divider().opacity(0.12)
                        }
                        resultBlockWithoutInnerScroll
                        followUpMessages
                        Color.clear.frame(height: 1).id("follow-up-tail")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                        }
                    )
                }
                .scrollIndicators(.never)
                .clipped()
                .onPreferenceChange(ContentHeightKey.self) { height in
                    guard abs(height - followUpMiddleHeight) > 0.5 else { return }
                    let wasOverflowing = followUpMiddleHeight > viewportGeo.size.height + 2
                    followUpMiddleHeight = height
                    let nowOverflowing = height > viewportGeo.size.height + 2
                    if state.streamingFollowUp && nowOverflowing && !wasOverflowing {
                        scrollToFollowUpTail(proxy)
                    }
                }
                .onChange(of: state.followUpMessages.count) { _, _ in
                    DispatchQueue.main.async {
                        guard followUpMiddleHeight > viewportGeo.size.height + 2 else { return }
                        scrollToFollowUpTail(proxy)
                    }
                }
                .onChange(of: state.followUpMessages.last?.text) { _, _ in
                    guard state.streamingFollowUp,
                          followUpMiddleHeight > viewportGeo.size.height + 2
                    else { return }
                    scrollToFollowUpTail(proxy)
                }
            }
        }
    }

    private func scrollToFollowUpTail(_ proxy: ScrollViewProxy) {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            proxy.scrollTo("follow-up-tail", anchor: .bottom)
        }
    }

    @ViewBuilder
    private var screenshotBlock: some View {
        if let image = state.screenshot, state.mode != .ocr, state.mode != .ocrTranslate {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxHeight: 72)
                .clipShape(RoundedRectangle(cornerRadius: LiuliTheme.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: LiuliTheme.cardRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
        }
    }

    private func errorBanner(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(error)
                .font(LiuliTheme.captionFont)
                .foregroundStyle(.red.opacity(0.9))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if state.showAccessibilityRecovery && !state.accessibilityTrusted {
                HStack(spacing: 8) {
                    Button("重置并重新申请") {
                        state.resetAndPromptAccessibility()
                    }
                    .controlSize(.small)
                    Button("打开辅助功能设置…") {
                        Permissions.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
            } else if state.models.isEmpty && state.modelName.isEmpty {
                Button("前往「设置 → 账号」登录供应商 →") {
                    state.isPinned = false
                    state.hideIfAllowed(restoreFocus: false)
                    state.openSettingsTab(.accounts)
                }
                .buttonStyle(.link)
                .font(LiuliTheme.captionFont)
            }
        }
    }

    private var modelOnboardingBanner: some View {
        HStack(spacing: 6) {
            Text("尚未登录模型供应商")
                .font(LiuliTheme.captionFont)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("前往「设置 → 账号」→") {
                state.isPinned = false
                state.hideIfAllowed(restoreFocus: false)
                state.openSettingsTab(.accounts)
            }
            .buttonStyle(.link)
            .font(LiuliTheme.captionFont)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let badge = state.activeContextBadge {
                HStack(spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9, weight: .semibold))
                        Text(badge)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .overlay {
                        PanelDragHandle {
                            if state.panelManualSize != nil {
                                state.resetPanelSize()
                            }
                        }
                    }
                    Button {
                        state.dismissCurrentContext()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .help("本次忽略阅读环境上下文")
                }
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule().fill(Color.primary.opacity(0.06))
                )
            }
            PanelDragHandle {
                if state.panelManualSize != nil {
                    state.resetPanelSize()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .help(state.panelManualSize != nil ? "拖拽移动面板 · 双击恢复智能尺寸" : "拖拽移动面板")
            IconButton(
                systemName: state.isPinned ? "pin.fill" : "pin",
                help: "钉住面板",
                emphasized: state.isPinned
            ) {
                state.isPinned.toggle()
            }
            IconButton(systemName: "xmark", help: "关闭") {
                state.isPinned = false
                state.hideIfAllowed()
            }
        }
        .frame(height: 22)
    }

    private func sectionTitle(
        _ title: String,
        copy: @escaping () -> Void,
        enabled: Bool,
        speakText: String? = nil,
        speakTag: String? = nil,
        editAction: (() -> Void)? = nil,
        submitAction: (() -> Void)? = nil,
        retry: (() -> Void)? = nil,
        wikiCapture: (() -> Void)? = nil,
        wikiCaptured: Bool = false
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(LiuliTheme.captionFont(scale: state.panelFontScale).weight(.semibold))
                .foregroundStyle(Color.secondary)
            CheckmarkIconButton(
                systemName: "doc.on.doc",
                help: "拷贝\(title)",
                enabled: enabled,
                action: copy
            )
            if let speakTag, let speakText {
                let speaking = state.speech.speakingTag == speakTag
                CheckmarkIconButton(
                    systemName: speaking ? "stop.fill" : "speaker.wave.2",
                    help: speaking ? "停止朗读" : "朗读\(title)",
                    enabled: !speakText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    active: speaking,
                    showCheckOnTap: false
                ) {
                    state.speech.toggleSpeak(speakText, tag: speakTag)
                }
            }
            if let editAction {
                CheckmarkIconButton(
                    systemName: "pencil",
                    help: "编辑原文",
                    showCheckOnTap: false,
                    action: editAction
                )
            }
            if let retry {
                CheckmarkIconButton(
                    systemName: "arrow.clockwise",
                    help: "重试",
                    enabled: !state.isStreaming && (!state.sourceText.isEmpty || state.screenshot != nil),
                    showCheckOnTap: false,
                    action: retry
                )
            }
            if let wikiCapture, !state.effectiveDefaultWikiRoot.isEmpty {
                CheckmarkIconButton(
                    systemName: wikiCaptured ? "checkmark" : "bookmark",
                    help: "一键记入默认 llm-wiki",
                    enabled: enabled && !state.isCapturingWiki,
                    active: wikiCaptured,
                    action: wikiCapture
                )
            }
            PanelDragHandle()
                .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 18)
            if let submitAction {
                Button(action: submitAction) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(
                            !state.isStreaming && !state.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.accentColor
                                : Color.secondary.opacity(0.35)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(state.isStreaming || state.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("开始翻译 · ⌘↩")
            }
        }
    }

    @ViewBuilder
    private var sourceEditorField: some View {
        ZStack(alignment: .topLeading) {
            if state.sourceText.isEmpty {
                Text("输入或粘贴文字…（⌘↩ 翻译）")
                    .font(LiuliTheme.bodyFont(scale: state.panelFontScale))
                    .foregroundStyle(Color.secondary.opacity(0.45))
                    .padding(.top, 1)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: Bindable(state).sourceText)
                .font(LiuliTheme.bodyFont(scale: state.panelFontScale))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focusEffectDisabled()
                .focused($sourceFocused)
                .background(EditorChromeStripper())
                .frame(minHeight: 48, maxHeight: sourceMaxHeight)
        }
        .onAppear {
            sourceFocused = true
        }
        .onChange(of: state.sourceFocusNonce) { _, _ in
            sourceFocused = true
        }
    }

    @ViewBuilder
    private var sourceBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(
                "原文",
                copy: state.copySource,
                enabled: !state.sourceText.isEmpty,
                speakText: state.sourceText,
                speakTag: "source",
                editAction: !state.isEditingSource && !state.sourceText.isEmpty ? {
                    state.beginEditingSource()
                } : nil,
                submitAction: state.isEditingSource ? { state.retry() } : nil
            )
            if state.isEditingSource {
                sourceEditorField
            } else if state.isRecognizingLocalOCR && state.sourceText.isEmpty {
                SkeletonPlaceholderView(lines: 1)
            } else if !state.sourceText.isEmpty {
                GlassScrollView(maxHeight: sourceMaxHeight) {
                    sourceTextView
                }
            }
        }
    }

    @ViewBuilder
    private var sourceBlockWithoutInnerScroll: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(
                "原文",
                copy: state.copySource,
                enabled: !state.sourceText.isEmpty,
                speakText: state.sourceText,
                speakTag: "source",
                editAction: !state.isEditingSource && !state.sourceText.isEmpty ? {
                    state.beginEditingSource()
                } : nil,
                submitAction: state.isEditingSource ? { state.retry() } : nil
            )
            if state.isEditingSource {
                sourceEditorField
            } else if !state.sourceText.isEmpty {
                sourceTextView
            }
        }
    }

    @ViewBuilder
    private var sourceTextView: some View {
        let streamingPrimary = state.isStreaming && !state.streamingFollowUp
        if !streamingPrimary,
           state.enableDictionaryHighlight,
           !state.vocabItems.isEmpty,
           state.mode == .translate || state.mode == .ocrTranslate
        {
            HighlightedTextView(
                text: state.sourceText,
                role: .source,
                font: LiuliTheme.nsBodyFont(scale: state.panelFontScale),
                textColor: NSColor.labelColor.withAlphaComponent(0.84),
                vocab: state.vocabItems,
                activeVocabID: $activeVocabID,
                state: state,
                onSingleClick: { state.beginEditingSource() }
            )
        } else {
            Text(state.sourceText)
                .font(LiuliTheme.bodyFont(scale: state.panelFontScale))
                .foregroundStyle(Color.primary.opacity(0.82))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture {
                    if !state.isStreaming {
                        state.beginEditingSource()
                    }
                }
                .contextMenu {
                    Button("拷贝原文") { state.copySource() }
                }
        }
    }

    @ViewBuilder
    private var resultBlock: some View {
        let primaryCaptureKey = "primary:\(state.resultText.hashValue)"
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(
                state.mode == .ocr ? "识别" : (state.mode == .latex ? "LaTeX" : "译文"),
                copy: state.copyResult,
                enabled: !displayResult.isEmpty,
                speakText: state.mode == .latex ? nil : displayResult,
                speakTag: state.mode == .latex ? nil : "result",
                retry: state.retry,
                wikiCapture: !displayResult.isEmpty && !state.isStreaming ? {
                    let body = state.sourceText.isEmpty
                        ? displayResult
                        : "原文：\(state.sourceText)\n\n译文：\(displayResult)"
                    state.captureToWiki(term: state.sourceText.count <= 40 ? state.sourceText : nil, content: body, feedbackKey: primaryCaptureKey)
                } : nil,
                wikiCaptured: state.capturedWikiKeys.contains(primaryCaptureKey)
            )
            ScrollViewReader { proxy in
                GlassScrollView(maxHeight: resultMaxHeight) {
                    resultTextView
                        .id("result-tail")
                }
                .onChange(of: state.resultText) { _, _ in
                    guard state.isStreaming, !state.streamingFollowUp else { return }
                    proxy.scrollTo("result-tail", anchor: .bottom)
                }
            }
            if state.mode == .latex, !state.resultText.isEmpty, !state.isStreaming {
                GlassScrollView(maxHeight: 160) {
                    LatexPreview(latex: state.resultText)
                        .frame(maxWidth: .infinity, minHeight: 72)
                }
            }
            if !state.followUpOpen, !state.wikiRefs.isEmpty {
                WikiRefsBar(refs: state.wikiRefs, onOpen: state.openWikiRef)
            }
        }
    }

    @ViewBuilder
    private var resultBlockWithoutInnerScroll: some View {
        let primaryCaptureKey = "primary:\(state.resultText.hashValue)"
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(
                state.mode == .ocr ? "识别" : (state.mode == .latex ? "LaTeX" : "译文"),
                copy: state.copyResult,
                enabled: !displayResult.isEmpty,
                speakText: state.mode == .latex ? nil : displayResult,
                speakTag: state.mode == .latex ? nil : "result",
                retry: state.retry,
                wikiCapture: !displayResult.isEmpty && !state.isStreaming ? {
                    let body = state.sourceText.isEmpty
                        ? displayResult
                        : "原文：\(state.sourceText)\n\n译文：\(displayResult)"
                    state.captureToWiki(term: state.sourceText.count <= 40 ? state.sourceText : nil, content: body, feedbackKey: primaryCaptureKey)
                } : nil,
                wikiCaptured: state.capturedWikiKeys.contains(primaryCaptureKey)
            )
            resultTextView
            if state.mode == .latex, !state.resultText.isEmpty, !state.isStreaming {
                LatexPreview(latex: state.resultText)
                    .frame(maxWidth: .infinity, minHeight: 72)
            }
            if !state.wikiRefs.isEmpty {
                WikiRefsBar(refs: state.wikiRefs, onOpen: state.openWikiRef)
            }
        }
    }

    @ViewBuilder
    private var resultTextView: some View {
        let streamingPrimary = state.isStreaming && !state.streamingFollowUp
        if displayResult.isEmpty && (streamingPrimary || state.isRecognizingLocalOCR) {
            SkeletonPlaceholderView(lines: 2)
        } else if !streamingPrimary,
                  state.enableDictionaryHighlight,
                  !state.vocabItems.isEmpty,
                  !displayResult.isEmpty,
                  state.mode == .translate || state.mode == .ocrTranslate
        {
            HighlightedTextView(
                text: displayResult,
                role: .target,
                font: LiuliTheme.nsResultFont(scale: state.panelFontScale),
                textColor: NSColor.labelColor,
                vocab: state.vocabItems,
                activeVocabID: $activeVocabID,
                state: state
            )
        } else {
            Text(streamingResult)
                .font(
                    state.mode == .ocr
                        ? LiuliTheme.bodyFont(scale: state.panelFontScale)
                        : (state.resultText.isEmpty
                            ? LiuliTheme.bodyFont(scale: state.panelFontScale)
                            : LiuliTheme.resultFont(scale: state.panelFontScale))
                )
                .foregroundStyle(displayResult.isEmpty && !state.isStreaming ? Color.secondary : Color.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu {
                    Button("拷贝") { state.copyResult() }
                        .disabled(displayResult.isEmpty)
                }
        }
    }

    private var showsSource: Bool {
        state.mode != .ocr && (state.isEditingSource || !state.sourceText.isEmpty || state.isRecognizingLocalOCR)
    }

    private var showsTargetLang: Bool {
        state.mode == .translate || state.mode == .ocrTranslate
    }

    private var showsResultLabel: Bool {
        state.mode != .ocr
    }

    private var displayResult: String {
        if state.mode == .ocr {
            return state.resultText.isEmpty ? state.sourceText : state.resultText
        }
        return state.resultText
    }

    private var streamingResult: String {
        let body = displayResult
        let streamingPrimary = state.isStreaming && !state.streamingFollowUp
        if body.isEmpty {
            return streamingPrimary ? "▍" : "…"
        }
        return streamingPrimary ? body + "▍" : body
    }

    private var showsInlineFollowUpComposer: Bool {
        !state.followUpOpen
            && !state.isStreaming
            && !state.isEditingSource
            && !displayResult.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var followUpMessages: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().opacity(0.12)
            ForEach(Array(state.followUpMessages.enumerated()), id: \.element.id) { index, message in
                let isLast = index == state.followUpMessages.count - 1
                let streaming = state.streamingFollowUp && isLast && message.role == .assistant
                if message.role == .user {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("你")
                            .font(LiuliTheme.captionFont(scale: state.panelFontScale).weight(.semibold))
                            .foregroundStyle(Color.secondary.opacity(0.8))
                        Text(message.text)
                            .font(LiuliTheme.bodyFont(scale: state.panelFontScale))
                            .foregroundStyle(Color.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(message.id)
                } else {
                    FollowUpAssistantRow(
                        message: message,
                        label: (index == 0 && message.role == .assistant) ? "解释" : "回答",
                        isLast: isLast,
                        streaming: streaming,
                        displayRaw: followUpDisplay(message, isLast: isLast),
                        state: state
                    )
                    .id(message.id)
                }
            }
        }
    }

    private var followUpComposer: some View {
        HStack(spacing: 8) {
            TextField("继续追问", text: Bindable(state).followUpDraft)
                .textFieldStyle(.plain)
                .font(LiuliTheme.bodyFont)
                .lineLimit(1)
                .focused($followUpFocused)
                .onSubmit { state.submitFollowUp() }
                .disabled(state.isStreaming)
            Button {
                state.submitFollowUp()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(canSubmitFollowUp ? Color.accentColor : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!canSubmitFollowUp)
            .help("发送")
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: LiuliTheme.chipRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .layoutPriority(2)
        .onAppear {
            if !state.isEditingSource {
                followUpFocused = true
            }
        }
        .onChange(of: state.followUpFocusNonce) { _, _ in
            if !state.isEditingSource {
                followUpFocused = true
            }
        }
        .onChange(of: state.followUpOpen) { _, open in
            if open { followUpFocused = true }
        }
        .onChange(of: state.isStreaming) { _, streaming in
            if !streaming, (state.followUpOpen || showsInlineFollowUpComposer) {
                followUpFocused = true
            }
        }
    }

    private var canSubmitFollowUp: Bool {
        !state.isStreaming
            && !state.followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func followUpDisplay(_ message: FollowUpMessage, isLast: Bool) -> String {
        let streaming = state.streamingFollowUp && isLast && message.role == .assistant
        if message.text.isEmpty {
            return streaming ? "▍" : "…"
        }
        return streaming ? message.text + "▍" : message.text
    }

    private var footer: some View {
        HStack(spacing: 8) {
            PanelDragHandle()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if state.isStreaming {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.85)
                Button {
                    state.stopStreaming()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("停止生成")
            }
            if state.updater.isInstallingUpdate || state.updater.availableRelease != nil {
                panelUpgradeButton
            }
            if showsTargetLang {
                languageMenu
            }
            modelMenu
        }
        .frame(height: 18)
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .controlSize(.small)
        .layoutPriority(2)
    }

    @ViewBuilder
    private var panelUpgradeButton: some View {
        switch state.updater.phase {
        case .downloading:
            UpgradeProgressRingBadge(progress: state.updater.downloadProgress)
                .help(state.updater.statusMessage)
        case .verifying, .installing:
            UpgradeInstallingBadge()
                .help(state.updater.statusMessage)
        default:
            if let release = state.updater.availableRelease {
                Button {
                    Task { await state.updater.installUpdate() }
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor)
                        Image(systemName: "arrow.up")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help("升级到 v\(release.version.description)")
            }
        }
    }

    private var screenVisibleHeight: CGFloat {
        (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.visibleFrame, false) }
            ?? NSScreen.main)?.visibleFrame.height ?? 900
    }

    private var sourceMaxHeight: CGFloat {
        if let manual = state.panelManualSize {
            return min(180, max(96, floor(manual.height * 0.28)))
        }
        return state.followUpOpen ? 120 : min(144, max(96, floor(screenVisibleHeight * 0.15)))
    }

    private var resultMaxHeight: CGFloat {
        if let manual = state.panelManualSize {
            return max(160, manual.height - (showsSource ? 190 : 110))
        }
        if state.followUpOpen { return 160 }
        return min(420, max(260, floor(screenVisibleHeight * 0.42)))
    }

    private var languageMenu: some View {
        Menu {
            ForEach(TargetLang.allCases) { lang in
                Button {
                    let changed = state.targetLang != lang
                    state.targetLang = lang
                    state.persist()
                    if changed,
                       !state.isStreaming,
                       !state.isEditingSource,
                       (!state.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.screenshot != nil)
                    {
                        state.retry()
                    }
                } label: {
                    if lang == state.targetLang {
                        Label(lang.title, systemImage: "checkmark")
                    } else {
                        Text(lang.title)
                    }
                }
            }
        } label: {
            Text(state.targetLang.title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("目标语言")
    }

    @ViewBuilder
    private var modelMenu: some View {
        if state.models.isEmpty {
            Button(state.status) {
                state.openSettingsTab(.accounts)
            }
            .buttonStyle(.plain)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else {
            Menu {
                ForEach(modelGroups, id: \.provider) { group in
                    Section(group.provider) {
                        ForEach(group.models, id: \.qualifiedID) { model in
                            Button {
                                Task { await state.applyModel(model.qualifiedID) }
                            } label: {
                                if isSelected(model) {
                                    Label(model.name + (model.vision ? " · 视觉" : ""), systemImage: "checkmark")
                                } else {
                                    Text(model.name + (model.vision ? " · 视觉" : ""))
                                }
                            }
                        }
                    }
                }
                Divider()
                Button("设置…") {
                    state.openSettings?()
                }
            } label: {
                Text(footerModelLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 180, alignment: .trailing)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(state.isStreaming)
            .help("切换模型")
        }
    }

    private var footerModelLabel: String {
        if !state.modelName.isEmpty { return state.modelName }
        return state.status
    }

    private var modelGroups: [(provider: String, models: [ModelInfo])] {
        let order = Dictionary(uniqueKeysWithValues: state.models.enumerated().map { ($0.element.qualifiedID, $0.offset) })
        let grouped = Dictionary(grouping: state.models, by: \.provider)
        return grouped.keys.sorted().map { provider in
            let models = (grouped[provider] ?? []).sorted {
                (order[$0.qualifiedID] ?? 0) < (order[$1.qualifiedID] ?? 0)
            }
            return (provider, models)
        }
    }

    private func isSelected(_ model: ModelInfo) -> Bool {
        model.qualifiedID == state.selectedModelID || model.qualifiedID == state.modelName
    }
}

private struct ContentHeightKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct GlassScrollView<Content: View>: View {
    var maxHeight: CGFloat
    @ViewBuilder var content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let fitted = contentHeight > 0 ? min(contentHeight, maxHeight) : min(36, maxHeight)
        let overflows = contentHeight > fitted + 1

        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                    }
                )
        }
        .scrollDisabled(!overflows)
        .scrollIndicators(.never)
        .frame(height: fitted, alignment: .topLeading)
        .clipped()
        .onPreferenceChange(ContentHeightKey.self) { height in
            guard abs(height - contentHeight) > 1 else { return }
            contentHeight = height
        }
    }
}

private struct UpgradeProgressRingBadge: View {
    var progress: Double

    var body: some View {
        let clamped = min(1.0, max(0.05, progress))
        ZStack {
            Circle()
                .inset(by: 1)
                .stroke(Color.accentColor.opacity(0.22), lineWidth: 2.0)
            Circle()
                .inset(by: 1)
                .trim(from: 0, to: clamped)
                .stroke(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.08), value: clamped)
            Image(systemName: "arrow.down")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(Color.accentColor)
        }
        .frame(width: 16, height: 16)
    }
}

private struct UpgradeInstallingBadge: View {
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle()
                .inset(by: 1)
                .stroke(Color.accentColor.opacity(0.24), lineWidth: 2.0)
            Circle()
                .inset(by: 1)
                .trim(from: 0, to: 0.72)
                .stroke(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )
                .rotationEffect(.degrees(spinning ? 270 : -90))
                .animation(.linear(duration: 0.75).repeatForever(autoreverses: false), value: spinning)
            Image(systemName: "checkmark")
                .font(.system(size: 7.0, weight: .bold))
                .foregroundStyle(Color.accentColor)
        }
        .frame(width: 16, height: 16)
        .onAppear { spinning = true }
    }
}

private struct IconButton: View {
    var systemName: String
    var help: String
    var emphasized: Bool = false
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(emphasized ? Color.accentColor : Color.primary.opacity(0.7))
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(hovered ? Color.primary.opacity(0.08) : .clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: LiuliTheme.hoverDuration)) {
                hovered = hovering
            }
        }
        .help(help)
    }
}

private struct AssistantRowHeightKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FollowUpAssistantRow: View {
    var message: FollowUpMessage
    var label: String
    var isLast: Bool
    var streaming: Bool
    var displayRaw: String
    var state: AppState

    @State private var streamPeakHeight: CGFloat = 0

    var body: some View {
        let ready = !streaming && !message.text.isEmpty
        let speakTag = "followup:\(message.id)"
        let speaking = state.speech.speakingTag == speakTag
        let wikiKey = "followup:\(message.id)"

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(label)
                    .font(LiuliTheme.captionFont(scale: state.panelFontScale).weight(.semibold))
                    .foregroundStyle(Color.secondary)
                Spacer(minLength: 4)
                CheckmarkIconButton(
                    systemName: speaking ? "stop.fill" : "speaker.wave.2",
                    help: speaking ? "停止朗读" : "朗读\(label)",
                    enabled: ready,
                    active: speaking,
                    showCheckOnTap: false
                ) {
                    state.speech.toggleSpeak(message.text, tag: speakTag)
                }
                CheckmarkIconButton(
                    systemName: "doc.on.doc",
                    help: "拷贝\(label)",
                    enabled: ready
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                }
                if !state.effectiveDefaultWikiRoot.isEmpty {
                    CheckmarkIconButton(
                        systemName: state.capturedWikiKeys.contains(wikiKey) ? "checkmark" : "bookmark",
                        help: "记入默认 llm-wiki",
                        enabled: ready && !state.isCapturingWiki,
                        active: state.capturedWikiKeys.contains(wikiKey)
                    ) {
                        state.captureToWiki(content: message.text, feedbackKey: wikiKey)
                    }
                }
            }
            .frame(height: 18)

            Group {
                if message.text.isEmpty && streaming {
                    SkeletonPlaceholderView(lines: 1)
                } else {
                    RichMarkdownView(
                        raw: displayRaw,
                        scale: state.panelFontScale
                    )
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: AssistantRowHeightKey.self, value: geo.size.height)
                }
            )
            .onPreferenceChange(AssistantRowHeightKey.self) { h in
                if streaming, h > streamPeakHeight {
                    streamPeakHeight = h
                }
            }
            .onChange(of: streaming) { _, nowStreaming in
                if !nowStreaming {
                    streamPeakHeight = 0
                }
            }
            .frame(minHeight: streaming ? streamPeakHeight : 0, alignment: .topLeading)

            if !message.wikiRefs.isEmpty {
                WikiRefsBar(refs: message.wikiRefs, onOpen: state.openWikiRef)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
