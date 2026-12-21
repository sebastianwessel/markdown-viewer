import AppKit

/// Borderless actions own only their hit area. Native buttons, menus, fields
/// and split dividers retain the system cursor and keyboard behavior.
final class ReaderActionButton: NSButton {
    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled { window?.invalidateCursorRects(for: self) }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled && !visibleRect.isEmpty { addCursorRect(visibleRect, cursor: .pointingHand) }
    }
}
