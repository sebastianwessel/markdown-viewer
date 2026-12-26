import AppKit
import Observation
import ReaderRendering
import SwiftUI

/// The canvas owns navigation only. Panning or enlarging a page never selects
/// it for sharing and never changes the source snapshot.
@MainActor
@Observable
final class EvidenceLens {
    @ObservationIgnored weak var viewport: EvidenceViewport?
    @ObservationIgnored private var prepared: EvidencePapers?
    var activeID = 0
    var inspection: (board: UUID, id: Int)?

    // Stepping between marks should not parse every paper on the board again.
    func papers(source: RelatedPassage, related: [RelatedPassage], focus: NSRange?, revision: String?) -> EvidencePapers
    {
        if let prepared, prepared.focus == focus, prepared.revision == revision,
            prepared.items.count == related.count + 1,
            zip(prepared.items, [source] + related).allSatisfy({ old, new in
                old.sameSource(as: new) && old.quote.utf8.elementsEqual(new.quote.utf8)
                    && old.sourceLine == new.sourceLine && old.heading == new.heading && old.metadata == new.metadata
            })
        {
            return prepared
        }
        let pages = EvidencePapers(source: source, related: related, focus: focus, revision: revision)
        prepared = pages
        return pages
    }
}

/// The clip view can be larger than its document. Keep the outermost papers
/// reachable even after a long drag into the margin around a fitted board.
private final class EvidenceClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var result = super.constrainBoundsRect(proposedBounds)
        guard let frame = documentView?.frame else { return result }
        let papers = (enclosingScrollView as? EvidenceViewport)?.pageFrames.values.reduce(CGRect.null) {
            $0.union($1)
        }
        let area = papers.flatMap { $0.isEmpty ? nil : $0 } ?? frame
        result.origin.x = max(area.minX, min(area.maxX, proposedBounds.midX)) - result.width / 2
        result.origin.y = max(area.minY, min(area.maxY, proposedBounds.midY)) - result.height / 2
        return result
    }
}

final class EvidenceViewport: NSScrollView {
    fileprivate var boardAppearance: ColorScheme?
    var pageFrames = [Int: CGRect]() { didSet { invalidateTargets() } }
    var linkFrames = [Int: CGRect]() { didSet { invalidateTargets() } }
    var readFrames = [Int: CGRect]() { didSet { invalidateTargets() } }
    var markFrames = [Int: CGRect]()
    var read: (Int) -> Void = { _ in }
    var select: (Int) -> Void = { _ in }
    var open: (Int) -> Void = { _ in }
    private(set) var activeID = 0
    private enum Target: Equatable {
        case open(Int)
        case read(Int)
        case focus(Int)
    }
    private var press: (origin: NSPoint, target: Target?)?
    private var interaction: PointerInteraction?
    private var dragOrigin: NSPoint?
    private var previousSize = NSSize.zero
    private enum Framing {
        case fit
        case passage(Int)
        case manual(CGPoint)
    }
    private var framing = Framing.fit
    private var midpoint: CGPoint {
        CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = EvidenceClip()
        drawsBackground = false
        contentView.drawsBackground = false
        allowsMagnification = true
        minMagnification = 0.01
        maxMagnification = 4
        focusRingType = .exterior
        setAccessibilityHelp(evidenceString("controls"))
        toolTip = evidenceString("controls")
    }

    required init?(coder: NSCoder) { nil }

