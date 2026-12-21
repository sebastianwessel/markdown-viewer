import AppKit

/// Plain text in both comment and chat drafts. Keep Undo local to this draft
/// even when Chat shares the document's window and responder chain.
@MainActor
final class ReviewDraftTextView: NSTextView {
    private let edits = UndoManager()
    override var undoManager: UndoManager? { edits }

    func resetDraftHistory() {
        breakUndoCoalescing()
        edits.removeAllActions()
    }

    var placeholder = "" {
        didSet {
            guard placeholder != oldValue else { return }
            setAccessibilityPlaceholderValue(placeholder)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, isEditable, let font else { return }
        let x = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
        let rect = bounds.insetBy(dx: x + 1, dy: textContainerOrigin.y)
        (placeholder as NSString).draw(
            in: rect, withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
    }
}

extension NSTextView {
    func makeReviewScrollView() -> NSScrollView {
        makeDraftScrollView(in: ReviewScrollView())
    }

    func makeDraftScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return makeDraftScrollView(in: scroll)
    }

    private func makeDraftScrollView(in scroll: NSScrollView) -> NSScrollView {
        isRichText = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        if #available(macOS 15, *) { allowedWritingToolsResultOptions = [.plainText] }
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = .width
        textContainer?.widthTracksTextView = true
        textContainerInset = NSSize(width: 6, height: 8)
        font = .systemFont(ofSize: 14)
        scroll.documentView = self
        return scroll
    }
}
