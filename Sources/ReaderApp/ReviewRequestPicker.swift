import AppKit
import ReaderRendering

@MainActor
final class ReviewRequestPicker {
    private let alert = NSAlert()
    private let choices = NSPopUpButton()
    private let request: ReviewNote
    private(set) var targets: [ReviewDraft] = []

    init(request: ReviewNote) {
        self.request = request
        alert.messageText = reviewString("Link to Another Request")
        alert.informativeText = String(request.comment.prefix(160))
        alert.addButton(withTitle: reviewString("Link")).isEnabled = false
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        choices.setAccessibilityLabel(reviewString("Open requests"))
        choices.cell?.lineBreakMode = .byTruncatingMiddle
        choices.addItem(withTitle: reviewString("Finding open requests…"))
        choices.isEnabled = false
        choices.frame.size = NSSize(width: 356, height: choices.intrinsicContentSize.height)
        alert.accessoryView = choices
    }

    func display(_ drafts: [ReviewDraft], root: URL) {
        choices.removeAllItems()
        choices.isEnabled = false
        alert.buttons[0].isEnabled = false
        targets = []
        guard drafts.contains(where: { $0.note == request }) else {
            choices.addItem(
                withTitle: reviewString("This note changed elsewhere. Reopen it to see the latest version."))
            return
        }
        targets = drafts.filter { $0.id != request.id && ReviewDraft.shareable($0.note) }
        guard !targets.isEmpty else {
            choices.addItem(withTitle: reviewString("No other open requests in this folder."))
            return
        }
        for draft in targets {
            let path = draft.path(in: root)
            let summary = draft.note.comment.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let title = path + " · " + String(summary.prefix(100))
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.toolTip = path + "\n" + draft.note.comment
            choices.menu?.addItem(item)
        }
        choices.selectItem(at: targets.firstIndex { $0.id == request.relatedID } ?? 0)
        choices.isEnabled = true
        alert.buttons[0].isEnabled = true
    }

    func present(on window: NSWindow, root: URL, save: @escaping (ReviewDraft) -> Void) {
        let collection = Task.detached(priority: .userInitiated) { try ReviewDraft.collect(root: root) }
        alert.beginSheetModal(for: window) { [self] response in
            collection.cancel()
            let index = choices.indexOfSelectedItem
            guard response == .alertFirstButtonReturn, targets.indices.contains(index) else { return }
            save(targets[index])
        }
        Task { [weak self] in
            let result = await collection.result
            guard let self, !collection.isCancelled else { return }
            switch result {
            case .success(let drafts):
                display(drafts, root: root)
            case .failure(let error):
                choices.removeAllItems()
                choices.addItem(withTitle: error.localizedDescription)
                choices.toolTip = error.localizedDescription
            }
        }
    }
}
