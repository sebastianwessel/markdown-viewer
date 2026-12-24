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
        return makeFirstResponder(nil)
    }
}

@MainActor
final class PullRequestComposer: NSStackView, NSTextFieldDelegate, NSTextViewDelegate {
    private let titleField = NSTextField()
    private var customTitle = false
    private let input = ReviewDraftTextView()
    private let preview = NSTextView()
    private let mode = NSSegmentedControl(
        labels: ["Markdown", gitHubReviewString("formatted")], trackingMode: .selectOne, target: nil, action: nil)
    private lazy var editor = input.makeReviewScrollView()
    private lazy var output = preview.makeReviewScrollView()
    var onValidation: ((Bool) -> Void)?
    var title: String { titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: String { input.string }
    var hasEdits: Bool { customTitle || !body.isEmpty }
    var valid: Bool { !title.isEmpty && title.count <= 256 && body.utf8.count <= 65_536 }

    init(frame: NSRect = .zero, branch: NSTextField? = nil) {
        super.init(frame: frame)
        orientation = .vertical
        alignment = .leading
        spacing = ReaderChrome.inset
        titleField.usesSingleLineMode = true
        titleField.placeholderString = pullRequestString("prTitle")
        titleField.setAccessibilityLabel(pullRequestString("prTitle"))
        titleField.delegate = self
        input.placeholder = pullRequestString("prDescription")
        input.setAccessibilityLabel(input.placeholder)
        input.delegate = self
        mode.selectedSegment = 0
        mode.target = self
        mode.action = #selector(showDescriptionMode)
        mode.setAccessibilityLabel(input.placeholder)
        preview.isEditable = false
        preview.setAccessibilityLabel(gitHubReviewString("formatted"))
        let heading: NSView
        if let branch {
            let label = NSTextField(labelWithString: pullUpdateString("branch"))
            let branchRow = NSStackView(views: [label, branch])
            addArrangedSubview(branchRow)
            branchRow.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            let titleLabel = NSTextField(labelWithString: pullRequestString("prTitle"))
            heading = NSStackView(views: [titleLabel, titleField])
            addArrangedSubview(heading)
            label.widthAnchor.constraint(equalTo: titleLabel.widthAnchor).isActive = true
        } else {
            heading = titleField
            addArrangedSubview(titleField)
        }
        let optional = NSTextField(labelWithString: pullUpdateString("optionalBody"))
        optional.lineBreakMode = .byTruncatingTail
        optional.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let descriptionHeader = NSStackView(views: [optional, NSView(), mode])
        descriptionHeader.alignment = .centerY
        addArrangedSubview(descriptionHeader)
        descriptionHeader.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        addArrangedSubview(editor)
        addArrangedSubview(output)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [heading, editor, output] as [NSView] {
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        output.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        output.isHidden = true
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
        input.isEditable = !frozen
    }

    func controlTextDidChange(_ notification: Notification) {
        customTitle = true
        onValidation?(valid)
    }
    func textDidChange(_ notification: Notification) { onValidation?(valid) }

    @objc private func showDescriptionMode() {
        let formatted = mode.selectedSegment == 1
        if formatted {
            let raw = NSAttributedString(
                string: body, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.textColor])
            preview.textStorage?.setAttributedString(AssistantMarkdown.render(raw))
        }
        output.isHidden = !formatted
        editor.isHidden = formatted
        window?.makeFirstResponder(formatted ? preview : input)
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
