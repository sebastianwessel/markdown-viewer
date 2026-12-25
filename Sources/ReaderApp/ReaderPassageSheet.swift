import AppKit
import ReaderRendering

/// An excerpt can come from an older revision or a non-editable source.
/// Keep it selectable, separate from the only editable field, and inside
/// the window that asked for it.
@MainActor
final class ReaderPassageSheet: NSObject, NSTextViewDelegate {
    static func compare(
        _ items: [AssistantEvidence], in source: String, scope: ReviewAssistant.Scope, project: AssistantProject?,
        window: NSWindow
    ) {
        guard window.attachedSheet == nil,
            let view = comparisonView(items, in: source, scope: scope, project: project)
        else { return }
        ReaderPassageSheet(title: assistantString("Compare passages"), preview: view).present(in: window)
    }

    /// Keep a comparison intact: a stale third source can change the meaning of the first two.
    static func comparisonView(
        _ items: [AssistantEvidence], in source: String, scope: ReviewAssistant.Scope, project: AssistantProject?
    ) -> NSScrollView? {
        guard items.count >= 2 else { return nil }
        if scope == .project {
            guard let project, project.source.utf8.elementsEqual(source.utf8) else { return nil }
        }
        let content = NSMutableAttributedString()
        for item in items {
            guard item.sourceRange.length > 0, let range = Range(item.sourceRange, in: source),
                source[range].utf8.elementsEqual(item.quote.utf8)
            else { return nil }
            var title = String(format: overviewString("source"), item.number)
            let prefix: Substring?
            if scope == .project {
                guard let project, let file = project.sourceFile(for: item), let (_, local) = project.resolve(item),
                    let text = String(data: file.bytes, encoding: .utf8), let span = Range(local, in: text),
                    text[span].utf8.elementsEqual(item.quote.utf8)
                else { return nil }
                let name = project.displayName(file)
                title += " · " + (name.hasPrefix("/") ? file.url.lastPathComponent + file.revisionLabel : name)
                prefix = text[..<span.lowerBound]
            } else {
                title += " · " + assistantString(scope.rawValue)
                // A position in a patch, selected text or a thread is not a document line.
                prefix =
                    [.document, .draft, .current, .previous, .excerpt].contains(scope)
                    ? source[..<range.lowerBound] : nil
            }
            if let prefix {
                title += " · " + proposalReviewString("line", 1 + prefix.lazy.filter(\.isNewline).count)
            }
            if content.length > 0 { content.append(NSAttributedString(string: "\n\n")) }
            content.append(
                NSAttributedString(
                    string: title + "\n",
                    attributes: [.font: ReviewSheetLayout.headingFont, .foregroundColor: NSColor.secondaryLabelColor]))
            content.append(
                NSAttributedString(
                    string: item.quote,
                    attributes: [
                        .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
                    ]))
        }
        return preview(content, title: assistantString("Compare passages"))
    }

    @discardableResult
    static func showQuote(_ quote: String, title: String, in window: NSWindow?) -> Bool {
        guard let window, window.attachedSheet == nil else { return false }
        let view = preview(NSAttributedString(string: quote, attributes: bodyAttributes), title: title)
        ReaderPassageSheet(title: title, preview: view).present(in: window)
        return true
    }

    static func copyQuestion(
        _ body: String, about item: AssistantEvidence, name: String, in window: NSWindow,
        copy: @escaping (String) -> Bool = { text in
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            return NSPasteboard.general.setString(text, forType: .string)
        }
    ) {
        guard window.attachedSheet == nil else { return }
        let quote = preview(
            NSAttributedString(string: item.quote, attributes: bodyAttributes), title: name)
        let sheet = ReaderPassageSheet(
            title: assistantString("Ask author"), name: name, preview: quote,
            action: .copy(question: body, write: copy))
        sheet.present(in: window)
    }

    static func confirm(
        _ edit: AssistantFileEdit, name: String, in window: NSWindow, validate: @escaping () -> Bool,
        apply: @escaping () -> Void
    ) {
        let title = assistantString("Apply to the draft?")
        ReaderPassageSheet(
            title: title, name: name, preview: preview(wording(for: edit), title: title),
            action: .apply(validate: validate, apply)
        ).present(in: window)
    }

