import AppKit
import SwiftMath
import SwiftUI

// MARK: - Micro-feedback Checkmark Button

struct CheckmarkIconButton: View {
    var systemName: String
    var help: String
    var enabled: Bool = true
    var active: Bool = false
    var showCheckOnTap: Bool = true
    var action: () -> Void

    @State private var checked = false

    var body: some View {
        Button {
            action()
            if showCheckOnTap {
                withAnimation(.snappy(duration: 0.18)) { checked = true }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.2))
                    withAnimation(.easeOut(duration: 0.18)) { checked = false }
                }
            }
        } label: {
            Image(systemName: checked ? "checkmark" : systemName)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(
                    checked ? Color.green
                        : active ? Color.accentColor
                        : (enabled ? Color.primary.opacity(0.62) : Color.secondary.opacity(0.32))
                )
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

// MARK: - Breathing Skeleton View

struct SkeletonPlaceholderView: View {
    var lines: Int = 2
    @State private var pulsing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(0 ..< lines, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(pulsing ? 0.12 : 0.05))
                    .frame(maxWidth: idx == lines - 1 && lines > 1 ? 190 : .infinity)
                    .frame(height: 12)
            }
        }
        .padding(.vertical, 3)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }
}

// MARK: - Wiki Citation Pills

struct WikiRefsBar: View {
    var refs: [WikiRefItem]
    var onOpen: (WikiRefItem) -> Void

    var body: some View {
        if !refs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(refs) { ref in
                        Button {
                            onOpen(ref)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "book.closed")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(ref.title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.accentColor.opacity(0.92))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(Color.accentColor.opacity(0.11))
                            )
                        }
                        .buttonStyle(.plain)
                        .help("在默认编辑器中打开 [\(ref.vault)] \(ref.path)")
                    }
                }
            }
        }
    }
}

// MARK: - Notification-Bubble Floating Dictionary Card Controller

/// Positions the dictionary hover card in screen coordinates directly adjacent (`6pt` gap)
/// to the hovered word fragment. Replaces `NSPopover`, which on macOS 26/27 refuses to overlap
/// SwiftUI `.glassEffect` containers and banishes the popover outside the entire parent panel.
@MainActor
final class VocabFloatingCardController {
    static let shared = VocabFloatingCardController()

    private var panel: FloatingGlassPanel?
    private(set) var currentVocabID: String?
    private var isPointerInsideCard = false
    private var onHoverExitCallback: (() -> Void)?

    var isShown: Bool {
        panel?.isVisible == true && currentVocabID != nil
    }

    var cardScreenFrame: NSRect? {
        guard isShown, let panel else { return nil }
        return panel.cardFrame
    }

    func isMouseNearOrInsideCard(_ screenPoint: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard isShown, let panel else { return false }
        return isPointerInsideCard || panel.cardFrame.insetBy(dx: -8, dy: -8).contains(screenPoint)
    }

    static func computeCardFrame(
        forWordScreenRect wordRect: NSRect,
        cardSize: NSSize,
        visibleScreenFrame visible: NSRect,
        gap: CGFloat = 6
    ) -> NSRect {
        let width = min(cardSize.width, max(200, visible.width - 20))
        let height = min(cardSize.height, max(80, visible.height - 20))

        // Align slightly left of the hovered word so the term header lines up naturally beneath the word
        var x = round(wordRect.minX - 10)
        x = min(max(x, visible.minX + 10), visible.maxX - width - 10)

        let belowY = round(wordRect.minY - height - gap)
        let aboveY = round(wordRect.maxY + gap)
        let y: CGFloat
        if belowY >= visible.minY + 10 {
            y = belowY
        } else if aboveY + height <= visible.maxY - 10 {
            y = aboveY
        } else {
            let spaceBelow = wordRect.minY - visible.minY
            let spaceAbove = visible.maxY - wordRect.maxY
            y = spaceBelow >= spaceAbove
                ? max(visible.minY + 10, belowY)
                : min(visible.maxY - height - 10, aboveY)
        }
        return NSRect(x: x, y: y, width: width, height: height)
    }