    func describe(_ id: Int, count: Int, value: String, valid: Bool) {
        let changed = activeID != id
        activeID = id
        setAccessibilityLabel(evidenceString(count > 1 ? "compare" : "context"))
        setAccessibilityValue(value)
        func action(_ key: String, _ perform: @escaping (EvidenceViewport) -> Void) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: evidenceString(key)) { [weak self] in
                guard let self, window != nil, showingPapers, activeID == id else { return false }
                perform(self)
                return true
            }
        }
        var actions = [NSAccessibilityCustomAction]()
        if id > 0 { actions.append(action("previous") { $0.select(id - 1) }) }
        if id + 1 < count { actions.append(action("next") { $0.select(id + 1) }) }
        if valid { actions.append(action("read") { $0.read(id) }) }
        setAccessibilityCustomActions(actions)
        if changed { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    private var showingPapers: Bool { documentView?.isHiddenOrHasHiddenAncestor == false }
    override var acceptsFirstResponder: Bool { showingPapers }
    override var canBecomeKeyView: Bool { showingPapers }
    // NSScrollView normally redirects focus to its document. Here the desk
    // owns pan and zoom, while the hosted paper controls retain their Tab stops.
    override func becomeFirstResponder() -> Bool { showingPapers }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }

    // Route the entire desk through one responder. After Fit, both the clip
    // view's blank margins and the paper itself are valid drag origins.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), showingPapers else { return nil }
        return hit == contentView || hit.isDescendant(of: contentView) ? self : hit
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func invalidateTargets() {
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let board = documentView, showingPapers else { return }
        if dragOrigin != nil {
            addCursorRect(visibleRect, cursor: .closedHand)
            return
        }
        addCursorRect(visibleRect, cursor: .openHand)
        func add(_ frame: NSRect, cursor: NSCursor) {
            let rect = convert(frame, from: board).intersection(visibleRect)
            if !rect.isEmpty { addCursorRect(rect, cursor: cursor) }
        }
        for rect in pageFrames.values { add(rect, cursor: .zoomIn) }
        for (id, rect) in linkFrames { add(target(rect, on: id), cursor: .pointingHand) }
        for (id, rect) in readFrames { add(target(rect, on: id), cursor: .pointingHand) }
    }

    // Use the surrounding whitespace for short controls when the desk is
    // reduced. The header and Read actions must never claim another passage.
    func target(_ rect: CGRect, on id: Int) -> CGRect {
        guard let page = pageFrames[id] else { return rect }
        let gap = max(0, ReaderChrome.actionSize / magnification - rect.height) / 2
        return rect.insetBy(dx: 0, dy: -min(12, gap)).intersection(page)
    }

    // A scroll or keyboard command can move another passage under a stationary
    // pointer. Match the actual control at both ends of a click.
    private func target(at location: NSPoint) -> Target? {
        guard let board = documentView, showingPapers, visibleRect.contains(convert(location, from: nil)) else {
            return nil
        }
        let point = board.convert(location, from: nil)
        guard let id = pageFrames.first(where: { $0.value.contains(point) })?.key else { return nil }
        if let link = linkFrames[id], target(link, on: id).contains(point) { return .open(id) }
        if let button = readFrames[id], target(button, on: id).contains(point) { return .read(id) }
        return .focus(id)
    }

    override func mouseDown(with event: NSEvent) {
        finishDrag()
        guard let window, showingPapers else { return }
        window.makeFirstResponder(self)
        press = (event.locationInWindow, target(at: event.locationInWindow))
        interaction = PointerInteraction(in: window) { [weak self] in self?.finishDrag() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press = press?.origin, showingPapers else { return }
        let point = event.locationInWindow
        if dragOrigin == nil {
            guard hypot(press.x - point.x, press.y - point.y) >= 3 else { return }
            dragOrigin = contentView.bounds.origin
            NSCursor.closedHand.push()
        }
        guard let dragOrigin else { return }
        let now = contentView.bounds.origin
        pan(
            by: CGSize(
                width: dragOrigin.x - now.x + (press.x - point.x) / magnification,
                height: dragOrigin.y - now.y + (point.y - press.y) / magnification))
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = dragOrigin == nil ? press?.target : nil
        finishDrag()
        guard let pressed, pressed == target(at: event.locationInWindow) else { return }
        switch pressed {
        case .open(let id): open(id)
        case .read(let id): read(id)
        case .focus(let id): select(id)
        }
    }

    private func finishDrag() {
        interaction = nil
        press = nil
        guard dragOrigin != nil else { return }
        dragOrigin = nil
        NSCursor.pop()
        invalidateTargets()
    }

    func setReading(_ reading: Bool) {
        guard let board = documentView, board.isHidden != reading else { return }
        finishDrag()
        board.isHidden = reading
        // The viewport owns the hand and magnifier cursor rectangles. Hiding
        // its document alone does not retire them from the window.
        invalidateTargets()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        finishDrag()
        super.viewWillMove(toWindow: newWindow)
    }

    override func keyDown(with event: NSEvent) {
        guard showingPapers, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.keyDown(with: event)
        }
        let step = 32 / magnification
        switch event.keyCode {
        case 123: pan(by: CGSize(width: -step, height: 0))
        case 124: pan(by: CGSize(width: step, height: 0))
        case 125: pan(by: CGSize(width: 0, height: step))
        case 126: pan(by: CGSize(width: 0, height: -step))
        case 36, 76:
            if !event.isARepeat, readFrames[activeID] != nil { read(activeID) }
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom(by: 1.25)
            case "-": zoom(by: 0.8)
            case "0": fit()
            default: super.keyDown(with: event)
            }
        }
    }

    override func layout() {
        super.layout()
        guard bounds.size != previousSize, bounds.width > 0, bounds.height > 0 else { return }
        previousSize = bounds.size
        switch framing {
        case .fit: fit()
        case .passage(let id): focus(id)
        case .manual(let point): center(point, at: magnification)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        framing = .manual(midpoint)
        invalidateTargets()
    }

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        framing = .manual(midpoint)
        invalidateTargets()
    }

    func fit() {
        guard let size = documentView?.frame.size, size.width > 0, size.height > 0,
            bounds.width > 0, bounds.height > 0
        else { return }
        framing = .fit
        let ratio = min(bounds.width / size.width, bounds.height / size.height)
        minMagnification = min(ratio, 0.25)
        center(CGPoint(x: size.width / 2, y: size.height / 2), at: min(ratio, 1))
    }

    func focus(_ id: Int) {
        guard let page = pageFrames[id], !page.isEmpty else { return }
        framing = .passage(id)
        let ratio = min(bounds.width / (page.width + 48), bounds.height / (page.height + 48))
        let scale = max(ratio, min(1, bounds.width / (page.width + 48)))
        let mark = markFrames[id] ?? page
        let y = page.height * scale <= bounds.height ? page.midY : mark.midY
        center(CGPoint(x: page.midX, y: y), at: scale)
    }

    func zoom(by factor: CGFloat) {
        guard factor.isFinite && factor > 0 else { return }
        center(midpoint, at: magnification * factor)
        framing = .manual(midpoint)
    }

    private func center(_ point: CGPoint, at scale: CGFloat) {
        magnification = max(minMagnification, min(maxMagnification, scale))
        let size = contentView.bounds.size
        contentView.scroll(to: NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2))
        reflectScrolledClipView(contentView)
        invalidateTargets()
    }

    func pan(by delta: CGSize) {
        let start = contentView.bounds.origin
        contentView.scroll(to: NSPoint(x: start.x + delta.width, y: start.y + delta.height))
        reflectScrolledClipView(contentView)
        framing = .manual(midpoint)
        invalidateTargets()
    }
}