    private static var bodyAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor]
    }

    /// Build the preview from individual verified passages. A splice can
    /// contain private text between edits that is not part of the proposal.
    static func wording(for edit: AssistantFileEdit) -> NSAttributedString {
        let result = NSMutableAttributedString()
        func append(_ value: String, added: Bool) {
            if result.length > 0 { result.append(NSAttributedString(string: "\n\n")) }
            let heading = (added ? "+  " : "−  ") + suggestionString(added ? "after" : "before")
            let label = NSMutableAttributedString(
                string: heading + "\n",
                attributes: [.font: ReviewSheetLayout.headingFont, .foregroundColor: NSColor.secondaryLabelColor])
            label.addAttribute(
                .foregroundColor, value: added ? NSColor.systemGreen : NSColor.systemRed, range: NSRange(0..<1))
            result.append(label)
            result.append(NSAttributedString(string: value, attributes: bodyAttributes))
        }
        for (original, replacement) in edit.passages {
            append(original.quote, added: false)
            append(replacement, added: true)
        }
        return result
    }

    private static func preview(_ value: NSAttributedString, title: String) -> NSScrollView {
        let text = NSTextView()
        let scroll = text.makeReviewScrollView()
        text.isEditable = false
        text.isSelectable = true
        text.isAutomaticLinkDetectionEnabled = false
        text.setAccessibilityLabel(title)
        text.textStorage?.setAttributedString(value)
        return scroll
    }

    private enum Action {
        case done
        case apply(validate: () -> Bool, () -> Void)
        case copy(question: String, write: (String) -> Bool)
    }

    private let action: Action
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 360), styleMask: [.titled, .resizable],
        backing: .buffered, defer: true)
    private let primary = ReviewSubmissionButton()
    private let issue = NSTextField(wrappingLabelWithString: "")
    private var input: ReviewDraftTextView?
    private let preview: NSScrollView

    private init(title: String, name: String? = nil, preview: NSScrollView, action: Action = .done) {
        self.action = action
        self.preview = preview
        super.init()
        panel.title = title
        let heading = NSTextField(wrappingLabelWithString: title)
        heading.font = .preferredFont(forTextStyle: .headline)
        let stack = NSStackView(views: [heading])
        if let name {
            let path = NSTextField(labelWithString: name)
            path.lineBreakMode = .byTruncatingMiddle
            path.toolTip = name
            path.textColor = .secondaryLabelColor
            stack.addArrangedSubview(path)
            stack.setCustomSpacing(3, after: heading)
        }
        stack.addArrangedSubview(preview)
        let cancel = NSButton(title: assistantString("Cancel"), target: self, action: #selector(dismiss))
        cancel.keyEquivalent = "\u{1b}"
        primary.target = self
        primary.action = #selector(confirmAction)
        primary.bezelColor = .controlAccentColor
        switch action {
        case .done:
            cancel.isHidden = true
            primary.title = sidebarString("Done")
            primary.keyEquivalent = "\u{1b}"
        case .apply:
            primary.title = assistantString("Apply Edit")
            issue.stringValue = assistantString("Review the replacement. You can undo it before saving.")
            issue.textColor = .secondaryLabelColor
            stack.addArrangedSubview(issue)
        case .copy(let body, _):
            let field = ReviewDraftTextView()
            let editor = field.makeReviewScrollView()
            let label = NSTextField(labelWithString: assistantString("Question"))
            label.font = ReviewSheetLayout.headingFont
            stack.addArrangedSubview(label)
            stack.setCustomSpacing(5, after: label)
            stack.addArrangedSubview(editor)
            field.string = body
            field.setAccessibilityLabel(label.stringValue)
            field.delegate = self
            input = field
            editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 78).isActive = true
            editor.heightAnchor.constraint(equalTo: preview.heightAnchor).isActive = true
            primary.title = assistantString("Copy Question")
            primary.isEnabled = !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            issue.isHidden = true
            stack.addArrangedSubview(issue)
        }
        let actions = ReviewSheetLayout.footer(leading: [], cancel: cancel, primary: primary)
        stack.addArrangedSubview(actions)
        ReviewSheetLayout.install(stack, in: panel)
        for row in stack.arrangedSubviews {
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
        let width = max(actions.fittingSize.width + 2 * ReviewSheetLayout.insets.left, 400)
        // The file name and the Undo hint both change the height of the
        // controls. Account for them before allocating space to the text.
        let minimum = panel.contentView?.fittingSize.height ?? 0
        panel.contentMinSize = NSSize(width: width, height: input == nil ? minimum : max(355, minimum))
    }

    private func present(in host: NSWindow) {
        guard host.attachedSheet == nil else { return }
        let width = max(panel.contentMinSize.width, min(host.contentLayoutRect.width, 520))
        panel.setContentSize(NSSize(width: width, height: panel.contentMinSize.height))
        panel.contentView?.layoutSubtreeIfNeeded()
        // Reserve room for the controls first. Only the text areas grow,
        // sharing the space equally when a question accompanies a quote.
        let fields = [preview.documentView as? NSTextView, input].compactMap { $0 }
        let needed =
            fields.map { field in
                let inset = field.textContainerInset
                let padding = field.textContainer?.lineFragmentPadding ?? 0
                let measure = NSSize(
                    width: preview.contentSize.width - 2 * (inset.width + padding),
                    height: CGFloat.greatestFiniteMagnitude)
                let rect = field.attributedString().boundingRect(
                    with: measure, options: [.usesLineFragmentOrigin, .usesFontLeading])
                return ceil(rect.height + 2 * inset.height)
            }.max() ?? 0
        let extra = max(0, needed - preview.contentSize.height) * CGFloat(fields.count)
        let available = max(panel.contentMinSize.height, min(host.contentLayoutRect.height, 480))
        panel.setContentSize(NSSize(width: width, height: min(panel.contentMinSize.height + extra, available)))
        panel.initialFirstResponder = input ?? preview.documentView
        host.beginSheet(panel) { [self] response in
            if response == .OK, case .apply(_, let apply) = action { apply() }
        }
    }

    func textDidChange(_ notification: Notification) {
        guard let input else { return }
        primary.isEnabled = !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        issue.isHidden = true
    }

    @objc private func dismiss() {
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    private func showIssue(_ message: String) {
        issue.stringValue = message
        issue.textColor = .systemRed
        issue.isHidden = false
        NSAccessibility.post(
            element: issue, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    @objc private func confirmAction() {
        guard let host = panel.sheetParent, primary.isEnabled, input?.hasMarkedText() != true,
            panel.beginReviewAction()
        else { return }
        if case .apply(let validate, _) = action, !validate() {
            primary.isEnabled = false
            showIssue(overviewString("staleHint"))
            return
        }
        if case .copy(_, let write) = action {
            guard let input, !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard write(input.string) else {
                panel.makeFirstResponder(input)
                showIssue(assistantString("Could not copy the text."))
                return
            }
        }
        host.endSheet(panel, returnCode: .OK)
    }
}
