import AppKit
import ReaderRendering

@MainActor
final class GitHubReviewSheet: NSObject, NSWindowDelegate, NSMenuItemValidation, NSTextFieldDelegate {
    private let client: GitHubReviewClient
    private let drafts: [ReviewDraft]
    let panel: NSPanel
    private let account = NSTextField(labelWithString: "")
    private let picker = NSPopUpButton()
    private let pullTitle = NSTextField(labelWithString: "")
    private let scroll = ReviewScrollView()
    private let spacer = NSView()
    private lazy var previewTools = NSStackView(views: [format, NSView(), suggest])
    private let branch = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator.smallSpinner()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let text = NSTextView()
    private let introduction = NSTextField()
    private let pending = NSButton(checkboxWithTitle: gitHubReviewString("pendingOption"), target: nil, action: nil)
    private let format = NSSegmentedControl(
        labels: [gitHubReviewString("formatted"), "Markdown"], trackingMode: .selectOne, target: nil, action: nil)
    private let suggest = NSPopUpButton(frame: .zero, pullsDown: true)
    private let summary = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let action = NSButton(title: "", target: nil, action: nil)
    private let cancel = NSButton(title: reviewString("Cancel"), target: nil, action: nil)
    private let open = NSButton(title: gitHubReviewString("Open on GitHub"), target: nil, action: nil)

    private var session: GitHubReviewClient.Session?
    private var preview: GitHubReviewPreview?
    private var preferredPull: GitHubReviewClient.Pull?
    private var created: [ReviewDraft]?
    private var task: Task<Void, Never>?

    static func present(
        on parent: NSWindow, root: URL, drafts: [ReviewDraft], preferredPull: GitHubReviewClient.Pull? = nil,
        completion: @escaping ([ReviewDraft]) -> Void
    ) {
        let sheet = GitHubReviewSheet(client: GitHubReviewClient(root: root), drafts: drafts)
        sheet.preferredPull = preferredPull
        sheet.begin(on: parent) { if let created = sheet.created { completion(created) } }
    }

    init(client: GitHubReviewClient, drafts: [ReviewDraft]) {
        self.client = client
        self.drafts = drafts
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 570, height: 210),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.title = gitHubReviewString("Prepare GitHub Review")
        pullTitle.lineBreakMode = .byTruncatingTail
        status.preferredMaxLayoutWidth = 530
        status.isSelectable = true
        account.lineBreakMode = .byTruncatingMiddle
        branch.lineBreakMode = .byTruncatingMiddle
        account.font = ReviewSheetLayout.headingFont
        branch.textColor = .secondaryLabelColor
        branch.font = ReviewSheetLayout.pathFont
        picker.setAccessibilityLabel(gitHubReviewString("Pull request"))
        picker.cell?.lineBreakMode = .byTruncatingTail
        picker.target = self
        picker.action = #selector(selectPull)
        picker.isEnabled = false
        picker.autoenablesItems = false
        summary.target = self
        summary.action = #selector(showPayload)
        summary.isEnabled = false
        pending.state = .off
        pending.target = self
        pending.action = #selector(showPayload)
        pending.isEnabled = false
        introduction.placeholderString = gitHubReviewString("introduction")
        introduction.setAccessibilityLabel(gitHubReviewString("Review summary"))
        introduction.delegate = self
        introduction.isEnabled = false
        format.selectedSegment = 0
        format.target = self
        format.action = #selector(showPayload)
        format.setAccessibilityLabel(gitHubReviewString("Review preview"))
        format.isEnabled = false
        suggest.isHidden = true
        action.title = gitHubReviewString("submit")
        action.isEnabled = false
        action.target = self
        action.action = #selector(confirm)
        action.keyEquivalent = "\r"
        action.keyEquivalentModifierMask = [.command]
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        open.target = self
        open.action = #selector(openGitHub)
        open.isHidden = true

        let buttons = ReviewSheetLayout.footer(
            leading: [open], progress: progress, cancel: cancel, primary: action)
        let stack = NSStackView(views: [account, picker, pullTitle, branch, status, spacer])
        ReviewSheetLayout.install(stack, in: panel)
        text.isEditable = false
        text.isSelectable = true
        text.usesFindBar = true
        text.isRichText = false
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = .width
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.font = .systemFont(ofSize: 13)
        text.setAccessibilityLabel(gitHubReviewString("Review preview"))
        scroll.documentView = text
        stack.addArrangedSubview(introduction)
        stack.addArrangedSubview(previewTools)
        stack.addArrangedSubview(scroll)
        stack.addArrangedSubview(summary)
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        stack.addArrangedSubview(pending)
        stack.addArrangedSubview(buttons)
        for view in stack.arrangedSubviews {
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        updatePresentation(editing: false)
    }