struct EvidenceCanvas<Content: View>: NSViewRepresentable {
    let lens: EvidenceLens
    let reading: Bool
    let activeID: Int
    let count: Int
    let value: String
    let valid: Bool
    let select: (Int) -> Void
    let open: (Int) -> Void
    let read: (Int) -> Void
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> EvidenceViewport {
        let viewport = EvidenceViewport(frame: .zero)
        lens.viewport = viewport
        viewport.select = select
        viewport.open = open
        viewport.read = read
        viewport.boardAppearance = context.environment.colorScheme
        let board = NSHostingView(rootView: content())
        let size = board.fittingSize
        board.sizingOptions = []
        board.setFrameSize(size)
        viewport.documentView = board
        return viewport
    }

    // Keep the viewport, keyboard focus and magnification on appearance
    // changes. Only recolour the hosted papers, never rebuild for a zoom.
    func updateNSView(_ view: EvidenceViewport, context: Context) {
        if view.boardAppearance != context.environment.colorScheme,
            let board = view.documentView as? NSHostingView<Content>
        {
            view.boardAppearance = context.environment.colorScheme
            board.rootView = content()
        }
        // The separate hosting view has its own focus and accessibility tree.
        // Opacity alone leaves its links reachable behind the document.
        let returning = view.documentView?.isHidden == true && !reading
        view.setReading(reading)
        view.describe(activeID, count: count, value: value, valid: valid)
        if returning { view.window?.makeFirstResponder(view) }
    }
}

