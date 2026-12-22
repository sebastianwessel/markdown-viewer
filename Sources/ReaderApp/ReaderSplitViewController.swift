import AppKit

@MainActor
final class ReaderSplitViewController: NSSplitViewController {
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
