import AppKit

/// Treat a file drop as an explicit scope change. Never let NSTextView
/// substitute a rejected file's path for the user's text.
@MainActor
final class AssistantRelatedDraft: ReviewDraftTextView {
    weak var related: AssistantRelatedFiles?
    private var pending: (context: AssistantRelatedContext, urls: [URL])? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard pending != nil else { return }
        let edge = NSBezierPath(roundedRect: visibleRect.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
        edge.fill()
        NSColor.controlAccentColor.setStroke()
        edge.lineWidth = 2
        edge.stroke()
    }

    /// nil means a normal text drag. An empty list means a rejected file drag.
    func files(in board: NSPasteboard) -> [URL]? {
        guard board.types?.contains(.fileURL) == true else { return nil }
        guard let items = board.pasteboardItems, items.count < AssistantProject.maxItems else { return [] }
        let urls = items.compactMap { $0.string(forType: .fileURL).flatMap { URL(string: $0) } }
        return urls.count == items.count ? urls : []
    }

    func preview(_ board: NSPasteboard, actions: NSDragOperation) -> NSDragOperation {
        pending = nil
        guard actions.contains(.copy), let related, let context = related.context,
            let urls = files(in: board), related.accepts(urls)
        else { return [] }
        pending = (context, urls)
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.types?.contains(.fileURL) == true else { return super.draggingEntered(sender) }
        return preview(sender.draggingPasteboard, actions: sender.draggingSourceOperationMask)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.types?.contains(.fileURL) == true else { return super.draggingUpdated(sender) }
        return pending != nil && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        pending = nil
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        pending = nil
        super.draggingEnded(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingPasteboard.types?.contains(.fileURL) == true else {
            return super.prepareForDragOperation(sender)
        }
        return pending != nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard pending != nil || sender.draggingPasteboard.types?.contains(.fileURL) == true else {
            return super.performDragOperation(sender)
        }
        return acceptDrop(sender.draggingPasteboard, actions: sender.draggingSourceOperationMask)
    }

    func acceptDrop(_ board: NSPasteboard, actions: NSDragOperation) -> Bool {
        defer { pending = nil }
        guard actions.contains(.copy), let pending, related?.context == pending.context,
            files(in: board) == pending.urls
        else { return false }
        return related?.add(pending.urls) == true
    }
}
