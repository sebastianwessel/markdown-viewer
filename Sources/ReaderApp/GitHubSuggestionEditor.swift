import AppKit

/// The replacement is scoped to the verified lines of one comment in the current review.
@MainActor
final class GitHubSuggestionEditor: NSObject, NSTextViewDelegate {
    private let input = ReviewDraftTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
    private let alert = NSAlert()
    private let index: Int
    private var preview: GitHubReviewPreview

    init(preview: GitHubReviewPreview, index: Int) {
        self.preview = preview
        self.index = index
    }

    func present(on window: NSWindow, apply: @escaping (GitHubReviewPreview) -> Void) {
        guard let original = preview.originalLines(at: index), window.attachedSheet == nil else { return }
        let existing = preview.replacements[index]
        alert.messageText = preview.comments[index].location
        alert.informativeText = gitHubReviewString("suggestHelp")
        let scroll = input.makeReviewScrollView()
        scroll.frame.size = NSSize(width: 420, height: 140)
        input.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        input.string = existing ?? original
        input.setAccessibilityLabel(gitHubReviewString("replacement"))
        input.delegate = self
        alert.accessoryView = scroll
        let add = alert.addButton(withTitle: gitHubReviewString(existing == nil ? "addSuggestion" : "updateSuggestion"))
        add.isEnabled = false
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        if existing != nil {
            alert.addButton(withTitle: gitHubReviewString("removeSuggestion")).hasDestructiveAction = true
        }
        alert.layout()
        add.keyEquivalent = "\r"
        add.keyEquivalentModifierMask = [.command]
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for: window) { [self] response in
            if response == .alertThirdButtonReturn {
                _ = preview.suggest(nil, at: index)
            } else if response != .alertFirstButtonReturn || !preview.suggest(input.string, at: index) {
                return
            }
            apply(preview)
        }
    }

    func textDidChange(_ notification: Notification) {
        var candidate = preview
        let valid = candidate.suggest(input.string, at: index)
        alert.buttons.first?.isEnabled = valid && candidate.replacements[index] != preview.replacements[index]
    }
}
