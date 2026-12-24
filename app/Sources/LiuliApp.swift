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
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = min(rect.width, rect.height) / 18.0
            ctx.saveGState()
            ctx.scaleBy(x: s, y: s)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            let ink = NSColor.black.cgColor

            // 1. Plump 45° diagonal Liquid Glass leaf silhouette
            let blade = CGMutablePath()
            blade.move(to: CGPoint(x: 4.85, y: 5.05))
            blade.addCurve(
                to: CGPoint(x: 15.45, y: 15.15),
                control1: CGPoint(x: 2.05, y: 11.45),
                control2: CGPoint(x: 11.35, y: 13.05)
            )
            blade.addCurve(
                to: CGPoint(x: 4.85, y: 5.05),
                control1: CGPoint(x: 15.85, y: 7.15),
                control2: CGPoint(x: 9.55, y: 2.30)
            )
            blade.closeSubpath()
            ctx.addPath(blade)
            ctx.setFillColor(ink)
            ctx.fillPath()

            // 2. Curved petiole stem seamlessly joined to blade base
            let stem = CGMutablePath()
            stem.move(to: CGPoint(x: 5.35, y: 5.50))
            stem.addQuadCurve(to: CGPoint(x: 2.45, y: 2.35), control: CGPoint(x: 3.45, y: 4.15))
            ctx.addPath(stem)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.55)
            ctx.setLineCap(.round)
            ctx.strokePath()

            // 3. 4-point prismatic optical sparkle
            let cx: CGFloat = 3.95
            let cy: CGFloat = 13.85
            let rOuter: CGFloat = 1.52
            let rInner: CGFloat = 0.34
            let star = CGMutablePath()
            star.move(to: CGPoint(x: cx, y: cy + rOuter))
            star.addQuadCurve(to: CGPoint(x: cx + rOuter, y: cy), control: CGPoint(x: cx + rInner, y: cy + rInner))
            star.addQuadCurve(to: CGPoint(x: cx, y: cy - rOuter), control: CGPoint(x: cx + rInner, y: cy - rInner))
            star.addQuadCurve(to: CGPoint(x: cx - rOuter, y: cy), control: CGPoint(x: cx - rInner, y: cy - rInner))
            star.addQuadCurve(to: CGPoint(x: cx, y: cy + rOuter), control: CGPoint(x: cx - rInner, y: cy + rInner))
            star.closeSubpath()
            ctx.addPath(star)
            ctx.setFillColor(ink)
            ctx.fillPath()

            // 4. Tapered negative-space S-curve midrib vein inside blade
            let vein = CGMutablePath()
            vein.move(to: CGPoint(x: 5.55, y: 6.35))
            vein.addQuadCurve(to: CGPoint(x: 6.25, y: 5.65), control: CGPoint(x: 5.55, y: 5.65))
            vein.addCurve(
                to: CGPoint(x: 13.45, y: 13.20),
                control1: CGPoint(x: 8.65, y: 7.45),
                control2: CGPoint(x: 11.10, y: 9.75)
            )
            vein.addCurve(
                to: CGPoint(x: 5.55, y: 6.35),
                control1: CGPoint(x: 10.55, y: 10.35),
                control2: CGPoint(x: 7.90, y: 8.20)
            )
            vein.closeSubpath()
            ctx.setBlendMode(.clear)
            ctx.addPath(vein)
            ctx.fillPath()

            ctx.endTransparencyLayer()
            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        return img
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
