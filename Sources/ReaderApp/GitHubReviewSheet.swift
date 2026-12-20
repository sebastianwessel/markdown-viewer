import AppKit

@MainActor
final class GitHubReviewSheet: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private let client: GitHubReviewClient
    private let drafts: [ReviewDraft]
    let panel: NSPanel
    private let account = NSTextField(labelWithString: "")
    private let picker = NSPopUpButton()
    private let branch = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator.smallSpinner()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let text = NSTextView()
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
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 470),
            styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.title = gitHubReviewString("Prepare GitHub Review")
        let root = NSView()
        panel.contentView = root
        status.preferredMaxLayoutWidth = 460
        status.isSelectable = true
        account.lineBreakMode = .byTruncatingMiddle
        branch.lineBreakMode = .byTruncatingMiddle
        account.font = .systemFont(ofSize: 13, weight: .semibold)
        branch.textColor = .secondaryLabelColor
        branch.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        picker.setAccessibilityLabel(gitHubReviewString("Pull request"))
        picker.cell?.lineBreakMode = .byTruncatingTail
        picker.target = self
        picker.action = #selector(selectPull)
        picker.isEnabled = false
        picker.autoenablesItems = false
        summary.isHidden = true
        summary.target = self
        summary.action = #selector(showPayload)
        summary.isEnabled = false
        action.title = gitHubReviewString("Create Pending Review")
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

        let buttons = NSStackView(views: [open, NSView(), progress, cancel, action])
        buttons.spacing = 8
        let stack = NSStackView(views: [account, picker, branch, status])
        stack.orientation = .vertical
        stack.detachesHiddenViews = false
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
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
        stack.addArrangedSubview(scroll)
        stack.addArrangedSubview(summary)
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        stack.addArrangedSubview(buttons)
        for view in stack.arrangedSubviews {
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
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
        text.string = ""
        summary.state = .off
        summary.isEnabled = false
        summary.isHidden = true
        action.isEnabled = false
        picker.isEnabled = false
        status.stringValue = gitHubReviewString("Checking the pull request diff…")
        progress.indicate(status.stringValue)
        task = Task {
            do {
                let result = try await client.preview(drafts, pull: pull, session: session)
                guard !Task.isCancelled else { return }
                progress.indicate(nil)
                preview = result
                picker.isEnabled = session.pulls.count > 1
                summary.isHidden = result.unmatched.isEmpty
                summary.isEnabled = !result.unmatched.isEmpty
                summary.title = String(format: gitHubReviewString("includeSummary"), result.unmatched.count)
                status.stringValue = gitHubReviewString("previewHelp")
                showPayload()
            } catch { failure(error) }
        }
    }

    @objc private func showPayload() {
        guard let preview else { return }
        let payload = preview.payload(includeSummary: summary.state == .on)
        text.string = payload?.text ?? gitHubReviewString(preview.unmatched.isEmpty ? "noFeedback" : "noLines")
        text.scrollRangeToVisible(NSRange(location: 0, length: 0))
        action.isEnabled = payload != nil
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
            let payload = preview.payload(includeSummary: includeSummary)
        else { return }
        let selectedDrafts = preview.selectedDrafts(includeSummary: includeSummary)
        picker.isEnabled = false
        summary.isEnabled = false
        action.isEnabled = false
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
                status.stringValue = gitHubReviewString("created")
                action.isHidden = true
                cancel.title = gitHubReviewString("Done")
                cancel.isEnabled = true
            } catch { failure(error) }
        }
    }

    private func failure(_ error: Error) {
        guard !Task.isCancelled else { return }
        progress.indicate(nil)
        let reason = error as? GitHubReviewError ?? .cannotRead
        if reason == .stale {
            preview = nil
            text.string = ""
            summary.isHidden = true
        }
        status.stringValue = reason.message(for: selected?.number ?? preferredPull?.number)
        action.isEnabled = false
        cancel.isEnabled = true
        picker.isEnabled = (session?.pulls.count ?? 0) > 1 && reason != .uncertain
        summary.isEnabled = false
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
