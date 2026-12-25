import AppKit
import SwiftUI

/// Shared floating NSPanel used by Translation Overlay, Clipboard History, and Toast.
/// Uses `hasShadow = false` + an internal transparent `shadowOutset` halo so SwiftUI renders
/// the authentic macOS Notification Bubble Liquid Glass refraction, luminous specular rim,
/// and airy continuous-squircle drop shadow — making WindowServer 90-degree rectangular
/// shadow artifacts and dark top border lines mathematically impossible.
@MainActor
final class FloatingGlassPanel: NSPanel {
    static let shadowOutset: CGFloat = 22

    enum Kind {
        case translationOverlay
        case clipboardHistory
        case vocabCard
        case toast
    }

    let kind: Kind
    var allowKey: Bool
    var locksSizeToProgrammaticFrame: Bool
    var cornerRadius: CGFloat = LiuliTheme.panelRadius
    var minCardSize: NSSize = NSSize(width: 320, height: 140) {
        didSet {
            if !locksSizeToProgrammaticFrame {
                minSize = Self.expandedWindowSize(for: minCardSize)
            }
        }
    }
    var maxCardSize: NSSize = NSSize(width: 900, height: 900) {
        didSet {
            if !locksSizeToProgrammaticFrame {
                maxSize = Self.expandedWindowSize(for: maxCardSize)
            }
        }
    }
    var onLiveResizeWillStart: (() -> Void)?
    var onLiveResizeDidEnd: (() -> Void)?
    var onResizeReset: (() -> Void)?
    var onWindowDragStarted: (() -> Void)?
    weak var hostingView: NSView?

    static func expandedWindowRect(for cardRect: NSRect) -> NSRect {
        cardRect.insetBy(dx: -shadowOutset, dy: -shadowOutset)
    }

    static func expandedWindowSize(for cardSize: NSSize) -> NSSize {
        NSSize(width: cardSize.width + shadowOutset * 2, height: cardSize.height + shadowOutset * 2)
    }

    /// Logical screen frame of the visible glass bubble (excluding the transparent `shadowOutset` halo).
    var cardFrame: NSRect {
        frame.insetBy(dx: Self.shadowOutset, dy: Self.shadowOutset)
    }

    /// Bounds of the visible glass bubble in window coordinates.
    var visibleCardBoundsInWindow: NSRect {
        NSRect(origin: .zero, size: frame.size).insetBy(dx: Self.shadowOutset, dy: Self.shadowOutset)
    }

    init(
        kind: Kind,
        contentRect: NSRect,
        allowKey: Bool,
        locksSizeToProgrammaticFrame: Bool
    ) {
        self.kind = kind
        self.allowKey = allowKey
        self.locksSizeToProgrammaticFrame = locksSizeToProgrammaticFrame
        let windowRect = Self.expandedWindowRect(for: contentRect)
        super.init(
            contentRect: windowRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        if locksSizeToProgrammaticFrame {
            minSize = windowRect.size
            maxSize = windowRect.size
        } else {
            minSize = Self.expandedWindowSize(for: minCardSize)
            maxSize = Self.expandedWindowSize(for: maxCardSize)
        }
    }

    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
    override var acceptsFirstResponder: Bool { allowKey }

    override func becomeKey() {
        super.becomeKey()
        if let target = hostingView {
            GlassChrome.stripFocusAndScrollChrome(from: target)
            DispatchQueue.main.async { [weak target] in
                if let target {
                    GlassChrome.stripFocusAndScrollChrome(from: target)
                }
            }
        }
    }

    /// Sets the logical visible bubble frame (automatically padding the backing transparent window by `shadowOutset`).
    func applyProgrammaticFrame(_ cardRect: NSRect, display: Bool) {
        let windowRect = Self.expandedWindowRect(for: cardRect)
        if locksSizeToProgrammaticFrame {
            minSize = .zero
            maxSize = NSSize(width: 10000, height: 10000)
        }
        setFrame(windowRect, display: display)
        contentView?.layoutSubtreeIfNeeded()
        if locksSizeToProgrammaticFrame {
            minSize = windowRect.size
            maxSize = windowRect.size
        }
        if let target = hostingView {
            GlassChrome.stripFocusAndScrollChrome(from: target)
        }
    }
}

typealias OverlayPanel = FloatingGlassPanel

/// Custom `NSHostingView` that makes the outer transparent shadow halo click-through
/// and provides smooth edge/corner drag resizing directly along the visible continuous-rounded
/// glass bubble contour (with native macOS resize cursors and double-click auto-size reset)
/// without enabling AppKit's rectangular `.resizable` window chrome.
@MainActor
final class BubbleHostingView<Content: View>: NSHostingView<Content> {
    weak var ownerPanel: FloatingGlassPanel?

