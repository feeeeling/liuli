import AppKit
import SwiftUI
import SwiftMath

@main
enum EntryPoint {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--verify-formula" {
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = HistoryStore(directory: directory)
            let formula = HistoryEntry(id: "preview", timestamp: Date(), mode: .latex, source: "",
                                       result: #"$$\frac{1}{2} + x^2$$"#, targetLang: "zh")
            do { try store.save([formula]) } catch { exit(1) }
            guard let restored = store.load().first, restored.mode == .latex,
                  restored.result == formula.result else { exit(1) }
            let label = MTMathUILabel()
            label.latex = LatexSanitize.forPreview(restored.result)
            guard label.error == nil, label.fittingSize.width > 0, label.fittingSize.height > 0 else {
                exit(1)
            }
            let segments = RichMarkdownView.tokenizeInline("复杂度 $O(n^2)$ 与 `echo $PATH` 及 \\(x+1\\) 范围 $5-$10")
            let expectedSegments: [RichMarkdownView.InlineSegment] = [
                .markdown("复杂度 "),
                .math("O(n^2)", display: false),
                .markdown(" 与 `echo $PATH` 及 "),
                .math("x+1", display: false),
                .markdown(" 范围 $5-$10"),
            ]
            guard segments == expectedSegments,
                  let inlineRendered = InlineMathRenderer.render(latex: #"O(n^2)"#, fontSize: 13),
                  inlineRendered.image.size.width > 4,
                  inlineRendered.image.size.height > 4
            else {
                exit(1)
            }
            print("SwiftMath formula layout OK")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--verify-ui" {
            let outPath = CommandLine.arguments.dropFirst(2).first
            UISmokeVerifier.run(outputDirectoryPath: outPath)
            return
        }
        if CommandLine.arguments.dropFirst().first == "--verify-corners" {
            let outPath = CommandLine.arguments.dropFirst(2).first
            UISmokeVerifier.runHeadlessCornerVerification(outputDirectoryPath: outPath)
            return
        }
        LiuliApp.main()
    }
}

struct LiuliApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent()
                .environment(delegate.appState)
        } label: {
            MenuBarLeafIcon().environment(delegate.appState)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environment(delegate.appState)
                .frame(minWidth: 520, idealWidth: 580, minHeight: 400)
        }
        .commands {
            CommandMenu("翻译") {
                Button("选中翻译") { delegate.appState.translateSelection(fromMenu: true) }
                Button("截图翻译") { delegate.appState.screenshotTranslate() }
                Button("截图 OCR") { delegate.appState.screenshotOCR() }
                Button("公式转 LaTeX") { delegate.appState.formulaToLatex() }
                Button("输入翻译") { delegate.appState.inputTranslate() }
                Button("静默 OCR") { delegate.appState.silentOCR() }
                Button("剪贴板历史") { delegate.appState.showClipboardHistory() }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    private var overlay: OverlayPanelController?
    private var clipboardPanel: ClipboardPanelController?
    private var hotKeys: HotKeyManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        overlay = OverlayPanelController(state: appState)
        clipboardPanel = ClipboardPanelController(state: appState, history: appState.clipboardHistory) { [weak self] in self?.appState.openSettings?() }
        hotKeys = HotKeyManager(state: appState)
        appState.updater.onError = { [weak appState] msg in
            appState?.lastError = msg
        }
        appState.updater.startAutomaticChecks()
        Task { await appState.clipboardHistory.start() }
        Permissions.requestNotifications()
        appState.refreshPermissions()
        Task {
            await DaemonProcess.ensureStarted()
            await appState.refreshHealth()
            if !appState.selectedModelID.isEmpty {
                await appState.applyModel(appState.selectedModelID)
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        appState.refreshPermissions()
        Task { await appState.refreshHealth() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        appState.clipboardHistory.stop()
        Task { await appState.clipboardHistory.flush(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        Task { await DaemonClient.shared.abort() }
        DaemonProcess.stop()
    }
}

private struct MenuBarLeafIcon: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Image(nsImage: Self.image).onAppear {
            state.openSettings = { NSApp.activate(ignoringOtherApps: true); openSettings() }
        }
    }

    private static var image: NSImage {
        let loaded = NSImage(named: "MenuBarLeaf")
            ?? Bundle.main.url(forResource: "MenuBarLeaf", withExtension: "png").flatMap(NSImage.init(contentsOf:))
        guard let image = loaded else {
            return NSImage(systemSymbolName: "leaf", accessibilityDescription: "琉璃")
                ?? NSImage(size: NSSize(width: 18, height: 18))
        }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }
}

struct MenuBarContent: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.status)
                .foregroundStyle(.secondary)
            if state.daemonConnected, state.models.isEmpty, state.modelName.isEmpty {
                Button("前往「设置 → 账号」登录供应商…") {
                    state.openSettingsTab(.accounts)
                }
            }
            Divider()
            Button("选中翻译") { state.translateSelection(fromMenu: true) }
            Button("截图翻译") { state.screenshotTranslate() }
            Button("截图 OCR") { state.screenshotOCR() }
            Button("公式转 LaTeX") { state.formulaToLatex() }
            Button("输入翻译") { state.inputTranslate() }
            Button("静默 OCR") { state.silentOCR() }
            Button("剪贴板历史") { state.showClipboardHistory() }
            Divider()
            Button("打开辅助功能设置…") { Permissions.openAccessibilitySettings() }
            if !state.accessibilityTrusted {
                Button("重置并重新申请辅助功能") { state.resetAndPromptAccessibility() }
            }
            Button("打开屏幕录制设置…") { Permissions.openScreenRecordingSettings() }
            Button("重启守护进程") {
                Task {
                    await DaemonProcess.restart()
                    await state.refreshHealth()
                }
            }
            Divider()
            Button(state.updater.availableRelease.map { "发现新版本 v\($0.version.description)…" } ?? "检查更新…") {
                state.openSettings?()
                Task { await state.updater.checkForUpdates() }
            }
            SettingsLink {
                Text("设置…")
            }
            Button("退出琉璃") {
                NSApp.terminate(nil)
            }
        }
        .onAppear {
            state.openSettings = {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
        }
    }
}
