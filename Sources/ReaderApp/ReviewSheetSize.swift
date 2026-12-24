import AppKit
import SwiftUI

/// A review form starts at its natural height, with a fixed footer. Long
/// content scrolls. Leave subsequent edits and manual resizes alone.
@MainActor
final class ReviewSheetSize {
    private weak var panel: NSPanel?
    private(set) var maximumHeight: CGFloat = 0
    private var needsFit = false

    func install(_ content: some View, in panel: NSPanel, minimum: NSSize, preferred: NSSize) {
        self.panel = panel
        maximumHeight = preferred.height
        needsFit = true
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = []
        controller.view.setFrameSize(preferred)
        panel.contentViewController = controller
        panel.contentMinSize = minimum
        panel.setContentSize(preferred)
    }

    /// The first choice can reveal a form below the choices.
    func revealForm() {
        needsFit = true
    }

    fileprivate func fit(_ adjustment: CGFloat?) {
        guard needsFit, let adjustment, let panel, let view = panel.contentView else { return }
        needsFit = false
        guard !panel.inLiveResize else { return }
        let height = min(maximumHeight, max(panel.contentMinSize.height, view.bounds.height + adjustment))
        if height != view.bounds.height {
            panel.setContentSize(NSSize(width: view.bounds.width, height: height))
        }
    }
}

extension View {
    /// Read only the extra space required, so scrolling never moves the buttons.
    func fitReviewSheet(_ size: ReviewSheetSize) -> some View {
        onScrollGeometryChange(for: CGFloat?.self) { scroll in
            guard scroll.containerSize.height > 0, scroll.contentSize.height > 0 else { return nil }
            return ceil(scroll.contentSize.height - scroll.containerSize.height)
        } action: { _, adjustment in
            // AppKit sets the initial frame while measuring the scroll view.
            // Apply the measurement once that layout transaction finishes.
            Task { @MainActor in size.fit(adjustment) }
        }
    }
}