    private enum ResizeEdge {
        case right
        case bottom
        case bottomRight
        case left
        case bottomLeft

        var cursor: NSCursor {
            if #available(macOS 15.0, *) {
                switch self {
                case .left:
                    return NSCursor.frameResize(position: .left, directions: .all)
                case .right:
                    return NSCursor.frameResize(position: .right, directions: .all)
                case .bottom:
                    return NSCursor.frameResize(position: .bottom, directions: .all)
                case .bottomLeft:
                    return NSCursor.frameResize(position: .bottomLeft, directions: .all)
                case .bottomRight:
                    return NSCursor.frameResize(position: .bottomRight, directions: .all)
                }
            }
            switch self {
            case .left, .right:
                return .resizeLeftRight
            case .bottom, .bottomLeft, .bottomRight:
                return .resizeUpDown
            }
        }
    }

    private var activeResizeEdge: ResizeEdge?
    private var hoveredResizeEdge: ResizeEdge?
    private var initialMouseScreen: NSPoint = .zero
    private var initialCardFrame: NSRect = .zero
    private var resizeTrackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let resizeTrackingArea {
            removeTrackingArea(resizeTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        resizeTrackingArea = area
    }

    /// Signed distance from `p` to a rounded rectangle (`sdf == 0` lies directly on the curved corner/edge contour).
    private static func signedDistanceToRoundedRect(_ p: NSPoint, rect: NSRect, radius: CGFloat) -> CGFloat {
        let r = min(radius, min(rect.width, rect.height) * 0.5)
        let halfW = rect.width * 0.5 - r
        let halfH = rect.height * 0.5 - r
        let dx = abs(p.x - rect.midX) - halfW
        let dy = abs(p.y - rect.midY) - halfH
        let outside = hypot(max(dx, 0), max(dy, 0))
        let inside = min(max(dx, dy), 0)
        return outside + inside - r
    }

    private func detectResizeEdge(at pointInWindow: NSPoint) -> ResizeEdge? {
        guard let panel = ownerPanel, !panel.locksSizeToProgrammaticFrame else { return nil }
        let card = panel.visibleCardBoundsInWindow
        guard card.width > 40, card.height > 40 else { return nil }

        let sdf = Self.signedDistanceToRoundedRect(pointInWindow, rect: card, radius: panel.cornerRadius)
        // Allow grabbing within 6pt outside and 5pt inside the visible rounded contour (including curved corners!)
        guard sdf >= -5.0, sdf <= 6.0 else { return nil }

        // Keep the top edge & top corners dedicated to drag-to-move so grabbing the header never resizes by mistake
        let cornerSpan = max(panel.cornerRadius + 4, 24)
        if pointInWindow.y > card.maxY - 14 {
            return nil
        }

        let inBottomCornerBand = pointInWindow.y <= card.minY + cornerSpan
        let inLeftCornerBand = pointInWindow.x <= card.minX + cornerSpan
        let inRightCornerBand = pointInWindow.x >= card.maxX - cornerSpan

        if inRightCornerBand && inBottomCornerBand { return .bottomRight }
        if inLeftCornerBand && inBottomCornerBand { return .bottomLeft }
        if pointInWindow.x >= card.maxX - 10 { return .right }
        if pointInWindow.x <= card.minX + 10 { return .left }
        if pointInWindow.y <= card.minY + 10 { return .bottom }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let panel = ownerPanel else { return super.hitTest(point) }
        let pointInWindow = superview?.convert(point, to: nil) ?? point
        let card = panel.visibleCardBoundsInWindow
        let sdf = Self.signedDistanceToRoundedRect(pointInWindow, rect: card, radius: panel.cornerRadius)
        let maxOutset: CGFloat = panel.locksSizeToProgrammaticFrame ? 0.5 : 6.0
        guard sdf <= maxOutset else {
            return nil
        }
        if detectResizeEdge(at: pointInWindow) != nil {
            return self
        }
        return super.hitTest(point)
    }

    private func updateResizeCursor(at pointInWindow: NSPoint) {
        let next = activeResizeEdge ?? detectResizeEdge(at: pointInWindow)
        if next != hoveredResizeEdge {
            hoveredResizeEdge = next
            if let next {
                next.cursor.set()
            } else {
                NSCursor.arrow.set()
            }
        } else if let next {
            next.cursor.set()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateResizeCursor(at: event.locationInWindow)
        if hoveredResizeEdge == nil {
            super.mouseMoved(with: event)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if let edge = activeResizeEdge ?? detectResizeEdge(at: event.locationInWindow) {
            hoveredResizeEdge = edge
            edge.cursor.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if activeResizeEdge == nil, hoveredResizeEdge != nil {
            hoveredResizeEdge = nil
            NSCursor.arrow.set()
        }
        super.mouseExited(with: event)
    }

    func canResizeAtWindowPoint(_ pointInWindow: NSPoint) -> Bool {
        detectResizeEdge(at: pointInWindow) != nil
    }

    override func mouseDown(with event: NSEvent) {
        if let edge = detectResizeEdge(at: event.locationInWindow), let panel = ownerPanel {
            if event.clickCount == 2 {
                activeResizeEdge = nil
                hoveredResizeEdge = nil
                NSCursor.arrow.set()
                panel.onResizeReset?()
                return
            }
            activeResizeEdge = edge
            edge.cursor.set()
            initialMouseScreen = NSEvent.mouseLocation
            initialCardFrame = panel.cardFrame
            panel.onLiveResizeWillStart?()
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let edge = activeResizeEdge, let panel = ownerPanel else {
            super.mouseDragged(with: event)
            return
        }
        edge.cursor.set()
        let now = NSEvent.mouseLocation
        let dx = now.x - initialMouseScreen.x
        let dy = now.y - initialMouseScreen.y
        var next = initialCardFrame
        let minW = panel.minCardSize.width
        let maxW = panel.maxCardSize.width
        let minH = panel.minCardSize.height
        let maxH = panel.maxCardSize.height

        switch edge {
        case .right:
            next.size.width = min(max(initialCardFrame.width + dx, minW), maxW)
        case .left:
            let w = min(max(initialCardFrame.width - dx, minW), maxW)
            next.origin.x = initialCardFrame.maxX - w
            next.size.width = w
        case .bottom:
            let h = min(max(initialCardFrame.height - dy, minH), maxH)
            next.origin.y = initialCardFrame.maxY - h
            next.size.height = h
        case .bottomRight:
            next.size.width = min(max(initialCardFrame.width + dx, minW), maxW)
            let h = min(max(initialCardFrame.height - dy, minH), maxH)
            next.origin.y = initialCardFrame.maxY - h
            next.size.height = h
        case .bottomLeft:
            let w = min(max(initialCardFrame.width - dx, minW), maxW)
            next.origin.x = initialCardFrame.maxX - w
            next.size.width = w
            let h = min(max(initialCardFrame.height - dy, minH), maxH)
            next.origin.y = initialCardFrame.maxY - h
            next.size.height = h
        }
        panel.applyProgrammaticFrame(next, display: true)
    }

    override func mouseUp(with event: NSEvent) {
        if activeResizeEdge != nil {
            activeResizeEdge = nil
            updateResizeCursor(at: event.locationInWindow)
            ownerPanel?.onLiveResizeDidEnd?()
            return
        }
        super.mouseUp(with: event)
    }
}

/// Native AppKit window-drag handle for SwiftUI floating panels.
/// Directly tracks screen-space cursor deltas (`setFrameOrigin`) at 120Hz so dragging works
/// smoothly on non-activating `.borderless` panels without stealing double-clicks.
struct PanelDragHandle: NSViewRepresentable {
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> PanelDragNSView {
        let v = PanelDragNSView()
        v.onDoubleClick = onDoubleClick
        return v
    }

    func updateNSView(_ nsView: PanelDragNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }
}

@MainActor
final class PanelDragNSView: NSView {
    var onDoubleClick: (() -> Void)?
    private var initialMouseScreen: NSPoint = .zero
    private var initialWindowOrigin: NSPoint = .zero
    private var isTrackingDrag = false
    private var didNotifyDragStart = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick {
            isTrackingDrag = false
            didNotifyDragStart = false
            onDoubleClick()
            return
        }
        guard let win = window else { return }
        initialMouseScreen = NSEvent.mouseLocation
        initialWindowOrigin = win.frame.origin
        isTrackingDrag = true
        didNotifyDragStart = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingDrag, let win = window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - initialMouseScreen.x
        let dy = now.y - initialMouseScreen.y
        if !didNotifyDragStart, hypot(dx, dy) >= 1.5 {
            didNotifyDragStart = true
            (win as? FloatingGlassPanel)?.onWindowDragStarted?()
        }
        win.setFrameOrigin(
            NSPoint(
                x: round(initialWindowOrigin.x + dx),
                y: round(initialWindowOrigin.y + dy)
            )
        )
    }

    override func mouseUp(with event: NSEvent) {
        isTrackingDrag = false
        didNotifyDragStart = false
    }

    func simulateDrag(delta: NSPoint) {
        guard let win = window else { return }
        let origin = win.frame.origin
        (win as? FloatingGlassPanel)?.onWindowDragStarted?()
        win.setFrameOrigin(
            NSPoint(
                x: round(origin.x + delta.x),
                y: round(origin.y + delta.y)
            )
        )
    }
}

/// Notification-bubble Liquid Glass chrome on macOS 26+, luminous frosted bubble on macOS 15.
@MainActor
enum GlassChrome {
    static var usesLiquidGlass: Bool {
        shouldUseLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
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

    @discardableResult
    static func installContent<Content: View>(
        _ rootView: Content,
        into panel: FloatingGlassPanel,
        cornerRadius: CGFloat = LiuliTheme.panelRadius
    ) -> NSHostingView<FloatingPanelSurface<Content>> {
        panel.cornerRadius = cornerRadius
        let surface = FloatingPanelSurface(
            cornerRadius: cornerRadius,
            shadowOutset: FloatingGlassPanel.shadowOutset,
            content: rootView
        )
        let hosting = BubbleHostingView(rootView: surface)
        hosting.ownerPanel = panel
        hosting.sizingOptions = []
        hosting.isVerticalContentSizeConstraintActive = false
        hosting.isHorizontalContentSizeConstraintActive = false
        hosting.safeAreaRegions = []
        hosting.focusRingType = .none
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        panel.hostingView = hosting
        if panel.locksSizeToProgrammaticFrame {
            panel.minSize = panel.frame.size
            panel.maxSize = panel.frame.size
        }
        stripFocusAndScrollChrome(from: hosting)
        return hosting
    }

    static func configurePanel(_ panel: NSPanel) {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Always disable WindowServer's rectangular window shadow; FloatingPanelSurface renders
        // the exact continuous-squircle Notification Bubble ambient shadow inside `shadowOutset`.
        panel.hasShadow = false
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

/// Authentic macOS Notification Bubble surface (`登录项已添加` 1:1 optical match):
/// - Luminous milky-white center core in Light Mode (rich charcoal frosted core in Dark Mode)
/// - Crystal-clear refractive outer Liquid Glass lens band (`.glassEffect(.clear.tint(...))`)
/// - Pure white inner specular highlight + whisper-light outer contour (zero harsh black top line)
/// - Airy continuous-squircle ambient shadow inside `shadowOutset` (zero rectangular corner box)
struct FloatingPanelSurface<Content: View>: View {
    let cornerRadius: CGFloat
    var shadowOutset: CGFloat = 0
    let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark

        bubbleCore(shape: shape, isDark: isDark)
            .overlay(
                // Pure luminous inner specular rim (eliminates any harsh dark border line)
                shape.strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color.white.opacity(0.24),
                                Color.white.opacity(0.11),
                                Color.white.opacity(0.16),
                            ]
                            : [
                                Color.white.opacity(0.90),
                                Color.white.opacity(0.58),
                                Color.white.opacity(0.76),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
                .allowsHitTesting(false)
            )
            .overlay(
                // Whisper-subtle silver outer contour (no black line on top or rounded corners!)
                shape.stroke(
                    isDark
                        ? Color.black.opacity(0.28)
                        : Color.black.opacity(0.055),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.36 : 0.055),
                radius: shadowOutset > 0 ? 15 : 0,
                x: 0,
                y: shadowOutset > 0 ? 5 : 0
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.16 : 0.022),
                radius: shadowOutset > 0 ? 3.5 : 0,
                x: 0,
                y: shadowOutset > 0 ? 1.5 : 0
            )
            .padding(shadowOutset)
            .focusable(false)
            .focusEffectDisabled()
            .ignoresSafeArea()
    }

    @ViewBuilder
    private func bubbleCore(shape: RoundedRectangle, isDark: Bool) -> some View {
        let clipped = content.clipShape(shape)

        if reduceTransparency || ProcessInfo.processInfo.environment["LIULI_FORCE_OPAQUE"] == "1" {
            clipped.background(
                shape.fill(isDark ? Color(white: 0.15) : Color(white: 0.98))
            )
        } else if GlassChrome.shouldUseLiquidGlass {
            if #available(macOS 26.0, *) {
                clipped
                    .background(
                        GeometryReader { geo in
                            let endR = max(max(geo.size.width, geo.size.height) * 0.58, 40)
                            shape.fill(
                                RadialGradient(
                                    colors: isDark
                                        ? [
                                            Color(white: 0.11).opacity(0.56),
                                            Color(white: 0.11).opacity(0.38),
                                            Color(white: 0.11).opacity(0.14),
                                        ]
                                        : [
                                            Color.white.opacity(0.44),
                                            Color.white.opacity(0.22),
                                            Color.white.opacity(0.02),
                                        ],
                                    center: .center,
                                    startRadius: 8,
                                    endRadius: endR
                                )
                            )
                        }
                    )
                    .glassEffect(
                        .clear.tint(
                            isDark
                                ? Color(white: 0.10).opacity(0.34)
                                : Color.white.opacity(0.24)
                        ),
                        in: shape
                    )
            } else {
                frostedFallback(clipped: clipped, shape: shape, isDark: isDark)
            }
        } else {
            frostedFallback(clipped: clipped, shape: shape, isDark: isDark)
        }
    }

    @ViewBuilder
    private func frostedFallback<V: View>(clipped: V, shape: RoundedRectangle, isDark: Bool) -> some View {
        clipped
            .background(
                shape.fill(isDark ? Color.black.opacity(0.18) : Color.white.opacity(0.42))
            )
            .background(.ultraThinMaterial, in: shape)
    }
}

/// Retained AppKit continuous-corner clip container for unit/smoke tests verifying standalone plate views.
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

@MainActor
final class FrostedPlateView: NSVisualEffectView {
    private let cornerRadius: CGFloat

    init(content: NSView, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        maskImage = GlassChrome.roundedMask(cornerRadius: cornerRadius)
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        content.focusRingType = .none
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
}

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
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        content.focusRingType = .none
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
}
