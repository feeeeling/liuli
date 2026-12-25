import AppKit
import ApplicationServices
import ClipboardCore
import ClipboardMac
import CoreGraphics
import SwiftUI

@MainActor
final class ClipboardPanelController: NSObject, NSWindowDelegate {
    private let state: AppState
    private let history: ClipboardHistory
    private let settings: () -> Void
    private var panel: FloatingGlassPanel?
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private var keyMonitor: Any?

    var windowForTesting: NSPanel? { panel }

    private static let copyOnlyBundlePrefixes = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "io.alacritty",
        "com.github.wez.wezterm",
        "com.1password",
        "com.agilebits",
        "com.bitwarden",
        "com.apple.passwords",
        "com.apple.keychainaccess",
    ]

    init(state: AppState, history: ClipboardHistory, settings: @escaping () -> Void) {
        self.state = state; self.history = history; self.settings = settings
        super.init()
        history.onToggle = { [weak self] in self?.toggle() }
        history.onDismiss = { [weak self] restore in self?.hide(restore: restore) }
        history.onPasteAfterRestore = { [weak self] in self?.pasteToRestoredTarget() }
        history.onSizeChanged = { [weak self] in self?.fit() }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true else { return event }
            if let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            guard !event.modifierFlags.contains(.command) || event.keyCode == 51 else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 { self.hide(); return nil }
            if (event.keyCode == 36 || event.keyCode == 76) && flags.contains(.shift) {
                Task { await self.history.copySelected(paste: false) }
                return nil
            }
            if event.keyCode == 125 || event.keyCode == 126 {
                self.history.moveSelection(event.keyCode == 125 ? 1 : -1); return nil
            }
            if event.keyCode == 51 && flags.contains(.command) { Task { await self.history.removeSelected() }; return nil }
            if flags.contains(.option), let text = event.charactersIgnoringModifiers, let digit = Int(text), (1...9).contains(digit) {
                Task { await self.history.copySelected(index: digit - 1, paste: flags.contains(.shift) ? false : nil) }; return nil
            }
            return event
        }
    }

    @discardableResult
    func ensurePanelForTesting() -> FloatingGlassPanel {
        ensurePanel()
    }

    func applyFitForTesting() {
        fit()
    }

    private func ensurePanel() -> FloatingGlassPanel {
        if let panel { return panel }
        let panel = GlassChrome.makePanel(
            kind: .clipboardHistory,
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 260),
            level: .floating,
            allowKey: true,
            locksSize: true,
            movableByBackground: true,
            sharingType: .none
        )
        panel.delegate = self
        let root = ClipboardHistoryView(state: state, history: history) { [weak self] in
            self?.hide(restore: false)
            self?.settings()
        }
        GlassChrome.installContent(root, into: panel, cornerRadius: LiuliTheme.panelRadius)
        self.panel = panel
        return panel
    }

    private func toggle() {
        if history.isVisible { hide(); return }
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            previousApp = front
            previousWindow = nil
        } else {
            previousWindow = NSApp.keyWindow
        }
        let panel = ensurePanel()
        history.prepareToShow()
        let mouse = NSEvent.mouseLocation
        let visible = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let width = min(CGFloat(480), visible.width - 24)
        let height = min(CGFloat(124 + max(1, min(history.records.count, 7)) * 64), 520, visible.height - 24)
        let origin = NSPoint(
            x: min(max(mouse.x + 12, visible.minX + 12), visible.maxX - width - 12),
            y: min(max(mouse.y - height - 12, visible.minY + 12), visible.maxY - height - 12)
        )
        panel.applyProgrammaticFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: false)
        panel.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func fit() {
        guard let panel, history.isVisible else { return }
        let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let height = min(CGFloat(124 + max(1, min(history.records.count, 7)) * 64), 520, visible.height - 24)
        let width = min(CGFloat(480), visible.width - 24)
        var frame = panel.cardFrame
        let top = min(frame.maxY, visible.maxY - 12)
        frame.size = NSSize(width: width, height: height)
        frame.origin.y = max(visible.minY + 12, top - height)
        frame.origin.x = max(visible.minX + 12, min(frame.minX, visible.maxX - width - 12))
        panel.applyProgrammaticFrame(frame, display: true)
    }

    private func hide(restore: Bool = true) {
        guard let panel, history.isVisible else { return }
        let canRestore = restore && NSApp.isActive && panel.isKeyWindow
        history.isVisible = false; panel.orderOut(nil)
        if canRestore {
            if let app = previousApp, app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated {
                app.activate(options: [])
            } else if let window = previousWindow, window.isVisible {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func pasteToRestoredTarget() {
        guard let target = previousApp,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !target.isTerminated
        else { return }
        let bundle = (target.bundleIdentifier ?? "").lowercased()
        if Self.copyOnlyBundlePrefixes.contains(where: { bundle.hasPrefix($0) }) {
            Toast.show("已复制到剪贴板（终端/隐私应用需手动粘贴）")
            return
        }
        guard Permissions.accessibilityTrusted else {
            Toast.show("已复制到剪贴板")
            return
        }
        let expectedPID = target.processIdentifier
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(65))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedPID else { return }
            if Self.isFocusedSecureTextField() {
                Toast.show("已复制到剪贴板（密码框请手动粘贴）")
                return
            }
            Self.postCommandV()
        }
    }

    private static func isFocusedSecureTextField() -> Bool {
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(),
            kAXFocusedUIElementAttribute as CFString,
            &focused
        ) == .success, let focused else { return false }
        var subrole: AnyObject?
        if AXUIElementCopyAttributeValue(
            focused as! AXUIElement,
            kAXSubroleAttribute as CFString,
            &subrole
        ) == .success, let str = subrole as? String {
            return str == (kAXSecureTextFieldSubrole as String)
        }
        return false
    }

    private static func postCommandV() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    func windowDidResignKey(_ notification: Notification) { hide(restore: false) }
}