    func show(
        item: VocabItem,
        state: AppState,
        wordScreenRect: NSRect,
        onPointerEnter: @escaping () -> Void,
        onPointerExit: @escaping () -> Void
    ) {
        onHoverExitCallback = onPointerExit

        let cardView = VocabPopoverCard(item: item, state: state)
            .onHover { [weak self] inside in
                guard let self else { return }
                self.isPointerInsideCard = inside
                if inside {
                    onPointerEnter()
                } else {
                    self.onHoverExitCallback?()
                }
            }

        let probe = NSHostingView(rootView: cardView)
        let fitted = probe.fittingSize
        let cardSize = NSSize(
            width: max(280, ceil(fitted.width)),
            height: max(68, ceil(fitted.height))
        )

        let anchorCenter = NSPoint(x: wordScreenRect.midX, y: wordScreenRect.midY)
        let screen = NSScreen.screens.first { NSMouseInRect(anchorCenter, $0.frame, false) }
            ?? NSScreen.screens.first { $0.frame.intersects(wordScreenRect) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetCardFrame = Self.computeCardFrame(
            forWordScreenRect: wordScreenRect,
            cardSize: cardSize,
            visibleScreenFrame: visible
        )

        let vocabPanel: FloatingGlassPanel
        if let existing = panel {
            vocabPanel = existing
        } else {
            vocabPanel = GlassChrome.makePanel(
                kind: .vocabCard,
                contentRect: targetCardFrame,
                level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2),
                allowKey: false,
                locksSize: true,
                movableByBackground: false,
                sharingType: .none
            )
            panel = vocabPanel
        }

        if currentVocabID != item.id {
            isPointerInsideCard = false
            GlassChrome.installContent(cardView, into: vocabPanel, cornerRadius: 16)
        }
        currentVocabID = item.id
        vocabPanel.applyProgrammaticFrame(targetCardFrame, display: true)
        vocabPanel.alphaValue = 1
        vocabPanel.orderFrontRegardless()
    }

    func dismiss() {
        isPointerInsideCard = false
        currentVocabID = nil
        onHoverExitCallback = nil
        panel?.orderOut(nil)
    }
}

// MARK: - Hover Dictionary Popover Card

struct VocabPopoverCard: View {
    var item: VocabItem
    var state: AppState

    private var captureKey: String {
        "vocab:\(item.id)"
    }

