import AppKit
import ReaderRendering
import SwiftUI

/// The canvas owns navigation only. Panning or enlarging a page never selects
/// it for sharing and never changes the source snapshot.
@MainActor
final class EvidenceLens {
    weak var viewport: EvidenceViewport?
    private var prepared: EvidencePapers?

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

/// Resolve clicks in the same document coordinates used to draw the graph.
/// This also avoids mixing view-relative drag deltas with magnified space.
private final class EvidenceBoard<Content: View>: NSHostingView<Content> {
    private var press: NSPoint?
    private var dragOrigin: NSPoint?
    private var viewport: EvidenceViewport? { enclosingScrollView as? EvidenceViewport }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let viewport else { return }
        addCursorRect(visibleRect, cursor: .openHand)
        for rect in viewport.pageFrames.values where rect.intersects(visibleRect) {
            addCursorRect(rect.intersection(visibleRect), cursor: .zoomIn)
        }
        for rect in Array(viewport.linkFrames.values) + viewport.readFrames.values where rect.intersects(visibleRect) {
            addCursorRect(rect.intersection(visibleRect), cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        press = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let viewport, let press else { return }
        let point = event.locationInWindow
        if dragOrigin == nil {
            guard hypot(press.x - point.x, press.y - point.y) >= 3 else { return }
            dragOrigin = viewport.contentView.bounds.origin
            NSCursor.closedHand.push()
        }
        guard let dragOrigin else { return }
        let now = viewport.contentView.bounds.origin
        viewport.pan(
            by: CGSize(
                width: dragOrigin.x - now.x + (press.x - point.x) / viewport.magnification,
                height: dragOrigin.y - now.y + (point.y - press.y) / viewport.magnification))
    }

    override func mouseUp(with event: NSEvent) {
        defer { finishDrag() }
        guard let press, dragOrigin == nil, let viewport else { return }
        let point = convert(press, from: nil)
        let release = convert(event.locationInWindow, from: nil)
        if let link = viewport.linkFrames.first(where: { $0.value.contains(point) }) {
            if link.value.contains(release) { viewport.open(link.key) }
        } else if let read = viewport.readFrames.first(where: { $0.value.contains(point) }) {
            if read.value.contains(release) { viewport.read(read.key) }
        } else if let page = viewport.pageFrames.first(where: { $0.value.contains(point) && $0.value.contains(release) }
        ) {
            viewport.select(page.key)
        }
    }

    private func finishDrag() {
        if dragOrigin != nil { NSCursor.pop() }
        dragOrigin = nil
        press = nil
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { finishDrag() }
        super.viewWillMove(toWindow: window)
    }
}

/// Let the reader move even a fitted page to the center of the desk.
/// Never allow the entire graph to disappear beyond the viewport.
private final class EvidenceClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var result = super.constrainBoundsRect(proposedBounds)
        guard let frame = documentView?.frame else { return result }
        result.origin.x = max(frame.minX, min(frame.maxX, proposedBounds.midX)) - result.width / 2
        result.origin.y = max(frame.minY, min(frame.maxY, proposedBounds.midY)) - result.height / 2
        return result
    }
}

final class EvidenceViewport: NSScrollView {
    var pageFrames = [Int: CGRect]() { didSet { invalidateTargets() } }
    var linkFrames = [Int: CGRect]() { didSet { invalidateTargets() } }
    var readFrames = [Int: CGRect]() { didSet { invalidateTargets() } }
    var read: (Int) -> Void = { _ in }

    private func invalidateTargets() {
        if let documentView { window?.invalidateCursorRects(for: documentView) }
    }

    var select: (Int) -> Void = { _ in }
    var open: (Int) -> Void = { _ in }
    private var fitting = true
    private var previousSize = NSSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = EvidenceClip()
        drawsBackground = false
        contentView.drawsBackground = false
        allowsMagnification = true
        minMagnification = 0.01
        maxMagnification = 4
        setAccessibilityLabel(evidenceString("compare"))
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        guard bounds.size != previousSize, bounds.width > 0, bounds.height > 0 else { return }
        previousSize = bounds.size
        if fitting { fit() }
    }

    override func scrollWheel(with event: NSEvent) {
        fitting = false
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        fitting = false
        super.magnify(with: event)
    }

    func fit() {
        guard let size = documentView?.frame.size, size.width > 0, size.height > 0,
            bounds.width > 0, bounds.height > 0
        else { return }
        fitting = true
        let ratio = min(bounds.width / size.width, bounds.height / size.height)
        minMagnification = min(ratio, 0.25)
        center(CGRect(origin: .zero, size: size), at: min(ratio, 1))
    }

    func focus(_ id: Int) {
        guard let page = pageFrames[id], !page.isEmpty else { return }
        fitting = false
        let ratio = min(bounds.width / (page.width + 48), bounds.height / (page.height + 48))
        center(page, at: max(ratio, min(1, bounds.width / (page.width + 48))))
    }

    func zoom(by factor: CGFloat) {
        guard factor.isFinite && factor > 0 else { return }
        fitting = false
        center(documentVisibleRect, at: magnification * factor)
    }

    private func center(_ rect: CGRect, at scale: CGFloat) {
        magnification = max(minMagnification, min(maxMagnification, scale))
        let size = contentView.bounds.size
        contentView.scroll(to: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        reflectScrolledClipView(contentView)
        invalidateTargets()
    }

    func pan(by delta: CGSize) {
        fitting = false
        let start = contentView.bounds.origin
        contentView.scroll(to: NSPoint(x: start.x + delta.width, y: start.y + delta.height))
        reflectScrolledClipView(contentView)
        invalidateTargets()
    }
}

struct EvidenceCanvas<Content: View>: NSViewRepresentable {
    let lens: EvidenceLens
    let reading: Bool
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
        let board = EvidenceBoard(rootView: content().fixedSize())
        let size = board.fittingSize
        board.sizingOptions = []
        board.setFrameSize(size)
        viewport.documentView = board
        return viewport
    }

    // An open graph is one immutable set of excerpts. Rebuild only when the
    // sheet's revision or appearance changes, never for a zoom step.
    func updateNSView(_ view: EvidenceViewport, context: Context) {
        // The separate hosting view has its own focus and accessibility tree.
        // Opacity alone leaves its links reachable behind the document.
        view.documentView?.isHidden = reading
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

    @MainActor final class Coordinator {
        var style: MarkdownWritingStyle?
        var current: EvidencePapers.Document?
        var size: ReaderTextSize?
        var distinguishesMarks = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        if let text = scroll.documentView as? NSTextView {
            text.identifier = .init("EvidenceDocument")
            text.drawsBackground = false
            text.isEditable = false
            text.isSelectable = true
            text.isAutomaticLinkDetectionEnabled = false
            text.textContainerInset = NSSize(width: 14, height: 12)
            text.usesFindBar = true
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView, let storage = text.textStorage else { return }
        let state = context.coordinator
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
            guard let text, state?.current?.active == active, text.window != nil else { return }
            text.scrollRangeToVisible(active)
            text.centerSelectionInVisibleArea(nil)
        }
    }
}
