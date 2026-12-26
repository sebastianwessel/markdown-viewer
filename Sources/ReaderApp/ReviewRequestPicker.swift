import AppKit
import ReaderRendering

@MainActor
final class ReviewRequestPicker {
    private let alert = NSAlert()
    private let choices = NSPopUpButton()
    private let singleFile = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator.smallSpinner()
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let request: ReviewNote
    private(set) var targets: [ReviewDraft] = []

    init(request: ReviewNote) {
        self.request = request
        alert.informativeText =
            request.comment.count > 160 ? String(request.comment.prefix(160)) + "…" : request.comment
        alert.addButton(withTitle: reviewString("Link")).isEnabled = false
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        choices.setAccessibilityLabel(reviewString("Open requests"))
        choices.cell?.lineBreakMode = .byTruncatingMiddle
        choices.target = self
        choices.action = #selector(showSelection)
        singleFile.font = ReviewSheetLayout.headingFont
        singleFile.lineBreakMode = .byTruncatingMiddle
        singleFile.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.maximumNumberOfLines = 3
        detail.isSelectable = true
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        choices.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let font = NSFont.preferredFont(forTextStyle: .body)
        detail.font = font

        // NSAlert sizes its accessory once, before the folder scan completes.
        // Reserve room for a readable result instead of clipping it inside the menu.
        let line = NSLayoutManager().defaultLineHeight(for: font)
        let height = choices.intrinsicContentSize.height + ReaderChrome.gap + 3 * ceil(line)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 336, height: height))
        let status = NSStackView(views: [progress, detail])
        status.spacing = ReaderChrome.gap
        let stack = NSStackView(views: [choices, singleFile, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = ReaderChrome.gap
        stack.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: accessory.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: accessory.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
            choices.widthAnchor.constraint(equalTo: stack.widthAnchor),
            singleFile.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        alert.accessoryView = accessory
        showMessage(reviewString("Finding open requests…"), loading: true)
    }

    private func showMessage(_ text: String, loading: Bool = false) {
        alert.messageText = reviewString("Link to Another Request")
        progress.indicate(loading ? text : nil)
        choices.isHidden = true
        singleFile.isHidden = true
        alert.buttons[0].isEnabled = false
        alert.buttons[0].isHidden = !loading
        alert.buttons[1].title = loading ? reviewString("Cancel") : sidebarString("Done")
        detail.stringValue = text
        detail.toolTip = text
    }

    @objc private func showSelection() {
        let index = choices.indexOfSelectedItem
        guard targets.indices.contains(index) else { return }
        let target = targets[index]
        choices.toolTip = choices.selectedItem?.toolTip
        let unchanged = target.id == request.relatedID
        let canRelink = !unchanged || targets.count > 1
        alert.messageText = canRelink ? reviewString("Link to Another Request") : workspaceString("Linked requests")
        alert.buttons[0].isEnabled = !unchanged
        alert.buttons[0].isHidden = !canRelink
        alert.buttons[1].title = canRelink ? reviewString("Cancel") : sidebarString("Done")
        detail.stringValue = target.note.intent.reviewTitle + " · \u{2068}\(target.note.comment)\u{2069}"
        detail.toolTip = target.note.comment
    }

    func display(_ drafts: [ReviewDraft], root: URL) {
        choices.removeAllItems()
        targets = []
        guard drafts.contains(where: { $0.note == request }) else {
            showMessage(reviewString("This note changed elsewhere. Reopen it to see the latest version."))
            return
        }
        targets = drafts.filter { $0.id != request.id && ReviewDraft.shareable($0.note) }
        guard !targets.isEmpty else {
            showMessage(reviewString("No other open requests in this folder."))
            return
        }
        let counts = Dictionary(grouping: targets, by: \.url).mapValues(\.count)
        for draft in targets {
            let path = draft.path(in: root)
            let summary = draft.note.comment.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let title = counts[draft.url] == 1 ? path : path + " · " + String(summary.prefix(100))
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.toolTip = path + "\n" + draft.note.comment
            choices.menu?.addItem(item)
        }
        choices.selectItem(at: targets.firstIndex { $0.id == request.relatedID } ?? 0)
        progress.indicate(nil)
        choices.isHidden = targets.count == 1
        singleFile.isHidden = !choices.isHidden
        singleFile.stringValue = choices.titleOfSelectedItem ?? ""
        singleFile.toolTip = singleFile.stringValue
        showSelection()
    }

    func present(on window: NSWindow, root: URL, save: @escaping (ReviewDraft) -> Void) {
        let collection = Task.detached(priority: .userInitiated) { try ReviewDraft.collect(root: root) }
        alert.beginSheetModal(for: window) { [self] response in
            collection.cancel()
            let index = choices.indexOfSelectedItem
            guard response == .alertFirstButtonReturn, targets.indices.contains(index),
                targets[index].id != request.relatedID
            else { return }
            save(targets[index])
        }
        Task { [weak self] in
            let result = await collection.result
            guard let self, !collection.isCancelled else { return }
            switch result {
            case .success(let drafts):
                display(drafts, root: root)
            case .failure(let error):
                showMessage(error.localizedDescription)
            }
        }
    }
}