    // Only offer a choice when there's more than one target. Keep the final
    // payload readable after a submission, without leaving an inactive form.
    private func updatePresentation(editing: Bool) {
        account.isHidden = session == nil
        picker.isHidden = !picker.isEnabled
        pullTitle.stringValue = selected.map { "#\($0.number)  \($0.title)" } ?? ""
        pullTitle.toolTip = pullTitle.stringValue
        pullTitle.isHidden = picker.isEnabled || selected == nil
        branch.isHidden = selected == nil
        introduction.isHidden = !editing
        pending.isHidden = !editing
        summary.isHidden = !editing || (preview?.unmatched.isEmpty ?? true)
        previewTools.isHidden = !editing
        action.isHidden = !editing
        scroll.isHidden = preview == nil
        spacer.isHidden = !scroll.isHidden
        let compact = scroll.isHidden
        panel.contentMinSize = NSSize(width: 540, height: compact ? 210 : 510)
        let size = panel.contentLayoutRect.size
        if compact || size.height < 540 {
            panel.setContentSize(NSSize(width: size.width, height: compact ? 210 : 540))
        }
    }

    func begin(on parent: NSWindow, completion: @escaping () -> Void) {
        parent.beginSheet(panel) { [self] _ in
            task?.cancel()
            completion()
        }
        status.stringValue = gitHubReviewString("Finding pull requests for this commit…")
        progress.indicate(status.stringValue)
        task = Task {
            do {
                let session = try await client.discover(preferred: preferredPull)
                guard !Task.isCancelled else { return }
                self.session = session
                account.stringValue = "\(session.repository) · @\(session.login)"
                account.toolTip = account.stringValue
                if session.pulls.count > 1 {
                    picker.addItem(withTitle: gitHubReviewString("choosePull"))
                    picker.lastItem?.isEnabled = false
                }
                for pull in session.pulls {
                    picker.addItem(withTitle: "#\(pull.number)  \(pull.title)")
                    picker.lastItem?.tag = pull.number
                }
                if session.pulls.count > 1 {
                    progress.indicate(nil)
                    picker.isEnabled = true
                    status.stringValue = gitHubReviewString("multiplePulls")
                    updatePresentation(editing: false)
                    panel.makeFirstResponder(picker)
                    return
                }
                selectPull()
            } catch { failure(error) }
        }
    }

    private var selected: GitHubReviewClient.Pull? {
        guard let number = picker.selectedItem?.tag else { return nil }
        return session?.pulls.first { $0.number == number }
    }

    @objc private func selectPull() {
        guard let pull = selected, let session else { return }
        branch.stringValue = "\(pull.head.ref) → \(pull.base.ref) · \(pull.head.sha.prefix(12))"
        branch.toolTip = "\(pull.head.ref)  \(pull.head.sha)\n\(pull.base.ref)  \(pull.base.sha)"
        picker.toolTip = picker.titleOfSelectedItem
        open.isHidden = false
        preview = nil
        introduction.stringValue = ""
        introduction.isEnabled = false
        pending.isEnabled = false
        format.isEnabled = false
        suggest.isHidden = true
        text.string = ""
        summary.state = .off
        summary.isEnabled = false
        action.isEnabled = false
        picker.isEnabled = false
        status.stringValue = gitHubReviewString("Checking the pull request diff…")
        updatePresentation(editing: false)
        progress.indicate(status.stringValue)
        task = Task {
            do {
                let result = try await client.preview(drafts, pull: pull, session: session)
                guard !Task.isCancelled else { return }
                progress.indicate(nil)
                preview = result
                picker.isEnabled = session.pulls.count > 1
                summary.isEnabled = !result.unmatched.isEmpty
                summary.title = String(format: gitHubReviewString("includeSummary"), result.unmatched.count)
                introduction.isEnabled = true
                pending.isEnabled = true
                format.isEnabled = true
                suggest.isEnabled = true
                updateSuggestions()
                updatePresentation(editing: true)
                showPayload()
            } catch { failure(error) }
        }
    }

