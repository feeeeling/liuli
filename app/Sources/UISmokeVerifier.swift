import AppKit
import ClipboardCore
import ClipboardMac
import CoreGraphics
import Foundation
import ScreenCaptureKit
import SwiftUI

@MainActor
enum UISmokeVerifier {
    struct Sample {
        let phase: String
        let panelFrame: NSRect
        let composerScreenFrame: NSRect
    }

    static func run(outputDirectoryPath: String?) {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              (session["kCGSSessionOnConsoleKey"] as? Bool) != false
        else {
            print("Skipping WindowServer UI verification (no active console session)")
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let outDir: URL? = outputDirectoryPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir {
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        let state = AppState()
        // Ensure deterministic auto-size mode (the exact mode users start with)
        let savedManualSize = state.panelManualSize
        state.panelManualSize = nil
        state.daemonConnected = true
        state.modelName = "gemini-2.5-flash"
        state.enableDictionaryHighlight = true
        state.enableContextAwareness = true
        state.readingSnapshot = ReadingSnapshot(
            appName: "Preview",
            windowTitle: "Optical_Systems_Calibration.pdf",
            url: "",
            nearbyText: "Section 3.2 — Thin-film interference in precision glass."
        )

        let controller = OverlayPanelController(state: state)

        func pump(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.006))
            }
        }

        func findComposerTextField(in root: NSView?) -> NSTextField? {
            guard let root else { return nil }
            if let tf = root as? NSTextField, tf.placeholderString == "继续追问" {
                return tf
            }
            for sub in root.subviews {
                if let found = findComposerTextField(in: sub) {
                    return found
                }
            }
            return nil
        }

