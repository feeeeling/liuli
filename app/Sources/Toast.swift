import AppKit
import SwiftUI

@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var dismissTask: Task<Void, Never>?

    static func show(_ text: String) {
        hide()
        let hosting = NSHostingView(rootView: ToastView(text: text))
        hosting.frame = NSRect(x: 0, y: 0, width: 280, height: 48)
        let panel = OverlayPanel(
            contentRect: hosting.frame,
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        GlassChrome.configurePanel(panel)
        panel.hidesOnDeactivate = false
        panel.contentView = GlassChrome.wrap(hosting, cornerRadius: LiuliTheme.panelRadius)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(
                x: screen.midX - 140,
                y: screen.minY + 80
            ))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    static func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct ToastView: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
    }
}