    private var captureBody: String {
        var lines: [String] = ["\(item.source)\(item.target.map { " — \($0)" } ?? "")"]
        if let phonetic = item.phonetic, !phonetic.isEmpty {
            lines.append("音标：\(phonetic)")
        }
        if let pos = item.pos, !pos.isEmpty {
            lines.append("释义：\n" + pos.map { "- \($0)" }.joined(separator: "\n"))
        }
        if let ctx = item.contextMeaning, !ctx.isEmpty {
            lines.append("当前语境义：\(ctx)")
        }
        if let ex = item.example, !ex.isEmpty {
            lines.append("例句：\(ex)" + (item.exampleTranslation.map { "\n译文：\($0)" } ?? ""))
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.source)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                if let phonetic = item.phonetic, !phonetic.isEmpty {
                    Text(phonetic)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                CheckmarkIconButton(
                    systemName: state.speech.speakingTag == "vocab:\(item.id)" ? "stop.fill" : "speaker.wave.2",
                    help: "朗读词汇",
                    active: state.speech.speakingTag == "vocab:\(item.id)",
                    showCheckOnTap: false
                ) {
                    state.speech.toggleSpeak(item.source, tag: "vocab:\(item.id)")
                }
                CheckmarkIconButton(
                    systemName: "doc.on.doc",
                    help: "拷贝首选释义"
                ) {
                    let text = item.target ?? item.contextMeaning ?? item.source
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                if !state.effectiveDefaultWikiRoot.isEmpty {
                    CheckmarkIconButton(
                        systemName: state.capturedWikiKeys.contains(captureKey) ? "checkmark" : "bookmark.fill",
                        help: "一键记入默认 llm-wiki",
                        enabled: !state.isCapturingWiki,
                        active: state.capturedWikiKeys.contains(captureKey)
                    ) {
                        state.captureToWiki(term: item.source, content: captureBody, feedbackKey: captureKey)
                    }
                }
            }

            if let target = item.target, !target.isEmpty {
                Text(target)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }

            if let ctx = item.contextMeaning, !ctx.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Text("语境")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    Text(ctx)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let posList = item.pos, !posList.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(posList, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let ex = item.example, !ex.isEmpty {
                Divider().opacity(0.2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ex)
                        .font(.system(size: 11.5).italic())
                        .foregroundStyle(.primary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                    if let exTr = item.exampleTranslation, !exTr.isEmpty {
                        Text(exTr)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
    }
}

// MARK: - Bidirectional Highlighted Text View (AppKit-backed for exact word hover + selection)

struct HighlightedTextView: View {
    enum FieldRole {
        case source
        case target
    }

    var text: String
    var role: FieldRole
    var font: NSFont
    var textColor: NSColor
    var vocab: [VocabItem]
    @Binding var activeVocabID: String?
    var state: AppState
    var onSingleClick: (() -> Void)? = nil

    @State private var measuredHeight: CGFloat = 0

    private static func estimateHeight(text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let minH = ceil(font.pointSize + 5)
        guard !text.isEmpty, width > 20 else { return max(18, minH) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraph]
        )
        return max(18, ceil(max(rect.height + 2, minH)))
    }

    var body: some View {
        let fallbackWidth = LiuliTheme.panelWidth - LiuliTheme.panelPadding * 2
        let height = measuredHeight > 0
            ? max(18, measuredHeight)
            : Self.estimateHeight(text: text, font: font, width: fallbackWidth)
        HighlightedNSTextRepresentable(
            text: text,
            role: role,
            font: font,
            textColor: textColor,
            vocab: vocab,
            activeVocabID: $activeVocabID,
            measuredHeight: $measuredHeight,
            state: state,
            onSingleClick: onSingleClick
        )
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
    }
}

private struct HighlightedNSTextRepresentable: NSViewRepresentable {
    var text: String
    var role: HighlightedTextView.FieldRole
    var font: NSFont
    var textColor: NSColor
    var vocab: [VocabItem]
    @Binding var activeVocabID: String?
    @Binding var measuredHeight: CGFloat
    var state: AppState
    var onSingleClick: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> HoverableTextView {
        let tv = HoverableTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.focusRingType = .none
        tv.coordinator = context.coordinator
        context.coordinator.textView = tv
        return tv
    }

    func updateNSView(_ tv: HoverableTextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.applyContent(to: tv)
    }

    static func dismantleNSView(_ tv: HoverableTextView, coordinator: Coordinator) {
        coordinator.dismissImmediately()
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: HighlightedNSTextRepresentable
        weak var textView: HoverableTextView?
        private var matchedRanges: [(NSRange, VocabItem)] = []
        private var lastSignature = ""
        private var closeTimer: Task<Void, Never>?

        init(parent: HighlightedNSTextRepresentable) {
            self.parent = parent
        }

        func applyContent(to tv: HoverableTextView) {
            let sig = "\(parent.text)|\(parent.font.pointSize)|\(parent.vocab.map(\.id).joined(separator: ","))|\(parent.activeVocabID ?? "")|\(tv.effectiveAppearance.name.rawValue)"
            if sig != lastSignature {
                lastSignature = sig
                rebuildAttributedString(on: tv)
            }
            recalcHeight(on: tv)
        }

        func recalcHeight(on tv: HoverableTextView) {
            guard let container = tv.textContainer, let layout = tv.layoutManager else { return }
            let width = tv.bounds.width
            if width > 10 {
                container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            }
            layout.ensureLayout(for: container)
            let rect = layout.usedRect(for: container)
            let next = ceil(max(rect.height + 2, parent.font.pointSize + 5))
            if abs(next - parent.measuredHeight) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = next
                }
            }
        }

        private func rebuildAttributedString(on tv: HoverableTextView) {
            let baseParagraph = NSMutableParagraphStyle()
            baseParagraph.lineSpacing = 3
            let attr = NSMutableAttributedString(
                string: parent.text,
                attributes: [
                    .font: parent.font,
                    .foregroundColor: parent.textColor,
                    .paragraphStyle: baseParagraph,
                ]
            )

            var ranges: [(NSRange, VocabItem)] = []
            let nsString = parent.text as NSString
            let fullLen = nsString.length

            if fullLen > 0 && !parent.vocab.isEmpty {
                // Match longer terms first so multi-word phrases win over single words
                let sorted = parent.vocab.sorted {
                    termFor($0).count > termFor($1).count
                }
                var occupied = IndexSet()
                for item in sorted {
                    let needle = termFor(item).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !needle.isEmpty else { continue }
                    var searchRange = NSRange(location: 0, length: fullLen)
                    while searchRange.location < fullLen {
                        let found = nsString.range(
                            of: needle,
                            options: [.caseInsensitive, .diacriticInsensitive],
                            range: searchRange
                        )
                        guard found.location != NSNotFound, found.length > 0 else { break }
                        let nextStart = found.location + found.length
                        searchRange = NSRange(location: nextStart, length: max(0, fullLen - nextStart))

                        if !Self.respectsWordBoundary(in: nsString, range: found) {
                            continue
                        }
                        let idxRange = found.location ..< (found.location + found.length)
                        if occupied.intersects(integersIn: idxRange) { continue }
                        occupied.insert(integersIn: idxRange)
                        ranges.append((found, item))

                        let isActive = parent.activeVocabID == item.id
                        let underlineStyle = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
                        attr.addAttributes([
                            .underlineStyle: underlineStyle,
                            .underlineColor: isActive ? NSColor.controlAccentColor : NSColor.controlAccentColor.withAlphaComponent(0.65),
                            .backgroundColor: isActive
                                ? NSColor.controlAccentColor.withAlphaComponent(0.16)
                                : NSColor.controlAccentColor.withAlphaComponent(0.06),
                        ], range: found)
                    }
                }
            }

            matchedRanges = ranges
            let selected = tv.selectedRange()
            tv.textStorage?.setAttributedString(attr)
            if selected.location + selected.length <= attr.length, selected.length > 0 {
                tv.setSelectedRange(selected)
            }
        }

        private func termFor(_ item: VocabItem) -> String {
            switch parent.role {
            case .source:
                return item.source
            case .target:
                return (item.target?.isEmpty == false ? item.target! : item.source)
            }
        }

        private static func respectsWordBoundary(in str: NSString, range: NSRange) -> Bool {
            guard range.length > 0 else { return false }
            let first = str.character(at: range.location)
            let last = str.character(at: range.location + range.length - 1)
            let isASCIIWord = { (ch: unichar) -> Bool in
                (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || (ch >= 48 && ch <= 57)
            }
            if isASCIIWord(first), range.location > 0, isASCIIWord(str.character(at: range.location - 1)) {
                return false
            }
            let after = range.location + range.length
            if isASCIIWord(last), after < str.length, isASCIIWord(str.character(at: after)) {
                return false
            }
            return true
        }

        func handleHover(at point: NSPoint, in tv: HoverableTextView) {
            guard !matchedRanges.isEmpty,
                  let win = tv.window,
                  let container = tv.textContainer,
                  let layout = tv.layoutManager
            else {
                scheduleDismiss()
                return
            }
            let origin = tv.textContainerOrigin
            let containerPoint = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
            var fraction: CGFloat = 0
            let glyphIdx = layout.glyphIndex(for: containerPoint, in: container, fractionOfDistanceThroughGlyph: &fraction)
            let glyphRect = layout.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: container)
            guard glyphRect.insetBy(dx: -4, dy: -4).contains(containerPoint) else {
                scheduleDismiss()
                return
            }
            let charIdx = layout.characterIndexForGlyph(at: glyphIdx)
            guard let hit = matchedRanges.first(where: { NSLocationInRange(charIdx, $0.0) }) else {
                scheduleDismiss()
                return
            }

            let glyphRange = layout.glyphRange(forCharacterRange: hit.0, actualCharacterRange: nil)
            var chosenContainerRect: NSRect?
            var firstFragmentRect: NSRect?
            layout.enumerateEnclosingRects(
                forGlyphRange: glyphRange,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { fragRect, stop in
                if firstFragmentRect == nil {
                    firstFragmentRect = fragRect
                }
                if fragRect.insetBy(dx: -6, dy: -6).contains(containerPoint) {
                    chosenContainerRect = fragRect
                    stop.pointee = true
                }
            }
            let rawContainerRect = chosenContainerRect
                ?? firstFragmentRect
                ?? layout.boundingRect(forGlyphRange: glyphRange, in: container)
            let anchorInTV = rawContainerRect.offsetBy(dx: origin.x, dy: origin.y)
            guard anchorInTV.intersects(tv.visibleRect) else {
                scheduleDismiss()
                return
            }

            let rectInWindow = tv.convert(anchorInTV, to: nil)
            let wordScreenRect = win.convertToScreen(rectInWindow)

            closeTimer?.cancel()
            closeTimer = nil
            if parent.activeVocabID != hit.1.id {
                parent.activeVocabID = hit.1.id
            }
            showVocabCard(for: hit.1, wordScreenRect: wordScreenRect)
        }

        func dismissImmediately() {
            closeTimer?.cancel()
            closeTimer = nil
            if let active = VocabFloatingCardController.shared.currentVocabID,
               matchedRanges.contains(where: { $0.1.id == active })
            {
                VocabFloatingCardController.shared.dismiss()
            }
        }

        func scheduleDismiss() {
            closeTimer?.cancel()
            closeTimer = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                if VocabFloatingCardController.shared.isMouseNearOrInsideCard() {
                    return
                }
                VocabFloatingCardController.shared.dismiss()
                if self.parent.activeVocabID != nil {
                    self.parent.activeVocabID = nil
                }
            }
        }

        func handleSingleClick() {
            guard let onSingleClick = parent.onSingleClick else { return }
            closeTimer?.cancel()
            closeTimer = nil
            VocabFloatingCardController.shared.dismiss()
            if parent.activeVocabID != nil {
                parent.activeVocabID = nil
            }
            onSingleClick()
        }

        private func showVocabCard(for item: VocabItem, wordScreenRect: NSRect) {
            if VocabFloatingCardController.shared.currentVocabID == item.id,
               VocabFloatingCardController.shared.isShown
            {
                return
            }
            VocabFloatingCardController.shared.show(
                item: item,
                state: parent.state,
                wordScreenRect: wordScreenRect,
                onPointerEnter: { [weak self] in
                    self?.closeTimer?.cancel()
                },
                onPointerExit: { [weak self] in
                    self?.scheduleDismiss()
                }
            )
        }
    }
}

private final class HoverableTextView: NSTextView {
    weak var coordinator: HighlightedNSTextRepresentable.Coordinator?
    private var tracking: NSTrackingArea?
    private nonisolated(unsafe) var scrollObserver: NSObjectProtocol?

    deinit {
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
        if window == nil {
            coordinator?.dismissImmediately()
        } else if let clipView = enclosingScrollView?.contentView {
            clipView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.coordinator?.dismissImmediately()
                }
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        coordinator?.recalcHeight(on: self)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let local = convert(event.locationInWindow, from: nil)
        coordinator?.handleHover(at: local, in: self)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        coordinator?.scheduleDismiss()
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if event.clickCount == 1, selectedRange().length == 0 {
            coordinator?.handleSingleClick()
        }
    }
}

// MARK: - Lightweight Markdown + Code Copy + LaTeX Follow-Up Renderer

struct RichMarkdownView: View {
    var raw: String
    var scale: PanelFontScale

    private enum Block: Identifiable {
        case paragraph(Int, String)
        case listItem(Int, String, String)
        case codeBlock(Int, String, String)
        case mathBlock(Int, String)

        var id: Int {
            switch self {
            case .paragraph(let i, _),
                 .listItem(let i, _, _),
                 .codeBlock(let i, _, _),
                 .mathBlock(let i, _):
                return i
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.parseBlocks(raw)) { block in
                switch block {
                case .paragraph(_, let text):
                    inlineRichText(text)
                case .listItem(_, let bullet, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(bullet)
                            .font(LiuliTheme.bodyFont(scale: scale).weight(.semibold))
                            .foregroundStyle(.secondary)
                        inlineRichText(text)
                    }
                case .codeBlock(_, let lang, let code):
                    CodeBlockCard(language: lang, code: code, scale: scale)
                case .mathBlock(_, let latex):
                    LatexPreview(latex: latex)
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
            }
        }
    }

    @ViewBuilder
    private func inlineRichText(_ text: String) -> some View {
        let segments = Self.tokenizeInline(text)
        let hasMath = segments.contains {
            if case .math = $0 { return true }
            return false
        }
        if !hasMath {
            Text(Self.inlineAttributed(text))
                .font(LiuliTheme.bodyFont(scale: scale))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Self.composedInlineText(segments: segments, fontSize: 13 + scale.delta)
                .font(LiuliTheme.bodyFont(scale: scale))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    enum InlineSegment: Equatable {
        case markdown(String)
        case math(String, display: Bool)
    }

    private static let inlineMathRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(`[^`\n]+`|\$\$[^\n]+?\$\$|\\\[[^\n]+?\\\]|\\\([^\n]+?\\\)|\$(?!\s)(?:[^$`\n]+?)(?<!\s)\$(?!\d))"#,
        options: []
    )

    static func tokenizeInline(_ text: String) -> [InlineSegment] {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\["),
              let regex = inlineMathRegex
        else {
            return [.markdown(text)]
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [.markdown(text)] }

        var segments: [InlineSegment] = []
        var cursor = 0
        func appendMarkdown(_ str: String) {
            guard !str.isEmpty else { return }
            if case .markdown(let prev)? = segments.last {
                segments[segments.count - 1] = .markdown(prev + str)
            } else {
                segments.append(.markdown(str))
            }
        }

        for m in matches {
            let r = m.range
            if r.location > cursor {
                appendMarkdown(ns.substring(with: NSRange(location: cursor, length: r.location - cursor)))
            }
            let token = ns.substring(with: r)
            if token.hasPrefix("`") {
                appendMarkdown(token)
            } else if (token.hasPrefix("$$") && token.hasSuffix("$$")) || (token.hasPrefix("\\[") && token.hasSuffix("\\]")) {
                let inner = String(token.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                if inner.isEmpty { appendMarkdown(token) } else { segments.append(.math(inner, display: true)) }
            } else if token.hasPrefix("\\(") && token.hasSuffix("\\)") {
                let inner = String(token.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                if inner.isEmpty { appendMarkdown(token) } else { segments.append(.math(inner, display: false)) }
            } else if token.hasPrefix("$") && token.hasSuffix("$") {
                let inner = String(token.dropFirst(1).dropLast(1)).trimmingCharacters(in: .whitespaces)
                if inner.isEmpty { appendMarkdown(token) } else { segments.append(.math(inner, display: false)) }
            } else {
                appendMarkdown(token)
            }
            cursor = r.location + r.length
        }
        if cursor < ns.length {
            appendMarkdown(ns.substring(from: cursor))
        }
        return segments
    }

    @MainActor
    private static func composedInlineText(segments: [InlineSegment], fontSize: CGFloat) -> Text {
        var acc = Text("")
        for seg in segments {
            switch seg {
            case .markdown(let md):
                acc = acc + Text(inlineAttributed(md))
            case .math(let formula, let display):
                if let rendered = InlineMathRenderer.render(latex: formula, fontSize: fontSize + 0.5, display: display) {
                    acc = acc + Text(Image(nsImage: rendered.image)).baselineOffset(rendered.baselineOffset)
                } else {
                    acc = acc + Text(display ? "$$\(formula)$$" : "$\(formula)$")
                }
            }
        }
        return acc
    }

    private static func inlineAttributed(_ text: String) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return parsed
        }
        return AttributedString(text)
    }

    private static func parseBlocks(_ raw: String) -> [Block] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [Block] = []
        var nextID = 0
        var i = 0
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphBuffer.removeAll()
            if !joined.isEmpty {
                blocks.append(.paragraph(nextID, joined))
                nextID += 1
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block ```
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.codeBlock(nextID, lang, codeLines.joined(separator: "\n")))
                nextID += 1
                continue
            }

            // Display math block $$...$$ or \[...\]
            if (trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4)
                || (trimmed.hasPrefix("\\[") && trimmed.hasSuffix("\\]") && trimmed.count > 4)
            {
                flushParagraph()
                let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty {
                    blocks.append(.mathBlock(nextID, inner))
                    nextID += 1
                }
                i += 1
                continue
            }
            if trimmed == "$$" || trimmed == "\\[" {
                flushParagraph()
                let endToken = trimmed == "$$" ? "$$" : "\\]"
                var mathLines: [String] = []
                i += 1
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != endToken {
                    mathLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                let inner = mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty {
                    blocks.append(.mathBlock(nextID, inner))
                    nextID += 1
                }
                continue
            }

            // Unordered list
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                let content = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                blocks.append(.listItem(nextID, "•", content))
                nextID += 1
                i += 1
                continue
            }

            // Ordered list
            if let dotRange = trimmed.range(of: "^\\d+\\.\\s+", options: .regularExpression) {
                flushParagraph()
                let num = String(trimmed[..<dotRange.upperBound]).trimmingCharacters(in: .whitespaces)
                let content = String(trimmed[dotRange.upperBound...])
                blocks.append(.listItem(nextID, num, content))
                nextID += 1
                i += 1
                continue
            }

            // Strip accidental markdown heading `# `
            if let headRange = trimmed.range(of: "^#{1,4}\\s+", options: .regularExpression) {
                flushParagraph()
                let title = String(trimmed[headRange.upperBound...])
                blocks.append(.paragraph(nextID, "**\(title)**"))
                nextID += 1
                i += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
            } else {
                paragraphBuffer.append(line)
            }
            i += 1
        }
        flushParagraph()
        return blocks
    }
}

private struct CodeBlockCard: View {
    var language: String
    var code: String
    var scale: PanelFontScale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10, weight: .medium).monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                CheckmarkIconButton(systemName: "doc.on.doc", help: "拷贝代码") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 11.5 + scale.delta * 0.75).monospaced())
                    .foregroundStyle(.primary.opacity(0.92))
                    .textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }
}