    private func updateSuggestions() {
        suggest.removeAllItems()
        suggest.addItem(withTitle: gitHubReviewString("suggest"))
        guard let preview else { return }
        for (index, comment) in preview.comments.enumerated() where preview.originalLines(at: index) != nil {
            let item = NSMenuItem(
                title: comment.location + " · " + comment.body.prefix(48),
                action: #selector(editSuggestion(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = preview.replacements[index] == nil ? .off : .on
            suggest.menu?.addItem(item)
        }
        suggest.isHidden = suggest.numberOfItems < 2
    }

    @objc private func editSuggestion(_ sender: NSMenuItem) {
        guard let preview, suggest.isEnabled, action.isEnabled else { return }
        let editor = GitHubSuggestionEditor(preview: preview, index: sender.tag)
        editor.present(on: panel) { [weak self] edited in
            self?.preview = edited
            self?.updateSuggestions()
            self?.showPayload()
        }
    }

    func controlTextDidChange(_ notification: Notification) { showPayload() }

    private var outgoing: GitHubReviewPreview.Payload? {
        preview?.payload(
            includeSummary: summary.state == .on, submit: pending.state == .off,
            introduction: introduction.stringValue)
    }

    @objc private func showPayload() {
        guard let preview, pending.isEnabled else { return }
        let payload = outgoing
        let submit = pending.state == .off
        action.title = gitHubReviewString(submit ? "submit" : "Create Pending Review")
        status.stringValue = gitHubReviewString(submit ? "submitHelp" : "previewHelp")
        if let payload, format.selectedSegment == 0 {
            let result = NSMutableAttributedString()
            func append(_ location: String, _ body: String) {
                let separator = result.length == 0 ? "" : "\n\n"
                result.append(
                    NSAttributedString(
                        string: separator + location + "\n",
                        attributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
                let raw = NSAttributedString(
                    string: body,
                    attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.textColor])
                result.append(AssistantMarkdown.render(raw))
            }
            if let body = payload.body { append(gitHubReviewString("Review summary"), body) }
            for item in payload.comments { append(item.location, item.body) }
            text.textStorage?.setAttributedString(result)
        } else {
            text.string = payload?.text ?? gitHubReviewString(preview.unmatched.isEmpty ? "noFeedback" : "noLines")
            text.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            text.textColor = .textColor
        }
        text.scrollRangeToVisible(NSRange(location: 0, length: 0))
        action.isEnabled = payload != nil
        if action.isEnabled {
            action.keyEquivalent = "\r"
            action.keyEquivalentModifierMask = [.command]
        }
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        if validateMenuItem(sender) { text.performTextFinderAction(sender) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(findInDocument(_:)) else { return true }
        return !text.string.isEmpty && text.allowsFindAction(item)
    }

    @objc private func confirm() {
        let includeSummary = summary.state == .on
        guard let pull = selected, let session, action.isEnabled, let preview,
            let payload = outgoing
        else { return }
        let selectedDrafts = preview.selectedDrafts(includeSummary: includeSummary)
        picker.isEnabled = false
        summary.isEnabled = false
        action.isEnabled = false
        pending.isEnabled = false
        introduction.isEnabled = false
        format.isEnabled = false
        suggest.isEnabled = false
        status.stringValue = gitHubReviewString("Checking the current revision…")
        progress.indicate(status.stringValue)
        task = Task {
            do {
                try await client.create(payload, pull: pull, session: session, drafts: selectedDrafts) { [self] in
                    // Escape still cancels local and remote checks. Once the request
                    // leaves this Mac we need GitHub's answer before dismissing.
                    try Task.checkCancellation()
                    guard panel.sheetParent != nil else { throw CancellationError() }
                    cancel.isEnabled = false
                }
                progress.indicate(nil)
                created = selectedDrafts
                status.stringValue = gitHubReviewString(payload.event == nil ? "created" : "submitted")
                updatePresentation(editing: false)
                cancel.title = gitHubReviewString("Done")
                cancel.isEnabled = true
            } catch { failure(error) }
        }
    }

    private func failure(_ error: Error) {
        guard !Task.isCancelled else { return }
        progress.indicate(nil)
        let reason = error as? GitHubReviewError ?? .cannotRead
        introduction.isEnabled = false
        pending.isEnabled = false
        format.isEnabled = false
        suggest.isEnabled = false
        if reason == .stale {
            preview = nil
            text.string = ""
        }
        status.stringValue = reason.message(for: selected?.number ?? preferredPull?.number)
        action.isEnabled = false
        cancel.isEnabled = true
        picker.isEnabled = (session?.pulls.count ?? 0) > 1 && reason != .uncertain
        summary.isEnabled = false
        if !picker.isEnabled { cancel.title = gitHubReviewString("Done") }
        updatePresentation(editing: false)
    }

    @objc private func openGitHub() {
        guard let pull = selected, let session,
            let url = URL(string: "https://github.com/\(session.repository)/pull/\(pull.number)/files")
        else { return }
        if !NSWorkspace.shared.open(url) { status.stringValue = pullRequestString("browser") }
    }

    @objc private func close() {
        guard cancel.isEnabled else { return }
        task?.cancel()
        panel.sheetParent?.endSheet(panel)
    }
}
