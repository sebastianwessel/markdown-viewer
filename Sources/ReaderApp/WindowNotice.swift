import AppKit

extension NSWindow {
    /// Tell the reader that something could not happen. The system adds OK.
    func showNotice(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: self)
    }
}