@MainActor
enum InlineMathRenderer {
    private static var cache: [String: (NSImage, CGFloat)] = [:]

    static func render(latex: String, fontSize: CGFloat, display: Bool = false) -> (image: NSImage, baselineOffset: CGFloat)? {
        let clean = LatexSanitize.forPreview(latex)
        guard !clean.isEmpty else { return nil }
        let key = "\(display ? "D" : "T"):\(fontSize):\(clean)"
        if let hit = cache[key] { return hit }

        let label = MTMathUILabel()
        label.labelMode = display ? .display : .text
        label.fontSize = fontSize
        label.textColor = .black
        label.displayErrorInline = false
        label.contentInsets = MTEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
        label.latex = clean
        guard label.error == nil else { return nil }
        let rawSize = label.fittingSize
        let width = ceil(rawSize.width)
        let height = ceil(rawSize.height)
        guard width > 1, height > 1 else { return nil }

        let size = NSSize(width: width, height: height)
        label.frame = NSRect(origin: .zero, size: size)
        label.wantsLayer = true
        label.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(2, Int(width * scale)),
            pixelsHigh: max(2, Int(height * scale)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            label.displayIgnoringOpacity(label.bounds, in: ctx)
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = true

        let descent = max(0, (height - fontSize * 0.82) * 0.38)
        let offset = -descent
        if cache.count > 128 { cache.removeAll(keepingCapacity: true) }
        cache[key] = (image, offset)
        return (image, offset)
    }
}