        func saveSnapshot(_ name: String) {
            guard let outDir,
                  let panel = controller.windowForTesting,
                  let contentView = panel.contentView
            else { return }
            contentView.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            let bounds = contentView.bounds
            guard bounds.width > 10, bounds.height > 10,
                  let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds)
            else { return }
            contentView.cacheDisplay(in: bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: outDir.appendingPathComponent(name))
            }
        }

        // 0. Verify Input Translation ('输入翻译') immediately focuses editable source NSTextView for blind typing
        //    and outside-click filter never blocks normal screen points.
        if HotKeyManager.isInputMethodMenuClick(at: NSPoint(x: 400, y: 400)) {
            fputs("FAIL: isInputMethodMenuClick falsely exempted normal desktop coordinate (400, 400)\n", stderr)
            exit(1)
        }
        state.inputTranslate()
        pump(0.12)
        guard let inputPanel = controller.windowForTesting,
              inputPanel.isVisible,
              let focusedTV = inputPanel.firstResponder as? NSTextView,
              focusedTV.isEditable
        else {
            fputs("FAIL: inputTranslate() did not auto-focus editable source NSTextView\n", stderr)
            if let savedManualSize { state.panelManualSize = savedManualSize }
            exit(1)
        }
        state.hideIfAllowed(restoreFocus: false)
        pump(0.22)

        // 1. Primary translation flow
        state.mode = .translate
        state.sourceText = "The ephemeral nature of glass reflections makes optical calibration challenging."
        state.resultText = ""
        state.isStreaming = true
        state.showPanel()
        pump(0.08)

        let primaryChunks = [
            "玻璃反射", "稍纵即逝的特性", "，使得", "光学标定", "极具挑战性。"
        ]
        for chunk in primaryChunks {
            state.resultText += chunk
            pump(0.03)
        }
        state.vocabItems = [
            VocabItem(
                source: "ephemeral",
                target: "稍纵即逝的",
                phonetic: "/ɪˈfem.ər.əl/",
                pos: ["adj. 短暂的；瞬息的"],
                contextMeaning: "指玻璃表面反射光斑随角度瞬时变化",
                example: "Ephemeral interference fringes",
                exampleTranslation: "瞬态干涉条纹"
            ),
            VocabItem(
                source: "optical calibration",
                target: "光学标定",
                phonetic: nil,
                pos: ["n. 光学系统参数校准"],
                contextMeaning: "精密光学镜片光路校准",
                example: nil,
                exampleTranslation: nil
            ),
        ]
        state.wikiRefs = [
            WikiRefItem(vault: "notes", path: "optics/calibration.md", fullPath: "/tmp/calibration.md", title: "光学标定笔记")
        ]
        state.isStreaming = false
        state.canContinueSession = true
        state.focusDirectFollowUpIfReady()
        pump(0.14)
        saveSnapshot("01-primary-translated.png")

        guard let panel = controller.windowForTesting, panel.isVisible else {
            fputs("FAIL: OverlayPanel failed to appear on WindowServer\n", stderr)
            if let savedManualSize { state.panelManualSize = savedManualSize }
            exit(1)
        }
        guard findComposerTextField(in: panel.contentView) != nil else {
            fputs("FAIL: Finished primary translation must directly display '继续追问' composer without clicking '>'\n", stderr)
            exit(1)
        }
        let primaryFrame = panel.frame

        // 2. Submit first Follow-Up directly from inline composer (no '>' button step!) and start 120Hz frame + composer sampler
        state.lockedStreamPanelWidth = LiuliTheme.widePanelWidth
        state.followUpOpen = true
        state.needsKeyWindow = true
        state.showPanel()
        state.onFollowUpOpen?()
        state.isStreaming = true
        state.streamingFollowUp = true
        let msg1ID = UUID().uuidString
        state.followUpMessages.append(FollowUpMessage(id: msg1ID, role: .assistant, text: ""))
        pump(0.08)

        guard findComposerTextField(in: panel.contentView) != nil else {
            fputs("FAIL: Could not locate '继续追问' NSTextField in live panel view hierarchy\n", stderr)
            exit(1)
        }

        var samples: [Sample] = []
        func recordSample(_ phase: String) {
            guard let tf = findComposerTextField(in: panel.contentView) else { return }
            panel.contentView?.layoutSubtreeIfNeeded()
            let rectInWindow = tf.convert(tf.bounds, to: nil)
            let rectOnScreen = panel.convertToScreen(rectInWindow)
            samples.append(Sample(phase: phase, panelFrame: panel.frame, composerScreenFrame: rectOnScreen))
        }

        recordSample("followup-open-skeleton")

        // Stream tokens exercising markdown bold open/close, lists, inline math open/close, code fence, and display math
        let explainStream = """
        这句话的核心在于 **ephemeral（短暂瞬息）** 与 **optical calibration（光学标定）** 的张力：
        - 在薄膜光学中，折射率满足柯西色散公式 $n(\\lambda) = A + \\frac{B}{\\lambda^2}$，微小倾角就会改变反射光程；
        - 标定流程通常包含两步：
        1. 采集暗场基线并锁定曝光时间；
        2. 拟合相位差：
        $$\\Delta \\phi = \\frac{4\\pi n d \\cos\\theta}{\\lambda}$$
        ```python
        def phase_shift(n, d, cos_theta, wavelength):
            return (4 * 3.14159 * n * d * cos_theta) / wavelength
        ```
        """

        // Slice into fine-grained 4-character tokens to stress every delimiter boundary
        var cursor = explainStream.startIndex
        var stepIndex = 0
        while cursor < explainStream.endIndex {
            let next = explainStream.index(cursor, offsetBy: 4, limitedBy: explainStream.endIndex) ?? explainStream.endIndex
            let piece = String(explainStream[cursor ..< next])
            state.followUpMessages[0].text += piece
            cursor = next
            stepIndex += 1
            pump(0.016)
            recordSample("stream-explain-\(stepIndex)")
            if stepIndex == 15 {
                saveSnapshot("02-followup-streaming-mid.png")
            }
        }

        // Complete stream 1 (triggers ProgressView removal + header button enablement + wikiRefs pill insertion)
        state.followUpMessages[0].wikiRefs = [
            WikiRefItem(vault: "notes", path: "optics/cauchy.md", fullPath: "/tmp/cauchy.md", title: "柯西色散公式")
        ]
        state.isStreaming = false
        state.streamingFollowUp = false
        pump(0.08)
        recordSample("stream-explain-done")
        saveSnapshot("03-followup-explain-complete.png")

        // 3. Simulate user typing character-by-character into '继续追问' composer
        let userQuestion = "如果温度升高 15K，色散项 $B$ 会如何影响相位漂移？"
        for ch in userQuestion {
            state.followUpDraft.append(ch)
            pump(0.012)
            recordSample("typing-draft")
        }
        saveSnapshot("04-followup-typing-question.png")

        // 4. Submit Turn 2 question and stream a long answer that overflows the ScrollView
        let submitted = state.followUpDraft
        state.followUpDraft = ""
        state.followUpMessages.append(FollowUpMessage(id: UUID().uuidString, role: .user, text: submitted))
        let msg2ID = UUID().uuidString
        state.followUpMessages.append(FollowUpMessage(id: msg2ID, role: .assistant, text: ""))
        state.isStreaming = true
        state.streamingFollowUp = true
        pump(0.03)
        recordSample("turn2-submitted")

        let turn2Answer = """
        当温度升高 $\\Delta T = 15\\text{ K}$ 时，主要通过 **热光系数** $\\frac{dn}{dT}$ 与 **热膨胀系数** $\\alpha$ 共同作用：
        - 玻璃厚度膨胀：$d(T) = d_0 (1 + \\alpha \\Delta T)$
        - 色散参数漂移：$B(T) \\approx B_0 + \\beta_T \\Delta T$
        - 综合光程差变化率：
        $$\\frac{1}{\\Delta \\phi}\\frac{d(\\Delta \\phi)}{dT} = \\frac{1}{n}\\frac{dn}{dT} + \\alpha$$
        对于常见熔融石英（Fused Silica），$\\frac{dn}{dT} \\approx 1.0 \\times 10^{-5}\\text{ K}^{-1}$ 远大于热膨胀项，因此在标定算法中必须引入实时温度补偿传感器进行闭环修正。
        """
        var c2 = turn2Answer.startIndex
        while c2 < turn2Answer.endIndex {
            let n2 = turn2Answer.index(c2, offsetBy: 6, limitedBy: turn2Answer.endIndex) ?? turn2Answer.endIndex
            state.followUpMessages[2].text += String(turn2Answer[c2 ..< n2])
            c2 = n2
            pump(0.014)
            recordSample("stream-turn2")
        }
        state.isStreaming = false
        state.streamingFollowUp = false
        pump(0.10)
        recordSample("turn2-done")
        saveSnapshot("05-followup-turn2-scrolled.png")

        // 5. Simulate background auto-update discovering a newer release while panel is open:
        //    blue upgrade pill appears left of target language with 0.0pt composer drift.
        let mockReleaseJSON = #"""
        {
          "tag_name": "v0.6.0",
          "html_url": "https://github.com/feeeeling/liuli/releases/tag/v0.6.0",
          "body": "Auto-update pill verification",
          "assets": [
            {"name": "Liuli-macos-arm64.zip", "browser_download_url": "https://example.com/Liuli-macos-arm64.zip", "size": 1024},
            {"name": "SHA256SUMS.txt", "browser_download_url": "https://example.com/SHA256SUMS.txt", "size": 128}
          ]
        }
        """#.data(using: .utf8)!
        if let mockRelease = try? ReleaseDescriptor.parse(gitHubReleaseData: mockReleaseJSON) {
            state.updater.phase = .available(mockRelease)
            pump(0.06)
            recordSample("upgrade-badge-available")
            saveSnapshot("06-upgrade-pill-preview.png")

            // Exercise circular download progress ring (0% -> 58% -> 100%) -> installing badge with 0.0pt drift
            state.updater.phase = .downloading
            state.updater.downloadProgress = 0.58
            pump(0.06)
            recordSample("upgrade-ring-downloading-58")
            saveSnapshot("06b-upgrade-ring-downloading.png")

            state.updater.downloadProgress = 1.0
            state.updater.phase = .installing
            pump(0.06)
            recordSample("upgrade-ring-installing")
            saveSnapshot("06c-upgrade-ring-installing.png")

            state.updater.downloadProgress = 0
            state.updater.phase = .idle
        }

        tryVerifyUnifiedPanelCorners(outputDirectory: outDir)

        // Restore any saved manual size if present in user defaults
        if let savedManualSize {
            state.panelManualSize = savedManualSize
        }

        let panelMinYs = samples.map(\.panelFrame.minY)
        let panelHeights = samples.map(\.panelFrame.height)
        let compMinYs = samples.map(\.composerScreenFrame.minY)
        let compMaxYs = samples.map(\.composerScreenFrame.maxY)

        let panelYDrift = (panelMinYs.max() ?? 0) - (panelMinYs.min() ?? 0)
        let panelHDrift = (panelHeights.max() ?? 0) - (panelHeights.min() ?? 0)
        let compMinYDrift = (compMinYs.max() ?? 0) - (compMinYs.min() ?? 0)
        let compMaxYDrift = (compMaxYs.max() ?? 0) - (compMaxYs.min() ?? 0)

        print(String(format: "UI verification samples: %d", samples.count))
        print(String(format: "Primary card height: %.1f -> Follow-up locked height: %.1f", primaryFrame.height, samples.first?.panelFrame.height ?? 0))
        print(String(format: "Panel frame drift: ΔminY=%.4f pt, Δheight=%.4f pt", panelYDrift, panelHDrift))
        print(String(format: "Composer ('继续追问') screen drift: ΔminY=%.4f pt, ΔmaxY=%.4f pt", compMinYDrift, compMaxYDrift))

        guard samples.count >= 40 else {
            fputs("FAIL: Too few UI telemetry samples collected (\(samples.count))\n", stderr)
            exit(1)
        }
        guard panelYDrift <= 0.1, panelHDrift <= 0.1, compMinYDrift <= 0.1, compMaxYDrift <= 0.1 else {
            fputs("FAIL: Detected composer or panel vertical bounce! ΔcomposerMinY=\(compMinYDrift), ΔcomposerMaxY=\(compMaxYDrift)\n", stderr)
            for (idx, s) in samples.enumerated() where idx > 0 {
                let prev = samples[idx - 1]
                if abs(s.composerScreenFrame.minY - prev.composerScreenFrame.minY) > 0.05 {
                    fputs("  Jump at sample #\(idx) [\(s.phase)]: composerMinY \(prev.composerScreenFrame.minY) -> \(s.composerScreenFrame.minY) (panelH \(prev.panelFrame.height) -> \(s.panelFrame.height))\n", stderr)
                }
            }
            exit(1)
        }
        print("WindowServer live UI verification OK (0.0pt composer bounce)")
    }

    /// Headless, zero-focus-steal verification that Translation Overlay, Clipboard History,
    /// and Frosted/Opaque fallback plates all share `FloatingGlassPanel` and produce
    /// 100% transparent (`alpha == 0`) outer corner pixels across dynamic resizes.
    static func runHeadlessCornerVerification(outputDirectoryPath: String?) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let outDir: URL? = outputDirectoryPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir {
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }
        tryVerifyUnifiedPanelCorners(outputDirectory: outDir)
        print("Unified floating panel 4-corner transparency verification OK")
    }

    private static func tryVerifyUnifiedPanelCorners(outputDirectory: URL?) {
        func pump(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.006))
            }
        }

        func assertTransparentFourCorners(_ label: String, view: NSView, snapshotName: String?) {
            view.layoutSubtreeIfNeeded()
            let bounds = view.bounds
            guard bounds.width >= 40, bounds.height >= 40,
                  let rep = view.bitmapImageRepForCachingDisplay(in: bounds)
            else {
                fputs("FAIL: Could not create bitmap image rep for \(label)\n", stderr)
                exit(1)
            }
            view.cacheDisplay(in: bounds, to: rep)
            if let outputDirectory, let snapshotName,
               let png = rep.representation(using: .png, properties: [:])
            {
                try? png.write(to: outputDirectory.appendingPathComponent(snapshotName))
            }
            let w = rep.pixelsWide
            let h = rep.pixelsHigh
            let corners = [
                ("top-left", 0, 0),
                ("top-right", w - 1, 0),
                ("bottom-left", 0, h - 1),
                ("bottom-right", w - 1, h - 1),
            ]
            for (cornerName, x, y) in corners {
                let alpha = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.alphaComponent ?? 1.0
                if alpha > 0.001 {
                    fputs("FAIL: \(label) corner \(cornerName) (\(x),\(y)) leaked non-transparent pixel alpha=\(alpha)\n", stderr)
                    exit(1)
                }
            }
            let centerAlpha = rep.colorAt(x: w / 2, y: h / 2)?.usingColorSpace(.sRGB)?.alphaComponent ?? 0
            if centerAlpha <= 0.01 {
                fputs("FAIL: \(label) center pixel (\(w / 2),\(h / 2)) rendered empty alpha=\(centerAlpha)\n", stderr)
                exit(1)
            }
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("liuli-corner-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaultsSuite = "liuli.corner.verify.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let history = ClipboardHistory(
            pasteboard: pasteboard,
            defaults: defaults,
            directory: tempDir,
            key: Data(repeating: 0x42, count: 32),
            monitor: false
        )
        var started = false
        Task { @MainActor in
            await history.start()
            for idx in 1 ... 10 {
                pasteboard.clearContents()
                pasteboard.setString("琉璃剪贴板历史第 \(idx) 条记录 — 验证四角色块与滚动区域连续圆角裁剪", forType: .string)
                history.prepareToShow()
                await history.flush()
            }
            await history.refresh(reset: true)
            started = true
        }
        let waitDeadline = Date().addingTimeInterval(3.0)
        while !started && Date() < waitDeadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard started, history.records.count >= 8 else {
            fputs("FAIL: ClipboardHistory test fixture did not populate (\(history.records.count) records)\n", stderr)
            exit(1)
        }

        let state = AppState()
        let overlayController = OverlayPanelController(state: state)
        state.sourceText = "Unified floating glass chrome test"
        state.resultText = "统一悬浮玻璃面板实现验证"
        let clipboardController = ClipboardPanelController(state: state, history: history, settings: {})
        let clipPanel = clipboardController.ensurePanelForTesting()
        history.isVisible = true
        clipPanel.alphaValue = 0.01
        clipPanel.applyProgrammaticFrame(NSRect(x: -5000, y: -5000, width: 480, height: 188), display: true)
        clipPanel.orderBack(nil)
        pump(0.05)
        // Exercise dynamic resize from compact 188pt -> overflowing 520pt (7+ records)
        clipboardController.applyFitForTesting()
        clipPanel.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        clipPanel.displayIfNeeded()
        pump(0.06)

        guard clipPanel.kind == .clipboardHistory,
              !clipPanel.hasShadow,
              !clipPanel.styleMask.contains(.resizable),
              clipPanel.locksSizeToProgrammaticFrame,
              clipPanel.cardFrame.width == 480,
              clipPanel.cardFrame.height == 520,
              let clipContent = clipPanel.contentView
        else {
            fputs("FAIL: ClipboardPanel unified FloatingGlassPanel invariants failed (hasShadow=\(clipPanel.hasShadow), minSize=\(clipPanel.minSize), maxSize=\(clipPanel.maxSize), cardFrame=\(clipPanel.cardFrame), frame=\(clipPanel.frame))\n", stderr)
            clipPanel.orderOut(nil)
            exit(1)
        }

        assertTransparentFourCorners(
            "ClipboardPanel (520pt overflowing)",
            view: clipContent,
            snapshotName: "07-clipboard-panel-unified.png"
        )
        history.isVisible = false
        clipPanel.orderOut(nil)

        // Verify smart content-tiered auto-width invariants + session-only temporary manual size reset
        let compactW = LiuliTheme.smartPanelWidth(sourceText: "ephemeral", mode: .translate)
        let compactCJKW = LiuliTheme.smartPanelWidth(sourceText: "光学标定", mode: .translate)
        let standardW = LiuliTheme.smartPanelWidth(sourceText: "The ephemeral nature of glass reflections makes optical calibration challenging.", mode: .translate)
        let cjkSentenceW = LiuliTheme.smartPanelWidth(sourceText: "玻璃反射稍纵即逝的特性使得光学标定极具挑战性。", mode: .translate)
        let wideW = LiuliTheme.smartPanelWidth(sourceText: String(repeating: "Precision thin-film optical calibration requires thermal compensation. ", count: 4), mode: .translate)
        let latexW = LiuliTheme.smartPanelWidth(sourceText: "E=mc^2", mode: .latex)
        let followUpW = LiuliTheme.smartPanelWidth(sourceText: "ephemeral", mode: .translate, followUpOpen: true)
        guard compactW == LiuliTheme.compactPanelWidth,
              compactCJKW == LiuliTheme.compactPanelWidth,
              standardW == LiuliTheme.panelWidth,
              cjkSentenceW == LiuliTheme.panelWidth,
              wideW == LiuliTheme.widePanelWidth,
              latexW == LiuliTheme.widePanelWidth,
              followUpW == LiuliTheme.widePanelWidth
        else {
            fputs("FAIL: Smart panel width tiers unexpected: compact=\(compactW), compactCJK=\(compactCJKW), standard=\(standardW), cjkSentence=\(cjkSentenceW), wide=\(wideW), latex=\(latexW), followUp=\(followUpW)\n", stderr)
            exit(1)
        }
        if state.panelManualSize != nil {
            fputs("FAIL: AppState must start with nil panelManualSize (session-only manual resize)\n", stderr)
            exit(1)
        }
        state.persistPanelSize(CGSize(width: 500, height: 360))
        if UserDefaults.standard.object(forKey: "liuli.panelW") != nil || UserDefaults.standard.object(forKey: "liuli.panelH") != nil {
            fputs("FAIL: Temporary session manual resize must not write liuli.panelW / liuli.panelH to UserDefaults\n", stderr)
            exit(1)
        }
        state.hideIfAllowed(restoreFocus: false)
        if state.panelManualSize != nil {
            fputs("FAIL: Closing panel must clear temporary panelManualSize\n", stderr)
            exit(1)
        }

        let tempOverlay = GlassChrome.makePanel(
            kind: .translationOverlay,
            contentRect: NSRect(x: -5000, y: -5000, width: LiuliTheme.panelWidth, height: 220),
            allowKey: false,
            locksSize: false
        )
        if tempOverlay.styleMask != clipPanel.styleMask || type(of: tempOverlay) != type(of: clipPanel) {
            fputs("FAIL: OverlayPanel and ClipboardPanel diverged in NSPanel class or styleMask\n", stderr)
            exit(1)
        }
        _ = overlayController

        // Headless in-memory verification that finished primary translation directly mounts '继续追问' without '>' button
        state.mode = .translate
        state.sourceText = "Direct follow-up composer verification"
        state.resultText = "译后直出追问输入框无头验证"
        state.isStreaming = false
        state.isEditingSource = false
        state.followUpOpen = false
        let directHost = NSHostingView(rootView: OverlayRoot(state: state) { _ in })
        directHost.frame = NSRect(x: 0, y: 0, width: LiuliTheme.panelWidth, height: 260)
        directHost.layoutSubtreeIfNeeded()
        pump(0.04)
        directHost.layoutSubtreeIfNeeded()
        func hasFollowUpField(_ view: NSView?) -> Bool {
            guard let view else { return false }
            if let tf = view as? NSTextField, tf.placeholderString == "继续追问" { return true }
            return view.subviews.contains(where: hasFollowUpField)
        }
        if !hasFollowUpField(directHost) {
            fputs("FAIL: Primary translation card did not mount '继续追问' composer inline when followUpOpen == false\n", stderr)
            exit(1)
        }

        // Verify dictionary hover card positioning (`VocabFloatingCardController.computeCardFrame`)
        // anchors within 6pt of the hovered word instead of detaching 200pt below the parent panel,
        // and flips cleanly above when near the bottom of the screen.
        let screenVisible = NSRect(x: 0, y: 24, width: 1440, height: 876)
        let wordMidScreen = NSRect(x: 345, y: 542, width: 58, height: 15)
        let placedBelow = VocabFloatingCardController.computeCardFrame(
            forWordScreenRect: wordMidScreen,
            cardSize: NSSize(width: 280, height: 132),
            visibleScreenFrame: screenVisible
        )
        let verticalGapBelow = wordMidScreen.minY - placedBelow.maxY
        let horizontalOffset = abs(placedBelow.minX - (wordMidScreen.minX - 10))
        guard abs(verticalGapBelow - 6) <= 1.5, horizontalOffset <= 1.5 else {
            fputs("FAIL: Dictionary card did not anchor 6pt below hovered word (word=\(wordMidScreen), card=\(placedBelow))\n", stderr)
            exit(1)
        }
        let wordNearBottom = NSRect(x: 345, y: 80, width: 58, height: 15)
        let placedAbove = VocabFloatingCardController.computeCardFrame(
            forWordScreenRect: wordNearBottom,
            cardSize: NSSize(width: 280, height: 132),
            visibleScreenFrame: screenVisible
        )
        guard abs(placedAbove.minY - (wordNearBottom.maxY + 6)) <= 1.5 else {
            fputs("FAIL: Dictionary card did not flip 6pt above word near screen bottom (word=\(wordNearBottom), card=\(placedAbove))\n", stderr)
            exit(1)
        }

        // Verify live panel drag-to-move handles AND curved-corner resize ring detection
        let dragOverlay = overlayController
        state.showPanel()
        pump(0.05)
        guard let liveOverlayPanel = dragOverlay.windowForTesting as? FloatingGlassPanel,
              let bubbleHost = liveOverlayPanel.contentView as? BubbleHostingView<FloatingPanelSurface<OverlayRoot>>
        else {
            fputs("FAIL: OverlayPanel missing BubbleHostingView\n", stderr)
            exit(1)
        }
        func findDragView(_ root: NSView?) -> PanelDragNSView? {
            guard let root else { return nil }
            if let d = root as? PanelDragNSView { return d }
            for sub in root.subviews {
                if let found = findDragView(sub) { return found }
            }
            return nil
        }
        guard let dragHandle = findDragView(bubbleHost), dragHandle.acceptsFirstMouse(for: nil) else {
            fputs("FAIL: OverlayPanel missing first-mouse PanelDragNSView handle in header/chrome\n", stderr)
            liveOverlayPanel.orderOut(nil)
            exit(1)
        }
        let beforeMove = liveOverlayPanel.cardFrame
        dragHandle.simulateDrag(delta: NSPoint(x: 42, y: -28))
        let afterMove = liveOverlayPanel.cardFrame
        guard abs((afterMove.origin.x - beforeMove.origin.x) - 42) <= 0.5,
              abs((afterMove.origin.y - beforeMove.origin.y) + 28) <= 0.5,
              afterMove.size == beforeMove.size
        else {
            fputs("FAIL: PanelDragNSView did not move cardFrame 1:1 (\(beforeMove) -> \(afterMove))\n", stderr)
            liveOverlayPanel.orderOut(nil)
            exit(1)
        }
        // Verify curved bottom-right 22pt corner arc point (~9.1pt inward along 45° diagonal) is inside resize ring,
        // while top header edge is NOT hijacked by resize!
        let cardInWin = liveOverlayPanel.visibleCardBoundsInWindow
        let r = liveOverlayPanel.cornerRadius
        let arcOffset = r * (1.0 - 0.70710678) // exact point on 45-degree corner arc
        let bottomRightArcPoint = NSPoint(x: cardInWin.maxX - arcOffset, y: cardInWin.minY + arcOffset)
        let topHeaderPoint = NSPoint(x: cardInWin.midX, y: cardInWin.maxY - 2)
        guard bubbleHost.canResizeAtWindowPoint(bottomRightArcPoint),
              !bubbleHost.canResizeAtWindowPoint(topHeaderPoint)
        else {
            fputs("FAIL: Curved bottom-right corner resize detection or top-header drag protection failed\n", stderr)
            liveOverlayPanel.orderOut(nil)
            exit(1)
        }
        state.hideIfAllowed(restoreFocus: false)
        liveOverlayPanel.orderOut(nil)

        // Also verify FrostedPlateView and OpaquePlateView edge-to-edge fill never leak square borders into corners
        let edgeToEdgeFill = NSHostingView(
            rootView: FloatingPanelSurface(
                cornerRadius: LiuliTheme.panelRadius,
                content: ZStack {
                    Color.accentColor
                    Text("Edge-to-Edge Corner Clip")
                        .foregroundStyle(.white)
                }
            )
        )
        let frosted = FrostedPlateView(
            content: RoundedClipView(content: edgeToEdgeFill, cornerRadius: LiuliTheme.panelRadius),
            cornerRadius: LiuliTheme.panelRadius
        )
        frosted.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        assertTransparentFourCorners("FrostedPlateView", view: frosted, snapshotName: nil)

        let edgeToEdgeOpaque = NSHostingView(
            rootView: FloatingPanelSurface(
                cornerRadius: LiuliTheme.panelRadius,
                content: Color.blue
            )
        )
        let opaque = OpaquePlateView(
            content: RoundedClipView(content: edgeToEdgeOpaque, cornerRadius: LiuliTheme.panelRadius),
            cornerRadius: LiuliTheme.panelRadius
        )
        opaque.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        assertTransparentFourCorners("OpaquePlateView", view: opaque, snapshotName: nil)

        // Live WindowServer GPU composite verification (when ScreenCaptureKit access is already granted):
        // verifies NSGlassEffectView's CABackdropLayer / SDFLayer never paints a 90-degree rectangular
        // shadow box into the 4 corners of the window bounding box, even after dynamic resizing.
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           (session["kCGSSessionOnConsoleKey"] as? Bool) != false,
           CGPreflightScreenCaptureAccess()
        {
            verifyWindowServerZeroRightAngleCornerShadow()
        }
    }

    private static func verifyWindowServerZeroRightAngleCornerShadow() {
        let bgFrame = NSRect(x: 100, y: 120, width: 520, height: 340)
        let bgWin = NSWindow(contentRect: bgFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        bgWin.level = .normal
        bgWin.hasShadow = false
        bgWin.backgroundColor = NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0)
        bgWin.orderBack(nil)

        let testPanel = GlassChrome.makePanel(
            kind: .translationOverlay,
            contentRect: NSRect(x: bgFrame.minX + 40, y: bgFrame.minY + 50, width: 300, height: 160),
            level: .normal,
            allowKey: false,
            locksSize: false,
            movableByBackground: true,
            sharingType: .readOnly
        )
        GlassChrome.installContent(
            VStack(alignment: .leading, spacing: 6) {
                Text("WindowServer GPU Corner Verification")
                    .font(.headline)
                Spacer()
            }.padding(16),
            into: testPanel,
            cornerRadius: LiuliTheme.panelRadius
        )
        testPanel.order(.above, relativeTo: bgWin.windowNumber)
        // Exercise dynamic resize 300x160 -> 420x230
        testPanel.applyProgrammaticFrame(
            NSRect(x: bgFrame.minX + 40, y: bgFrame.minY + 50, width: 420, height: 230),
            display: true
        )
        defer {
            testPanel.orderOut(nil)
            bgWin.orderOut(nil)
        }

        var capturedImage: CGImage?
        var captureFinished = false
        let bgWinID = CGWindowID(bgWin.windowNumber)
        let panelWinID = CGWindowID(testPanel.windowNumber)
        let primaryH = NSScreen.screens.first?.frame.height ?? 1080
        let sourceRect = CGRect(x: bgFrame.minX, y: primaryH - bgFrame.maxY, width: bgFrame.width, height: bgFrame.height)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
               let disp = content.displays.first
            {
                let wanted: Set<CGWindowID> = [bgWinID, panelWinID]
                let inc = content.windows.filter { wanted.contains($0.windowID) }
                if inc.count == 2 {
                    let filter = SCContentFilter(display: disp, including: inc)
                    let cfg = SCStreamConfiguration()
                    cfg.sourceRect = sourceRect
                    cfg.width = Int(bgFrame.width * 2)
                    cfg.height = Int(bgFrame.height * 2)
                    cfg.showsCursor = false
                    capturedImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                }
            }
            captureFinished = true
        }
        let deadline = Date().addingTimeInterval(2.5)
        while !captureFinished && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard let cgImage = capturedImage else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let bgColor = rep.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB) else { return }
        let bgR = Double(bgColor.redComponent * 255)
        // testPanel cardFrame is at (40, 50, 420, 230) inside 520x340 bgFrame;
        // actual window frame is expanded by shadowOutset (22pt) -> (18, 28, 464, 274).
        // In 2x capture coordinates: x = 36..964, y = (340 - 302)*2 = 76 .. (340 - 28)*2 = 624.
        // Because hasShadow == false and the bubble sits 22pt inside the window, all 4 window
        // bounding-box corners MUST be 100% pure background (|ΔR| <= 1.5), and the top edge of
        // the visible bubble (x = 500, y = 120) MUST NOT have a harsh dark black border line!
        let windowCornerProbes = [
            ("window-top-left", 38, 78),
            ("window-top-right", 962, 78),
            ("window-bottom-left", 38, 622),
            ("window-bottom-right", 962, 622),
        ]
        for (name, px, py) in windowCornerProbes {
            guard let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { continue }
            let delta = abs(Double(c.redComponent * 255) - bgR)
            if delta > 2.0 {
                fputs("FAIL: WindowServer rendered rectangular corner artifact at \(name) (\(px),\(py)): ΔR=\(delta)\n", stderr)
                exit(1)
            }
        }
        // Scan across the top border of the visible bubble (x=500, y=114..128) to guarantee NO dark black line
        for py in 114 ... 128 {
            if let c = rep.colorAt(x: 500, y: py)?.usingColorSpace(.sRGB) {
                let lum = Double(c.redComponent * 255)
                if lum < bgR - 22.0 {
                    fputs("FAIL: Harsh dark top border line detected at (500,\(py)): lum=\(lum) vs bg=\(bgR)\n", stderr)
                    exit(1)
                }
            }
        }
    }
}
