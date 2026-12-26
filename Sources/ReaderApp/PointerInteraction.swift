import AppKit

/// A window can lose a mouse-up event when another window or a sheet takes
/// focus. Scope the observers to the gesture or control that needs cleanup.
@MainActor
final class PointerInteraction: NSObject {
    private let cancel: () -> Void

    init(in window: NSWindow, viewport: NSClipView? = nil, cancel: @escaping () -> Void) {
        self.cancel = cancel
        super.init()
        let center = NotificationCenter.default
        let notifications = [
            NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification, NSWindow.willCloseNotification,
        ]
        for name in notifications {
            center.addObserver(self, selector: #selector(interrupted(_:)), name: name, object: window)
        }
        if let viewport {
            // Scrolling moves the bounds origin. Resizing a split pane can
            // update only the clip view's frame.
            viewport.postsBoundsChangedNotifications = true
            viewport.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                center.addObserver(self, selector: #selector(interrupted(_:)), name: name, object: viewport)
            }
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func interrupted(_ notification: Notification) { cancel() }
}
