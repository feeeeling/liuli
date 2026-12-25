import AppKit
import Carbon
import Foundation

enum HotKeyAction: String, CaseIterable, Identifiable {
    case translateSelection
    case screenshotTranslate
    case screenshotOCR
    case formulaLatex
    case inputTranslate
    case silentOCR
    case clipboardHistory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .translateSelection: "选中翻译"
        case .screenshotTranslate: "截图翻译"
        case .screenshotOCR: "截图 OCR"
        case .formulaLatex: "公式转 LaTeX"
        case .inputTranslate: "输入翻译"
        case .silentOCR: "静默 OCR"
        case .clipboardHistory: "剪贴板历史"
        }
    }

    var carbonID: UInt32 {
        switch self {
        case .translateSelection: 1
        case .screenshotTranslate: 2
        case .screenshotOCR: 3
        case .formulaLatex: 4
        case .inputTranslate: 5
        case .silentOCR: 6
        case .clipboardHistory: 7
        }
    }

    var defaultChord: KeyChord {
        switch self {
        case .translateSelection: KeyChord(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey))
        case .screenshotTranslate: KeyChord(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey))
        case .screenshotOCR: KeyChord(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey | shiftKey))
        case .formulaLatex: KeyChord(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(optionKey))
        case .inputTranslate: KeyChord(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey))
        case .silentOCR: KeyChord(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey))
        case .clipboardHistory: KeyChord(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey))
        }
    }
}

struct KeyChord: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    var display: String {
        var parts = ""
        if modifiers & UInt32(controlKey) != 0 { parts += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { parts += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { parts += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { parts += "⌘" }
        parts += KeyChord.keyName(keyCode)
        return parts
    }

    static func from(event: NSEvent) -> KeyChord? {
        if event.keyCode == 53 { return nil }
        var mods: UInt32 = 0
        if event.modifierFlags.contains(.control) { mods |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { mods |= UInt32(optionKey) }
        if event.modifierFlags.contains(.shift) { mods |= UInt32(shiftKey) }
        if event.modifierFlags.contains(.command) { mods |= UInt32(cmdKey) }
        guard mods != 0 else { return nil }
        return KeyChord(keyCode: UInt32(event.keyCode), modifiers: mods)
    }

    private static func keyName(_ code: UInt32) -> String {
        let map: [UInt32: String] = [
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        ]
        return map[code] ?? "Key\(code)"
    }
}

@MainActor
final class HotKeyManager {
    private var refs: [EventHotKeyRef?] = []
    private var handler: EventHandlerRef?
    private let state: AppState
    private var localMonitor: Any?
    private var localClickMonitor: Any?
    private var clickMonitor: Any?
    private var deactivateObserver: NSObjectProtocol?

    init(state: AppState) {
        self.state = state
        installHandler()
        reregister()
        state.onHotKeysChanged = { [weak self] in self?.reregister() }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  self.state.isPanelVisible,
                  !self.state.isSelectingRegion,
                  !self.state.clipboardHistory.isVisible
            else {
                return event
            }
            if let keyWindow = NSApp.keyWindow,
               (keyWindow as? FloatingGlassPanel)?.kind != .translationOverlay
            {
                return event
            }
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if (event.keyCode == 36 || event.keyCode == 76),
               mods == .command,
               self.state.isEditingSource,
               !self.state.isStreaming
            {
                if !self.state.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || self.state.screenshot != nil {
                    self.state.retry()
                } else {
                    self.state.lastError = "请输入要翻译的文字"
                }
                return nil
            }
            guard event.keyCode == 53, !self.state.isPinned else {
                return event
            }
            self.state.hideIfAllowed(restoreFocus: true)
            return nil
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, self.state.isPanelVisible else { return event }
            if let win = event.window {
                if let glass = win as? FloatingGlassPanel {
                    if glass.kind == .vocabCard {
                        return event
                    }
                    if glass.kind != .translationOverlay {
                        self.state.hideIfAllowed(restoreFocus: false)
                    } else if !glass.visibleCardBoundsInWindow.insetBy(dx: -6, dy: -6).contains(event.locationInWindow) {
                        self.state.hideIfAllowed(restoreFocus: false)
                    }
                } else {
                    self.state.hideIfAllowed(restoreFocus: false)
                }
            }
            return event
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            guard let self, self.state.isPanelVisible else { return }
            if Self.isInputMethodMenuClick(at: NSEvent.mouseLocation) {
                return
            }
            self.state.hideIfAllowed(restoreFocus: false)
        }
        deactivateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.state.isPanelVisible,
                      !self.state.isSelectingRegion
                else { return }
                if Self.isInputMethodMenuClick(at: NSEvent.mouseLocation) {
                    return
                }
                self.state.hideIfAllowed(restoreFocus: false)
            }
        }
    }

    private static let inputSwitcherOwners: Set<String> = [
        "TextInputMenuAgent",
        "TextInputSwitcher",
    ]

    static func isInputMethodMenuClick(at mouse: NSPoint) -> Bool {
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
           screen.frame.maxY > screen.visibleFrame.maxY,
           mouse.y >= screen.visibleFrame.maxY - 1,
           mouse.x >= screen.frame.midX
        {
            return true
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        guard primaryHeight > 0 else { return false }
        let cgPoint = CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.05,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.contains(cgPoint)
            else {
                continue
            }
            let owner = (info[kCGWindowOwnerName as String] as? String) ?? ""
            if inputSwitcherOwners.contains(owner),
               rect.width >= 40, rect.width <= 440,
               rect.height >= 24, rect.height <= 640
            {
                return true
            }
        }
        return false
    }

    func reregister() {
        for ref in refs {
            if let ref {
                let status = UnregisterEventHotKey(ref)
                if status != noErr {
                    NSLog("[liuli] UnregisterEventHotKey failed: \(status)")
                }
            }
        }
        refs.removeAll()
        var seen = Set<String>()
        for action in HotKeyAction.allCases {
            let chord = state.chord(for: action)
            let fingerprint = "\(chord.keyCode)-\(chord.modifiers)"
            if seen.contains(fingerprint) {
                NSLog("[liuli] skip duplicate hotkey \(action.rawValue) \(chord.display)")
                continue
            }
            seen.insert(fingerprint)
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: fourChar("LIUL"), id: action.carbonID)
            let status = RegisterEventHotKey(
                chord.keyCode,
                chord.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr {
                refs.append(ref)
            } else {
                NSLog("[liuli] RegisterEventHotKey \(action.rawValue) failed: \(status)")
            }
        }
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let userData, let event else { return noErr }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            let id = hotKeyID.id
            guard hotKeyID.signature == fourChar("LIUL") else { return noErr }
            Task { @MainActor in
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                manager.handle(id: id)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, context, &handler)
    }

    private func handle(id: UInt32) {
        switch HotKeyAction.allCases.first(where: { $0.carbonID == id }) {
        case .translateSelection:
            state.translateSelection(triggerKeyCode: state.chord(for: .translateSelection).keyCode)
        case .screenshotTranslate: state.screenshotTranslate()
        case .screenshotOCR: state.screenshotOCR()
        case .formulaLatex: state.formulaToLatex()
        case .inputTranslate: state.inputTranslate()
        case .silentOCR: state.silentOCR()
        case .clipboardHistory: state.showClipboardHistory()
        case .none: break
        }
    }
}

private func fourChar(_ string: String) -> OSType {
    var result: OSType = 0
    for scalar in string.unicodeScalars.prefix(4) {
        result = (result << 8) + OSType(scalar.value)
    }
    return result
}
