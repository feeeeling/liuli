import AppKit
import SwiftUI

/// Shared floating NSPanel used by Translation Overlay, Clipboard History, and Toast
/// so every floating surface shares identical WindowServer backing, corner masking, and focus-ring stripping.
@MainActor
final class FloatingGlassPanel: NSPanel {
    enum Kind {
        case translationOverlay
        case clipboardHistory
        case toast
    }

    let kind: Kind
    var allowKey: Bool
    var locksSizeToProgrammaticFrame: Bool
    var cornerRadius: CGFloat = LiuliTheme.panelRadius
    weak var hostingView: NSView?

    init(
        kind: Kind,
        contentRect: NSRect,
        allowKey: Bool,
        locksSizeToProgrammaticFrame: Bool
    ) {
        self.kind = kind
        self.allowKey = allowKey
        self.locksSizeToProgrammaticFrame = locksSizeToProgrammaticFrame
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .fullSizeContentView, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        if locksSizeToProgrammaticFrame {
            minSize = contentRect.size
            maxSize = contentRect.size
        }
    }

    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
    override var acceptsFirstResponder: Bool { allowKey }

    override func becomeKey() {
        super.becomeKey()
        enforceRoundedWindowFrame()
        if let target = hostingView {
            GlassChrome.stripFocusAndScrollChrome(from: target)
            DispatchQueue.main.async { [weak self, weak target] in
                self?.enforceRoundedWindowFrame()
                if let target {
                    GlassChrome.stripFocusAndScrollChrome(from: target)
                }
            }
        }
    }

    override func orderFrontRegardless() {
        enforceRoundedWindowFrame()
        super.orderFrontRegardless()
        if hasShadow {
            invalidateShadow()
        }
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        enforceRoundedWindowFrame()
        super.makeKeyAndOrderFront(sender)
        if hasShadow {
            invalidateShadow()
        }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        let sizeChanged = abs(frame.width - frameRect.width) > 0.1 || abs(frame.height - frameRect.height) > 0.1
        super.setFrame(frameRect, display: flag)
        enforceRoundedWindowFrame()
        if sizeChanged {
            contentView?.layoutSubtreeIfNeeded()
            if hasShadow {
                invalidateShadow()
            }
        }
    }

    /// Clip both `contentView` and AppKit's private `NSNextStepFrame` (`contentView?.superview`)
    /// to continuous rounded corners when Liquid Glass (`NSGlassEffectView`) is active, preventing
    /// its internal `CABackdropLayer`/`SDFLayer` from painting a 90-degree rectangular shadow box
    /// into the 4 corners of the window backing store. On macOS 15 Frosted `NSVisualEffectView`,
    /// `FrostedPlateView.maskImage` already defines the rounded window and shadow mask natively.
    func enforceRoundedWindowFrame() {
        guard GlassChrome.usesLiquidGlass else { return }
        for view in [contentView, contentView?.superview].compactMap({ $0 }) {
            if !view.wantsLayer {
                view.wantsLayer = true
            }
            view.clipsToBounds = true
            view.layer?.cornerRadius = cornerRadius
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
        }
    }

    func applyProgrammaticFrame(_ frame: NSRect, display: Bool) {
        if locksSizeToProgrammaticFrame {
            minSize = frame.size
            maxSize = frame.size
        }
        setFrame(frame, display: display)
        contentView?.layoutSubtreeIfNeeded()
        enforceRoundedWindowFrame()
        if let target = hostingView {
            GlassChrome.stripFocusAndScrollChrome(from: target)
        }
        if hasShadow {
            invalidateShadow()
        }
    }
}

typealias OverlayPanel = FloatingGlassPanel

