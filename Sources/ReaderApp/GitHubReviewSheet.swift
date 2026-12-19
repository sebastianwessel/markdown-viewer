import AppKit

@MainActor
final class GitHubReviewSheet: NSObject {
    private let client: GitHubReviewClient
    private let drafts: [ReviewDraft]?
    private let panel: NSPanel
    private let account = NSTextField(labelWithString: "")
    private let picker = NSPopUpButton()
    private let branch = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let text = NSTextView()
    private let summary = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let action = NSButton(title: "", target: nil, action: nil)
    private let cancel = NSButton(title: reviewString("Cancel"), target: nil, action: nil)
    private let open = NSButton(title: gitHubReviewString("Open on GitHub"), target: nil, action: nil)

    private var session: GitHubReviewClient.Session?
    private var preview: GitHubReviewPreview?
    private var comparison: GitComparisonBranch?
    private var created: [ReviewDraft]?
    private var task: Task<Void, Never>?

    static func chooseComparison(on parent: NSWindow, root: URL, completion: @escaping (GitComparisonBranch) -> Void) {
        let sheet = GitHubReviewSheet(client: GitHubReviewClient(root: root), drafts: nil)
        sheet.begin(on: parent) { if let branch = sheet.comparison { completion(branch) } }
    }

    static func present(
        on parent: NSWindow, root: URL, drafts: [ReviewDraft], completion: @escaping ([ReviewDraft]) -> Void
    ) {
        let sheet = GitHubReviewSheet(client: GitHubReviewClient(root: root), drafts: drafts)
        sheet.begin(on: parent) { if let created = sheet.created { completion(created) } }
    }

    init(client: GitHubReviewClient, drafts: [ReviewDraft]?) {
        self.client = client
        self.drafts = drafts
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: drafts == nil ? 238 : 470),
            styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.title = gitHubReviewString(drafts == nil ? "Review a Pull Request" : "Prepare GitHub Review")
        let root = NSView()
        panel.contentView = root
        status.preferredMaxLayoutWidth = 460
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
        summary.isHidden = true
        summary.target = self
        summary.action = #selector(showPayload)
        summary.isEnabled = false
        action.title = gitHubReviewString(drafts == nil ? "Compare" : "Create Pending Review")
        action.isEnabled = false
        action.target = self
        action.action = #selector(confirm)
        action.keyEquivalent = "\r"
        action.keyEquivalentModifierMask = drafts == nil ? [] : [.command]
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        open.target = self
        open.action = #selector(openGitHub)
        open.isHidden = true

        let buttons = NSStackView(views: [open, NSView(), cancel, action])
        buttons.spacing = 8
        let stack = NSStackView(views: [account, picker, branch, status])
        stack.orientation = .vertical
        stack.detachesHiddenViews = false
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        if drafts != nil {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .bezelBorder
            text.isEditable = false
            text.isSelectable = true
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
        } else {
            stack.addArrangedSubview(NSView())
        }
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
        task = Task {
            do {
                let session = try await client.discover()
                guard !Task.isCancelled else { return }
                self.session = session
                account.stringValue = "\(session.repository) · @\(session.login)"
                account.toolTip = account.stringValue
                for pull in session.pulls {
                    picker.addItem(withTitle: "#\(pull.number)  \(pull.title)")
                }
                selectPull()
            } catch { failure(error) }
        }
    }

    private var selected: GitHubReviewClient.Pull? {
        guard let pulls = session?.pulls, pulls.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return pulls[picker.indexOfSelectedItem]
    }

    @objc private func selectPull() {
        guard let pull = selected, let session else { return }
        branch.stringValue = "\(pull.head.ref) → \(pull.base.ref) · \(pull.head.sha.prefix(12))"
        branch.toolTip = "\(pull.head.ref)  \(pull.head.sha)\n\(pull.base.ref)  \(pull.base.sha)"
        picker.toolTip = picker.titleOfSelectedItem
        open.isHidden = false
        picker.isEnabled = true
        guard let drafts else {
            action.isEnabled = true
            status.stringValue = gitHubReviewString("compareHelp")
            return
        }
        preview = nil
        text.string = ""
        summary.state = .off
        summary.isEnabled = false
        summary.isHidden = true
        action.isEnabled = false
        picker.isEnabled = false
        status.stringValue = gitHubReviewString("Checking the pull request diff…")
        task = Task {
            do {
                let result = try await client.preview(drafts, pull: pull, session: session)
                guard !Task.isCancelled else { return }
                preview = result
                picker.isEnabled = true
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

    @objc private func confirm() {
        guard let pull = selected, let session, action.isEnabled else { return }
        let includeSummary = summary.state == .on
        let payload = preview?.payload(includeSummary: includeSummary)
        let selectedDrafts = preview?.selectedDrafts(includeSummary: includeSummary)
        picker.isEnabled = false
        summary.isEnabled = false
        action.isEnabled = false
        cancel.isEnabled = false
        status.stringValue = gitHubReviewString("Checking the current revision…")
        task = Task {
            do {
                if let payload, let selectedDrafts {
                    try await client.create(payload, pull: pull, session: session, drafts: selectedDrafts)
                    created = selectedDrafts
                    status.stringValue = gitHubReviewString("created")
                    action.isHidden = true
                    cancel.title = gitHubReviewString("Done")
                    cancel.isEnabled = true
                } else if drafts == nil {
                    comparison = try await client.comparison(pull, session: session)
                    close()
                }
            } catch { failure(error) }
        }
    }

    private func failure(_ error: Error) {
        guard !Task.isCancelled else { return }
        let reason = error as? GitHubReviewError ?? .cannotRead
        status.stringValue = reason.message
        action.isEnabled = false
        cancel.isEnabled = true
        picker.isEnabled = session != nil && reason != .uncertain
        summary.isEnabled = false
    }

    @objc private func openGitHub() {
        guard let pull = selected, let session,
            let url = URL(string: "https://github.com/\(session.repository)/pull/\(pull.number)/files")
        else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func close() {
        task?.cancel()
        panel.sheetParent?.endSheet(panel)
    }
}
