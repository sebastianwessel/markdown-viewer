import AppKit
import ReaderRendering

extension NSPanel {
    /// The same button can advance from preview to publication. Require
    /// a fresh gesture and commit any in-progress text composition first.
    @MainActor func beginReviewAction() -> Bool {
        guard sheetParent != nil, attachedSheet == nil else { return false }
        if let event = currentEvent,
            (event.type == .keyDown && event.isARepeat) || (event.type == .leftMouseUp && event.clickCount > 1)
        {
            return false
        }
        if let field = firstResponder as? MarkdownWritingTextView, field.hasMarkedText() { field.unmarkText() }
        return makeFirstResponder(nil) && MarkdownComposerView.readyForAction(in: self)
    }
}

@MainActor
final class PullRequestComposer: NSStackView, NSTextFieldDelegate {
    private let titleField = NSTextField()
    private var customTitle = false
    private let input = MarkdownComposerView(label: pullRequestString("prDescription"))
    var onChange: (() -> Void)?
    var title: String { titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: String { input.string }
    var hasEdits: Bool { customTitle || !body.isEmpty }
    var issue: PullUpdateError? { PullCreationDetails.contentIssue(title: title, body: body) }

    init(frame: NSRect = .zero, branch: NSTextField? = nil) {
        super.init(frame: frame)
        orientation = .vertical
        alignment = .leading
        spacing = ReaderChrome.inset
        titleField.usesSingleLineMode = true
        titleField.placeholderString = pullRequestString("prTitle")
        titleField.setAccessibilityLabel(pullRequestString("prTitle"))
        titleField.delegate = self
        input.heading = pullUpdateString("optionalBody")
        input.placeholder = pullRequestString("prDescription")
        input.onChange = { [weak self] _ in self?.onChange?() }
        let titleLabel = NSTextField(labelWithString: pullRequestString("prTitle"))
        let heading = NSStackView(views: [titleLabel, titleField])
        heading.alignment = .firstBaseline
        addArrangedSubview(heading)
        if let branch {
            let label = NSTextField(labelWithString: pullUpdateString("branch"))
            let branchRow = NSStackView(views: [label, branch])
            branchRow.alignment = heading.alignment
            insertArrangedSubview(branchRow, at: 0)
            NSLayoutConstraint.activate([
                branchRow.widthAnchor.constraint(equalTo: widthAnchor),
                label.widthAnchor.constraint(equalTo: titleLabel.widthAnchor),
            ])
        }
        addArrangedSubview(input)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [heading, input] as [NSView] {
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        input.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        // Give the description any spare height before status lines or footers.
        input.setContentHuggingPriority(.init(1), for: .vertical)
        setContentHuggingPriority(.init(1), for: .vertical)
        isHidden = branch == nil
    }

    required init?(coder: NSCoder) { nil }

    func display(_ draft: PushedPullRequest) {
        titleField.stringValue = draft.head
        isHidden = false
        titleField.selectText(nil)
    }

    func suggestTitle(_ suggestion: String) {
        if !customTitle { titleField.stringValue = suggestion }
    }

    func freeze(_ frozen: Bool = true) {
        titleField.setPullFieldReadOnly(frozen)
        input.isEnabled = !frozen
    }

    func controlTextDidChange(_ notification: Notification) {
        customTitle = true
        onChange?()
    }
}

extension NSTextField {
    /// A frozen value can still be selected and copied while reviewing the result.
    @MainActor func setPullFieldReadOnly(_ readOnly: Bool) {
        isEditable = !readOnly
        isSelectable = true
        isBezeled = !readOnly
        drawsBackground = !readOnly
    }
}
