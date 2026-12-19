import AppKit

@MainActor
final class CommentSheet: NSWindowController, NSTextViewDelegate {
    private let input = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 140))
    private let saveButton = NSButton()
    private let save: (String) -> Bool

    init(title: String, passage: String, initial: String, save: @escaping (String) -> Bool) {
        self.save = save
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 282),
                            styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = title
        panel.isReleasedWhenClosed = false
        let root = NSView()
        panel.contentView = root
        let quote = NSTextField(wrappingLabelWithString: passage)
        quote.font = .systemFont(ofSize: 13)
        quote.textColor = .secondaryLabelColor
        quote.lineBreakMode = .byTruncatingTail
        quote.maximumNumberOfLines = 2
        quote.toolTip = passage
        let label = NSTextField(labelWithString: reviewString("Comment"))
        label.font = .systemFont(ofSize: 13, weight: .semibold)

        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        input.isRichText = false
        input.usesFindBar = true
        input.allowsUndo = true
        input.minSize = NSSize(width: 0, height: 100)
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.textContainerInset = NSSize(width: 6, height: 6)
        input.font = .systemFont(ofSize: 14)
        input.setAccessibilityLabel(reviewString("Comment"))
        input.string = initial
        input.delegate = self
        scroll.documentView = input

        let cancel = NSButton(title: reviewString("Cancel"), target: self, action: #selector(cancelComment))
        cancel.keyEquivalent = "\u{1b}"
        saveButton.title = reviewString("Save")
        saveButton.bezelStyle = .push
        saveButton.target = self
        saveButton.action = #selector(saveComment)
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = [.command]
        saveButton.toolTip = reviewString("Save Comment") + " (⌘↩)"
        saveButton.isEnabled = !initial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let buttons = NSStackView(views: [cancel, saveButton])
        buttons.spacing = 8

        for child in [quote, label, scroll, buttons] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            quote.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            quote.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            quote.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: quote.bottomAnchor, constant: 14),
            label.leadingAnchor.constraint(equalTo: quote.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: quote.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: quote.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: quote.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
        panel.initialFirstResponder = input
    }

    required init?(coder: NSCoder) { nil }

    // Keep Edit > Find local to the sheet while the document is unavailable.
    @objc func findInDocument(_ sender: NSMenuItem) {
        input.performTextFinderAction(sender)
    }

    func present(on parent: NSWindow, didClose: @escaping () -> Void) {
        guard let panel = window else { return }
        parent.beginSheet(panel) { _ in didClose() }
        panel.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: input.string.utf16.count, length: 0))
    }

    func textDidChange(_ notification: Notification) {
        saveButton.isEnabled = !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc private func saveComment() {
        let comment = input.string
        guard !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, save(comment) else { return }
        if let panel = window { panel.sheetParent?.endSheet(panel, returnCode: .OK) }
    }

    @objc private func cancelComment() {
        if let panel = window { panel.sheetParent?.endSheet(panel, returnCode: .cancel) }
    }
}