struct EvidenceDesk: View {
    let dark: Bool
    var body: some View {
        Canvas { context, size in
            let dot = dark ? Color.white.opacity(0.13) : Color.black.opacity(0.11)
            var grid = Path()
            for y in stride(from: 9.0, to: size.height, by: 18) {
                for x in stride(from: 9.0, to: size.width, by: 18) {
                    grid.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.fill(grid, with: .color(dot))
        }
        .background(dark ? Color(white: 0.13) : Color(red: 0.922, green: 0.925, blue: 0.93))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The fold and cast shadows belong to paper, leaving glass for controls.
struct EvidencePaper: View {
    let dark: Bool
    var body: some View {
        Canvas { context, size in
            let edge = size.width
            let fold = min(24, edge * 0.19)
            var page = Path()
            page.move(to: .zero)
            page.addLine(to: CGPoint(x: edge - fold, y: 0))
            page.addLine(to: CGPoint(x: edge, y: fold))
            page.addLine(to: CGPoint(x: edge, y: size.height))
            page.addLine(to: CGPoint(x: 0, y: size.height))
            page.closeSubpath()
            context.fill(
                page,
                with: .linearGradient(
                    Gradient(
                        colors: dark
                            ? [Color(white: 0.235), Color(white: 0.18)]
                            : [.white, Color(red: 1, green: 0.996, blue: 0.975)]),
                    startPoint: .zero, endPoint: CGPoint(x: edge, y: size.height)))
            context.stroke(page, with: .color(dark ? .white.opacity(0.2) : .black.opacity(0.16)), lineWidth: 1)
            var corner = Path()
            corner.move(to: CGPoint(x: edge - fold, y: 0))
            corner.addLine(to: CGPoint(x: edge - fold, y: fold))
            corner.addLine(to: CGPoint(x: edge, y: fold))
            corner.closeSubpath()
            context.addFilter(.shadow(color: .black.opacity(0.17), radius: 3, x: -1, y: 2))
            context.fill(
                corner,
                with: .linearGradient(
                    Gradient(
                        colors: dark
                            ? [Color(white: 0.31), Color(white: 0.45)] : [Color(white: 0.84), Color(white: 0.98)]),
                    startPoint: CGPoint(x: edge - fold, y: fold), endPoint: CGPoint(x: edge, y: 0)))
        }
        .shadow(color: .black.opacity(0.12), radius: 2, y: 2)
        .shadow(color: .black.opacity(0.12), radius: 10, y: 7)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A miniature of the same desk for chat and review cards. These strokes
/// are a document icon, not a second Markdown renderer or source of text.
struct EvidenceThumbnail: View {
    let paired: Bool
    let definition: Bool
    @Environment(\.colorScheme) private var appearance

    private var ink: Color { appearance == .dark ? .white : .black }

    var body: some View {
        HStack(spacing: 3) {
            paper
            if paired {
                Image(systemName: definition ? "arrow.backward" : "arrow.left.and.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ink.opacity(0.7))
                paper
            }
        }
        .accessibilityHidden(true)
    }

    private var paper: some View {
        VStack(alignment: .leading, spacing: 3) {
            Capsule().fill(ink.opacity(0.76)).frame(width: 8, height: 2)
            Capsule().fill(ink.opacity(0.49)).frame(width: 14, height: 1)
            Rectangle().fill(.yellow).frame(width: 13, height: 3)
            Capsule().fill(ink.opacity(0.49)).frame(width: 10, height: 1)
        }
        .frame(width: 22, height: 29)
        .background(EvidencePaper(dark: appearance == .dark))
    }
}

/// Read the admitted source without creating a reader session, resolving links
/// or loading media. Source styling preserves offsets even across Markdown syntax.
struct EvidenceDocumentView: NSViewRepresentable {
    let document: EvidencePapers.Document
    let size: ReaderTextSize
    let back: () -> Void
    let move: (Int) -> Void

    @MainActor final class Coordinator {
        var style: MarkdownWritingStyle?
        var current: EvidencePapers.Document?
        var size: ReaderTextSize?
        var distinguishesMarks = false
    }

    /// Once the reader selects text, AppKit handles navigation before the
    /// surrounding SwiftUI controls. Keep the same commands in that responder.
    private final class DocumentText: NSTextView {
        var back: (() -> Void)?
        var move: ((Int) -> Void)?

        override func keyDown(with event: NSEvent) {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags.isEmpty, event.keyCode == 53, !hasMarkedText(), let back {
                if !event.isARepeat { back() }
            } else if flags == [.command, .option], [125, 126].contains(event.keyCode), let move {
                move(event.keyCode == 125 ? 1 : -1)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let text = DocumentText(frame: .zero)
        text.identifier = .init("EvidenceDocument")
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isAutomaticLinkDetectionEnabled = false
        text.textContainerInset = NSSize(width: 14, height: 12)
        text.usesFindBar = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = .width
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? DocumentText, let storage = text.textStorage else { return }
        let state = context.coordinator
        text.back = back
        text.move = move
        let entering = state.current == nil
        let changed =
            state.current?.url != document.url || state.size != size
            || state.current?.text.utf8.elementsEqual(document.text.utf8) != true
        let moved = changed || state.current?.active != document.active || state.current?.marks != document.marks
        let distinguish =
            context.environment.accessibilityDifferentiateWithoutColor
            || context.environment.colorSchemeContrast == .increased
        guard moved || state.distinguishesMarks != distinguish else { return }
        if changed {
            text.string = document.text
            state.style = nil
            if !ReaderMedia.isMermaidFile(document.url), storage.length <= MarkdownWritingStyle.liveCharacterLimit {
                state.style = MarkdownWritingStyle()
            } else {
                let font = NSFont.monospacedSystemFont(ofSize: CGFloat(size.rawValue) * 0.85, weight: .regular)
                storage.setAttributes(
                    [.font: font, .foregroundColor: NSColor.labelColor], range: NSRange(0..<storage.length))
            }
        }
        // Keep the exact source offsets, with the same typography as Live editing.
        // No navigation, URL loading, or rendered HTML is enabled in the preview.
        if moved { state.style?.apply(to: text, selection: document.active, live: true, textSize: size) }
        state.current = document
        state.size = size
        state.distinguishesMarks = distinguish
        guard let layout = text.layoutManager else { return }
        let whole = NSRange(location: 0, length: storage.length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
        layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: whole)
        for mark in document.marks {
            layout.addTemporaryAttribute(
                .backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.35),
                forCharacterRange: mark)
            if distinguish {
                layout.addTemporaryAttribute(
                    .underlineStyle, value: NSUnderlineStyle.single.rawValue,
                    forCharacterRange: mark)
            }
        }
        layout.addTemporaryAttributes(
            [
                .backgroundColor: NSColor.systemOrange.withAlphaComponent(0.48),
                .underlineStyle: distinguish ? NSUnderlineStyle.double.rawValue : NSUnderlineStyle.single.rawValue,
            ], forCharacterRange: document.active)
        // A contrast change should never take the user back to an old mark.
        guard moved else { return }
        let active = document.active
        let name = document.url.lastPathComponent
        if document.marks.count > 1, let index = document.marks.firstIndex(of: active) {
            let position = String.localizedStringWithFormat(evidenceString("position"), index + 1, document.marks.count)
            text.setAccessibilityLabel(name + " · " + position)
        } else {
            text.setAccessibilityLabel(name)
        }
        text.setSelectedRange(NSRange(location: active.location, length: 0))
        DispatchQueue.main.async { [weak text, weak state] in
            guard let text, state?.current?.active == active, let window = text.window else { return }
            if entering { window.makeFirstResponder(text) }
            text.scrollRangeToVisible(active)
            text.centerSelectionInVisibleArea(nil)
        }
    }
}
