import AppKit

/// One content surface per tab. Cover the document without moving it or
/// interrupting its editor, selection, comparison, or conversation.
@MainActor
extension ReaderWindow {
    func presentReviewBrief(_ view: NSView, title: String = assistantString("Findings"), onClose: @escaping () -> Void)
    {
        guard reviewContent !== view else { return }
        closeReviewBrief()
        let pane = comparison.view
        let paper = ReviewContentSurface(frame: pane.bounds)
        paper.priorFocus = window?.firstResponder as? NSView
        paper.autoresizingMask = [.width, .height]
        reviewContent = view
        reviewContentTitle = title
        updateExploreTabAppearance()
        if let window, window.isVisible, window.tabGroup?.isTabBarVisible == false {
            window.toggleTabBar(nil)
            revealedReviewTabBar = true
        }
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
        guard reviewContent === view else { return }
        let paper = view.superview as? ReviewContentSurface
        let focus = window?.firstResponder as? NSView
        let restore = paper.map { focus?.isDescendant(of: $0) == true } ?? false
        reviewContent = nil
        reviewContentTitle = nil
        updateExploreTabAppearance()
        if revealedReviewTabBar, let window, window.isVisible,
            let group = window.tabGroup, group.windows.count == 1, group.isTabBarVisible
        {
            window.toggleTabBar(nil)
        }
        revealedReviewTabBar = false
        onCloseReviewContent = nil
        view.removeFromSuperview()
        paper?.removeFromSuperview()
        comparison.coverForReview(false)
        if restore, let prior = paper?.priorFocus, prior.window === window, !prior.isHiddenOrHasHiddenAncestor {
            window?.makeFirstResponder(prior)
        }
    }

    func closeReviewBrief() {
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