/// Panel / toast chrome: Liquid Glass on macOS 26+, frosted `NSVisualEffectView` below.
@MainActor
enum GlassChrome {
    static var usesLiquidGlass: Bool {
        shouldUseLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// Unified factory for all floating panels in Liuli.
    static func makePanel(
        kind: FloatingGlassPanel.Kind,
        contentRect: NSRect,
        level: NSWindow.Level = .floating,
        allowKey: Bool,
        locksSize: Bool,
        movableByBackground: Bool = false,
        sharingType: NSWindow.SharingType = .none
    ) -> FloatingGlassPanel {
        let panel = FloatingGlassPanel(
            kind: kind,
            contentRect: contentRect,
            allowKey: allowKey,
            locksSizeToProgrammaticFrame: locksSize
        )
        panel.isFloatingPanel = true
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        configurePanel(panel)
        panel.hidesOnDeactivate = false
        panel.sharingType = sharingType
        panel.isMovableByWindowBackground = movableByBackground
        panel.becomesKeyOnlyIfNeeded = !allowKey
        return panel
    }

    /// Unified SwiftUI content installer so every floating panel applies identical continuous
    /// corner clipping, safe-area suppression, and AppKit focus/scroll chrome stripping.
    @discardableResult
    static func installContent<Content: View>(
        _ rootView: Content,
        into panel: FloatingGlassPanel,
        cornerRadius: CGFloat = LiuliTheme.panelRadius
    ) -> NSHostingView<FloatingPanelSurface<Content>> {
        let surface = FloatingPanelSurface(cornerRadius: cornerRadius, content: rootView)
        let hosting = NSHostingView(rootView: surface)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.focusRingType = .none
        let chrome = wrap(hosting, cornerRadius: cornerRadius)
        chrome.focusRingType = .none
        panel.cornerRadius = cornerRadius
        panel.contentView = chrome
        panel.hostingView = hosting
        panel.enforceRoundedWindowFrame()
        stripFocusAndScrollChrome(from: hosting)
        if panel.hasShadow {
            panel.invalidateShadow()
        }
        return hosting
    }

    /// Configure transparent floating panel properties to match the active chrome.
    /// Because `wrapLiquidGlass` and `enforceRoundedWindowFrame()` clip the window's alpha backing
    /// store strictly to the continuous squircle contour (0.0 alpha outside the 16pt corner arcs),
    /// WindowServer derives a clean, smoothly curved drop shadow with zero 90-degree corner box.
    static func configurePanel(_ panel: NSPanel) {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
    }

    static func wrap(_ content: NSView, cornerRadius: CGFloat = LiuliTheme.panelRadius) -> NSView {
        let clipped = RoundedClipView(content: content, cornerRadius: cornerRadius)
        if usesLiquidGlass {
            if #available(macOS 26.0, *) {
                return wrapLiquidGlass(clipped, cornerRadius: cornerRadius)
            }
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return OpaquePlateView(content: clipped, cornerRadius: cornerRadius)
        }
        return FrostedPlateView(content: clipped, cornerRadius: cornerRadius)
    }

    static var shouldUseLiquidGlass: Bool {
        if ProcessInfo.processInfo.environment["LIULI_FORCE_FROSTED"] == "1" {
            return false
        }
        if #available(macOS 26.0, *), NSClassFromString("NSGlassEffectView") != nil {
            return true
        }
        return false
    }

    @available(macOS 26.0, *)
    private static func wrapLiquidGlass(_ clippedContent: RoundedClipView, cornerRadius: CGFloat) -> NSView {
        let glass = NSGlassEffectView()
        glass.cornerRadius = cornerRadius
        glass.style = .regular
        glass.tintColor = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor.black.withAlphaComponent(dark ? 0.32 : 0.10)
        }
        glass.focusRingType = .none
        glass.contentView = clippedContent
        clippedContent.translatesAutoresizingMaskIntoConstraints = false
        let container = clippedContent.superview ?? glass
        if container !== clippedContent {
            NSLayoutConstraint.activate([
                clippedContent.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                clippedContent.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                clippedContent.topAnchor.constraint(equalTo: container.topAnchor),
                clippedContent.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        }
        // Clip NSGlassEffectView externally inside a continuous-corner container (thaw-app/Thaw pattern):
        // without outer clipping, NSGlassEffectView's internal CABackdropLayer & SDFLayer paint dark
        // shadow pixels into the 4 square corners of its rectangular bounds.
        return RoundedClipView(content: glass, cornerRadius: cornerRadius)
    }

    static func stripFocusAndScrollChrome(from view: NSView?) {
        guard let view else { return }
        view.focusRingType = .none
        if let scroll = view as? NSScrollView {
            scroll.borderType = .noBorder
            scroll.focusRingType = .none
            scroll.drawsBackground = false
            scroll.backgroundColor = .clear
            scroll.hasVerticalScroller = false
            scroll.hasHorizontalScroller = false
            scroll.autohidesScrollers = true
        }
        if let field = view as? NSTextField {
            field.focusRingType = .none
            if field.isEditable {
                field.drawsBackground = false
                field.isBordered = false
                field.isBezeled = false
            }
        }
        if let text = view as? NSTextView {
            text.focusRingType = .none
            text.drawsBackground = false
            text.enclosingScrollView?.borderType = .noBorder
            text.enclosingScrollView?.drawsBackground = false
            text.enclosingScrollView?.focusRingType = .none
        }
        for sub in view.subviews {
            stripFocusAndScrollChrome(from: sub)
        }
    }

    static func roundedMask(cornerRadius: CGFloat) -> NSImage {
        let side = max(cornerRadius * 2 + 1, 3)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }
}

