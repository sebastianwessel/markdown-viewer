import AppKit

/// One content surface per tab. Cover the document without moving it or
/// interrupting its editor, selection, comparison, or conversation.
@MainActor
extension ReaderWindow {
    func presentReviewBrief(
        _ view: NSView, title: String = assistantString("Findings"),
        destination: ReaderWorkspaceDestination = .work, onClose: @escaping () -> Void
    ) {
        guard reviewContent !== view else { return }
        // Keep a paper comparison or analysis alive when the user briefly
        // checks comments. Passive navigation must not cancel its owner.
        if destination != .work, workspaceDestination == .work, let previous = reviewContent,
            let title = reviewContentTitle, let close = onCloseReviewContent
        {
            dismissReviewBrief(previous)
            suspendedBrief = (previous, title, close)
        } else {
            if destination == .work { discardSuspendedBrief() }
            dismissCurrentContent()
        }
        let pane = comparison.view
        let paper = ReviewContentSurface(frame: pane.bounds)
        paper.priorFocus = window?.firstResponder as? NSView
        paper.autoresizingMask = [.width, .height]
        workspaceDestination = destination
        if destination != .work {
            if destination == .comments || activePull == nil { coverDocumentInspector(true) }
            refreshWorkspaceToolbar()
        }
        reviewContent = view
        reviewContentTitle = title
        updateExploreTabAppearance()
        if destination == .work { showDocumentTabs() }
        onCloseReviewContent = onClose
        comparison.coverForReview(true)
        pane.addSubview(paper)
        view.translatesAutoresizingMaskIntoConstraints = false
        paper.addSubview(view)
        let guide = paper.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: guide.topAnchor),
            view.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        ])
        if let focus = paper.priorFocus, focus.isDescendant(of: pane) {
            window?.makeFirstResponder(paper)
        }
    }

    func dismissReviewBrief(_ view: NSView) {
        if suspendedBrief?.view === view {
            suspendedBrief = nil
            return
        }
        guard reviewContent === view else { return }
        let paper = view.superview as? ReviewContentSurface
        let focus = window?.firstResponder as? NSView
        let restore = paper.map { focus?.isDescendant(of: $0) == true } ?? false
        reviewContent = nil
        if workspaceDestination != .work {
            workspaceDestination = .work
            coverDocumentInspector(false)
            refreshWorkspaceToolbar()
        }
        reviewContentTitle = nil
        updateExploreTabAppearance()
        onCloseReviewContent = nil
        view.removeFromSuperview()
        paper?.removeFromSuperview()
        comparison.coverForReview(false)
        if restore {
            if let prior = paper?.priorFocus, prior.window === window, !prior.isHiddenOrHasHiddenAncestor {
                window?.makeFirstResponder(prior)
            } else if let writer {
                window?.makeFirstResponder(writer.visibleText)
            }
        }
    }

    func restoreWork() {
        let saved = suspendedBrief
        suspendedBrief = nil
        dismissCurrentContent()
        if let saved { presentReviewBrief(saved.view, title: saved.title, onClose: saved.close) }
    }

    private func discardSuspendedBrief() {
        let saved = suspendedBrief
        suspendedBrief = nil
        saved?.close()
    }

    func closeReviewBrief() {
        discardSuspendedBrief()
        dismissCurrentContent()
    }

    private func dismissCurrentContent() {
        guard let view = reviewContent else { return }
        let notify = onCloseReviewContent
        dismissReviewBrief(view)
        notify?()
    }
}

private final class ReviewContentSurface: NSView {
    weak var priorFocus: NSView?
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}
