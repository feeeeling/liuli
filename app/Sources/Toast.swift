import AppKit
import SwiftUI

@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var dismissTask: Task<Void, Never>?

    static func show(_ text: String, action: (() -> Void)? = nil) {
        hide()
        let hosting = NSHostingView(
            rootView: ToastView(text: text, clickable: action != nil) {
                hide()
                action?()
            }
        )
        let fitted = hosting.fittingSize
        let width = min(max(ceil(fitted.width), 260), 400)
        let height = max(ceil(fitted.height), 44)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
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
                x: screen.midX - width / 2,
                y: screen.minY + 80
            ))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        let duration: Double = action == nil ? 2.2 : 3.6
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(duration))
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
    var clickable: Bool
    var onTap: () -> Void

    var body: some View {
        Group {
            if clickable {
                Button(action: onTap) {
                    label
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            } else {
                label
                    .foregroundStyle(.primary)
            }
        }
    }

    private var label: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
    }
}
