import AppKit

@MainActor
final class ReaderSplitViewController: NSSplitViewController {
    private var folderClearance: NSLayoutConstraint?
    var onToggleInspector: (() -> Void)?

    // The system toolbar button sends this action directly to the split view.
    override func toggleInspector(_ sender: Any?) {
        onToggleInspector?()
        super.toggleInspector(sender)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard let guide = view.window?.contentLayoutGuide, let files = splitViewItems.first,
            let sidebar = files.viewController as? ReviewSidebar
        else { return }

        // The native tab bar crosses the sidebar only in compact windows.
        // Its final height can change after the split view has laid out.
        if folderClearance?.secondItem !== guide as AnyObject {
            folderClearance?.isActive = false
            folderClearance = NSLayoutConstraint(
                item: sidebar.locations.menu, attribute: .top, relatedBy: .greaterThanOrEqual,
                toItem: guide, attribute: .top, multiplier: 1, constant: 6)
        }
        folderClearance?.isActive = !files.allowsFullHeightLayout
    }

    override func splitView(
        _ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
        forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int
    ) -> NSRect {
        let native = super.splitView(
            splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
        // Keep the native divider, cursor and double-click sizing. Give the
        // inspector a larger target without covering the document when hidden.
        guard dividerIndex == 1, splitViewItems.last?.isCollapsed == false else { return native }
        return native.union(drawnRect.insetBy(dx: -5, dy: 0)).intersection(splitView.bounds)
    }
}
