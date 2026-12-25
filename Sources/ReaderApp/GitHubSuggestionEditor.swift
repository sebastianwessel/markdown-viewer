import AppKit

/// The replacement is scoped to the verified lines of one comment in the current review.
@MainActor
final class GitHubSuggestionEditor: NSObject, NSTextViewDelegate {
    private let input = ReviewDraftTextView()
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 310),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let save = NSButton()
    private let index: Int
    private var preview: GitHubReviewPreview

    init(preview: GitHubReviewPreview, index: Int) {
        self.preview = preview
        self.index = index
    }

    func present(on window: NSWindow, apply: @escaping (GitHubReviewPreview) -> Void) {
        guard let original = preview.originalLines(at: index), window.attachedSheet == nil else { return }
        let existing = preview.replacements[index]
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = panel.contentLayoutRect.size
        panel.title = gitHubReviewString("Suggested change")
        let location = NSTextField(labelWithString: preview.comments[index].location)
        location.lineBreakMode = .byTruncatingMiddle
        location.toolTip = location.stringValue
        location.font = ReviewSheetLayout.headingFont
        let help = NSTextField(wrappingLabelWithString: gitHubReviewString("suggestHelp"))
        help.textColor = .secondaryLabelColor
        let scroll = input.makeReviewScrollView()
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        input.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        input.string = existing ?? original
        input.placeholder = pullRequestString("deleteLines")
        input.setAccessibilityLabel(gitHubReviewString("replacement"))
        input.delegate = self

        save.title = gitHubReviewString(existing == nil ? "addSuggestion" : "updateSuggestion")
        save.target = self
        save.action = #selector(confirm)
        save.isEnabled = false
        save.keyEquivalent = "\r"
        save.keyEquivalentModifierMask = [.command]
        let cancel = NSButton(title: reviewString("Cancel"), target: self, action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        let remove = NSButton(
            title: gitHubReviewString("removeSuggestion"), target: self, action: #selector(removeSuggestion))
        ReviewSheetLayout.symbol(remove, title: remove.title, image: "trash", destructive: true)
        let buttons = ReviewSheetLayout.footer(leading: existing == nil ? [] : [remove], cancel: cancel, primary: save)
        let stack = NSStackView(views: [location, help, scroll, buttons])
        ReviewSheetLayout.install(stack, in: panel)
        for row in stack.arrangedSubviews {
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        panel.initialFirstResponder = input
        window.beginSheet(panel) { [self] response in
            guard response == .OK else { return }
            apply(preview)
        }
    }

    @objc private func confirm() {
        guard panel.beginReviewAction(), save.isEnabled, preview.suggest(input.string, at: index) else { return }
        panel.sheetParent?.endSheet(panel, returnCode: .OK)
    }

    @objc private func removeSuggestion() {
        guard panel.beginReviewAction(), preview.suggest(nil, at: index) else { return }
        panel.sheetParent?.endSheet(panel, returnCode: .OK)
    }

    @objc private func cancelEditing() {
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    func textDidChange(_ notification: Notification) {
        var candidate = preview
        let valid = candidate.suggest(input.string, at: index)
        save.isEnabled = valid && candidate.replacements[index] != preview.replacements[index]
    }
}
