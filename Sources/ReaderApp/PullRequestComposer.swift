import AppKit
import ReaderRendering

@MainActor
final class PullRequestComposer: NSStackView, NSTextFieldDelegate, NSTextViewDelegate {
    private let titleField = NSTextField()
    private let input = ReviewDraftTextView()
    private let preview = NSTextView()
    private let mode = NSSegmentedControl(
        labels: ["Markdown", gitHubReviewString("formatted")], trackingMode: .selectOne, target: nil, action: nil)
    private lazy var editor = input.makeDraftScrollView()
    private lazy var output = preview.makeDraftScrollView()
    var onValidation: ((Bool) -> Void)?
    var title: String { titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: String { input.string }
    var valid: Bool { !title.isEmpty && title.count <= 256 && body.utf8.count <= 65_536 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        orientation = .vertical
        alignment = .leading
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
        addArrangedSubview(titleField)
        addArrangedSubview(mode)
        addArrangedSubview(editor)
        addArrangedSubview(output)
        for view in [titleField, editor, output] as [NSView] {
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        output.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        output.isHidden = true
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func display(_ draft: PushedPullRequest) {
        titleField.stringValue = draft.head
        isHidden = false
        titleField.selectText(nil)
    }

    func freeze() {
        titleField.isEditable = false
        input.isEditable = false
    }

    func controlTextDidChange(_ notification: Notification) { onValidation?(valid) }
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