private struct ClipboardHistoryView: View {
    var state: AppState
    @Bindable var history: ClipboardHistory
    var settings: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索复制记录…", text: $history.query)
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .focused($searchFocused)
                    .onSubmit { Task { await history.copySelected() } }
                    .disabled(history.usingRecord)
                Button("Esc") { history.dismiss() }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .overlay(alignment: .top) {
                PanelDragHandle().frame(height: 14)
            }
            Divider().opacity(0.35).padding(.horizontal, 12)
            if history.records.isEmpty {
                Text(history.query.isEmpty ? "复制文字或图片后，会出现在这里" : "没有匹配的记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(history.records.enumerated()), id: \.element.id) { index, record in
                                row(record, index: index).id(record.id)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .scrollIndicators(.never)
                    .scrollContentBackground(.hidden)
                    .clipped()
                    .onChange(of: history.selectedID) { _, id in
                        if let id { proxy.scrollTo(id, anchor: nil) }
                    }
                }
            }
            Divider().opacity(0.35).padding(.horizontal, 12)
            HStack {
                Text(history.status).lineLimit(2)
                Spacer(minLength: 4)
                Button(history.enabled ? "暂停记录" : "继续记录") { history.setEnabled(!history.enabled) }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                Button(action: settings) { Image(systemName: "gearshape") }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .help("剪贴板设置")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 9)
            HStack(spacing: 12) {
                Text("↑↓ 选择")
                Text(history.autoPaste ? "↵ 粘贴" : "↵ 复制")
                if history.autoPaste { Text("⇧↵ 仅复制") }
                Text("⌘⌫ 删除")
                Spacer()
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { searchFocused = true }
        .onChange(of: history.isVisible) { _, visible in if visible { searchFocused = true } }
    }

    private func row(_ record: ClipboardRecord, index: Int) -> some View {
        let selected = record.id == history.selectedID
        return Button {
            history.selectedID = record.id
            let copyOnly = NSEvent.modifierFlags.contains(.shift)
            Task { await history.copySelected(paste: copyOnly ? false : nil) }
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let data = record.thumbnail, let image = NSImage(data: data) { Image(nsImage: image).resizable().scaledToFit() }
                    else { Image(systemName: record.isImage ? "photo" : "text.alignleft").foregroundStyle(selected ? .white.opacity(0.8) : .secondary) }
                }.frame(width: 32, height: 32).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.preview).font(.system(size: 12 + state.panelFontScale.delta * 0.75)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 5) {
                        if !record.source.isEmpty {
                            Text(record.source)
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(selected ? Color.white.opacity(0.18) : Color.primary.opacity(0.06))
                                )
                        }
                        if record.isImage, let w = record.width, let h = record.height, w > 0, h > 0 {
                            Text("\(w)×\(h)")
                                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(selected ? Color.white.opacity(0.18) : Color.primary.opacity(0.06))
                                )
                        }
                        Text(record.date.formatted(date: .numeric, time: .shortened))
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(selected ? .white.opacity(0.82) : .secondary)
                    .lineLimit(1)
                }
                if index < 9 { Text("⌥\(index + 1)").font(.system(size: 10)).foregroundStyle(selected ? .white.opacity(0.7) : .secondary) }
            }.padding(.horizontal, 10).padding(.vertical, 9).frame(minHeight: 55)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(history.usingRecord)
    }
}