/// Shared SwiftUI root wrapper applied to every floating panel's view hierarchy.
struct FloatingPanelSurface<Content: View>: View {
    let cornerRadius: CGFloat
    let content: Content

    var body: some View {
        content
            .focusable(false)
            .focusEffectDisabled()
            .ignoresSafeArea()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Dedicated AppKit continuous-corner clip container that owns its backing CALayer
/// so NSHostingView, NSScrollView pockets, or focus rings can never bleed into the 4 corners.
@MainActor
final class RoundedClipView: NSView {
    private let cornerRadius: CGFloat

    init(content: NSView, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: content.frame)
        focusRingType = .none
        wantsLayer = true
        clipsToBounds = true
        enforceCornerMask()

        content.focusRingType = .none
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.clear.cgColor
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        enforceCornerMask()
    }

    override func layout() {
        super.layout()
        enforceCornerMask()
    }

    private func enforceCornerMask() {
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}

/// Non-interactive continuous-rounded 1px inner border rim used by non-Liquid-Glass plates
/// (`NSVisualEffectView` resets `layer.cornerRadius` on its own layer during `updateLayer()`,
/// so drawing a border directly on `NSVisualEffectView.layer` would draw a square 4-corner box).
@MainActor
private final class RoundedRimView: NSView {
    private let cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        applyRim()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        applyRim()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyRim()
    }

    func applyRim() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(dark ? 0.20 : 0.45).cgColor
    }
}

/// Frosted plate that samples the desktop. `maskImage` keeps the window shadow rounded.
@MainActor
final class FrostedPlateView: NSVisualEffectView {
    private let tint = NSView()
    private let rim: RoundedRimView
    private let cornerRadius: CGFloat
    private nonisolated(unsafe) var displayObserver: NSObjectProtocol?

    init(content: NSView, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        self.rim = RoundedRimView(cornerRadius: cornerRadius)
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        maskImage = GlassChrome.roundedMask(cornerRadius: cornerRadius)
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.cornerRadius = cornerRadius

        tint.wantsLayer = true
        tint.layer?.cornerRadius = cornerRadius
        tint.layer?.cornerCurve = .continuous
        tint.layer?.masksToBounds = true
        tint.translatesAutoresizingMaskIntoConstraints = false
        content.focusRingType = .none
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tint)
        addSubview(content)
        addSubview(rim)
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            tint.topAnchor.constraint(equalTo: topAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            rim.leadingAnchor.constraint(equalTo: leadingAnchor),
            rim.trailingAnchor.constraint(equalTo: trailingAnchor),
            rim.topAnchor.constraint(equalTo: topAnchor),
            rim.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        applyChrome()
        displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.applyChrome()
            }
        }
    }

    deinit {
        if let displayObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(displayObserver)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyChrome()
    }

    private func applyChrome() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if reduce {
            material = .contentBackground
            tint.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        } else {
            material = .hudWindow
            blendingMode = .behindWindow
            state = .active
            tint.layer?.backgroundColor = NSColor.black.withAlphaComponent(dark ? 0.16 : 0.03).cgColor
        }
        layer?.borderWidth = 0
        rim.applyRim()
    }
}

/// Solid rounded plate when the user turns on Reduce Transparency.
@MainActor
final class OpaquePlateView: NSView {
    private let cornerRadius: CGFloat

    init(content: NSView, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        content.focusRingType = .none
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        applyFill()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFill()
    }

    private func applyFill() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = (dark
            ? NSColor(white: 0.14, alpha: 1)
            : NSColor(white: 0.96, alpha: 1)).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(dark ? 0.16 : 0.55).cgColor
    }
}
