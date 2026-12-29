import AppKit
import ReaderRendering
import SwiftUI

@MainActor
final class GitHubReviewSheet: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private let client: GitHubReviewClient
    private let drafts: [ReviewDraft]
    let panel: PullRequestPanel
    private let account = NSTextField(labelWithString: "")
    private let picker = NSPopUpButton()
    private let pullTitle = NSTextField(labelWithString: "")
    private let scroll = ReviewScrollView()
    private let spacer = NSView()
    private let revise = NSButton(title: gitHubReviewString("editCopies"), target: nil, action: nil)
    private lazy var previewTools = NSStackView(views: [format, NSView(), revise, suggest])
    private var composer: GitHubCommentComposer?
    private var copies: GitHubCommentBatch?
    private var editor: NSView?
    private let branch = NSTextField(labelWithString: "")
    private let status = ReviewStatusLine(width: 530, outcomeIdentifier: "GitHubReviewOutcome")
    private let text = NSTextView()
    private let introduction = MarkdownComposerView(label: gitHubReviewString("Review summary"))
    private let pending = NSButton(checkboxWithTitle: gitHubReviewString("pendingOption"), target: nil, action: nil)
    private let format = NSSegmentedControl(
        labels: [gitHubReviewString("formatted"), "Markdown"], trackingMode: .selectOne, target: nil, action: nil)
    private let suggest = NSPopUpButton(frame: .zero, pullsDown: true)
    private let summary = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let action = ReviewSubmissionButton()
    private let cancel = NSButton(title: reviewString("Cancel"), target: nil, action: nil)
    private let open = NSButton(title: gitHubReviewString("Open on GitHub"), target: nil, action: nil)

    private var session: GitHubReviewClient.Session?
    private var preview: GitHubReviewPreview?
    private var preferredPull: GitHubReviewClient.Pull?
    private var created: [ReviewDraft]?
    private var task: Task<Void, Never>?
    // The session pins one account, repository and revision pair per PR.
    // Keep unsent wording local to its destination. Including unmatched
    // messages always requires a fresh choice on the new preview.
    private struct Draft {
        var introduction = ""
        var pending = false
        var suggestions = [GitHubReviewPreview.Suggestion]()
    }
    private var draftsByPull = [Int: Draft]()
    private var destination: Int?
    private var retryRead = false

    static func presentSelected(
        on parent: NSWindow, root: URL, drafts: [CommentItem], preferredPull: GitHubReviewClient.Pull? = nil,
        completion: ((GitHubReviewClient.Pull, Bool) -> Void)? = nil
    ) {
        guard parent.attachedSheet == nil, !drafts.isEmpty else { return }
        let sheet = GitHubReviewSheet(client: GitHubReviewClient(root: root), drafts: [], items: drafts)
        sheet.preferredPull = preferredPull
        sheet.begin(on: parent) {
            if sheet.created != nil, let pull = sheet.selected { completion?(pull, sheet.pending.state == .on) }
        }
    }

    static func present(
        on parent: NSWindow, root: URL, drafts: [ReviewDraft], preferredPull: GitHubReviewClient.Pull? = nil,
        completion: @escaping ([ReviewDraft], Bool) -> Void
    ) {
        let sheet = GitHubReviewSheet(client: GitHubReviewClient(root: root), drafts: drafts)
        sheet.preferredPull = preferredPull
        sheet.begin(on: parent) {
            if let created = sheet.created { completion(created, sheet.pending.state == .on) }
        }
    }

    init(client: GitHubReviewClient, drafts: [ReviewDraft], items: [CommentItem]? = nil) {
        self.client = client
        self.drafts = drafts
        panel = PullRequestPanel(
            contentRect: NSRect(x: 0, y: 0, width: 570, height: 210),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.title = gitHubReviewString("Prepare GitHub Review")
        pullTitle.lineBreakMode = .byTruncatingTail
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
        summary.action = #selector(changeSummary)
        summary.isEnabled = false
        pending.state = .off
        pending.target = self
        pending.action = #selector(showPayload)
        pending.isEnabled = false
        introduction.heading = gitHubReviewString("Review summary")
        introduction.placeholder = gitHubReviewString("introduction")
        introduction.onChange = { [weak self] _ in self?.showPayload() }
        introduction.heightAnchor.constraint(equalToConstant: 120).isActive = true
        introduction.isEnabled = false
        format.selectedSegment = 0
        format.target = self
        format.action = #selector(showPayload)
        format.setAccessibilityLabel(gitHubReviewString("Review preview"))
        format.isEnabled = false
        suggest.isHidden = true
        revise.isHidden = items == nil
        revise.target = self
        revise.action = #selector(editCopies)
        action.title = gitHubReviewString("submit")
        action.bezelColor = .controlAccentColor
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

        let buttons = ReviewSheetLayout.footer(leading: [open], cancel: cancel, primary: action)
        let stack = NSStackView(views: [account, picker, pullTitle, branch, status, summary, spacer])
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
        let messageHeight: CGFloat = 120
        if let items {
            let composer = GitHubCommentComposer(items: items)
            self.composer = composer
            composer.didEdit = { [weak self] in self?.updatePreviewAvailability() }
            let editor = NSHostingView(rootView: GitHubOutgoingComments(composer: composer))
            editor.sizingOptions = []
            editor.isHidden = true
            editor.setContentHuggingPriority(.defaultLow, for: .vertical)
            stack.addArrangedSubview(editor)
            editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 238).isActive = true
            self.editor = editor
        }
        stack.addArrangedSubview(scroll)
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: messageHeight).isActive = true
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
    private func updatePresentation(editing: Bool, composing: Bool = false) {
        editor?.isHidden = !composing
        account.isHidden = session == nil
        picker.isHidden = !picker.isEnabled
        pullTitle.stringValue = selected.map { "#\($0.number)  \($0.title)" } ?? ""
        pullTitle.toolTip = pullTitle.stringValue
        pullTitle.isHidden = picker.isEnabled || selected == nil
        branch.isHidden = selected == nil
        let needsSummary = editing && preview?.comments.isEmpty == true && summary.state != .on
        introduction.isHidden = !editing || needsSummary
        pending.isHidden = !editing || needsSummary
        summary.isHidden = !editing || (preview?.unmatched.isEmpty ?? true)
        previewTools.isHidden = !editing || (needsSummary && revise.isHidden && suggest.isHidden)
        action.isHidden = !composing && (!editing || !action.isEnabled)
        scroll.isHidden = preview == nil || needsSummary
        spacer.isHidden = !scroll.isHidden || composing
        // One reply needs a message field, not a full list of comments.
        // Size when entering this step, leaving typing and resizing alone.
        let compact = scroll.isHidden && (!composing || composer?.items.count == 1)
        let compactHeight = max(210, compact ? panel.contentView?.fittingSize.height ?? 0 : 0)
        panel.contentMinSize = NSSize(width: 540, height: compact ? compactHeight : 510)
        let size = panel.contentLayoutRect.size
        if compact || size.height < 540 {
            panel.setContentSize(NSSize(width: size.width, height: compact ? compactHeight : 540))
        }
    }

    func begin(on parent: NSWindow, completion: @escaping () -> Void) {
        parent.beginSheet(panel) { [self] _ in
            task?.cancel()
            completion()
        }
        discover()
    }

    private func discover() {
        action.isHidden = true
        action.isEnabled = false
        status.working(
            composer == nil
                ? gitHubReviewString("Finding pull requests for this commit…") : pullRequestString("loading"))
        task = Task {
            do {
                let session: GitHubReviewClient.Session
                if composer != nil {
                    session = try await client.commentDestinations(preferred: preferredPull)
                } else {
                    session = try await client.discover(preferred: preferredPull)
                }
                guard !Task.isCancelled else { return }
                self.session = session
                account.stringValue = "\(session.repository) · @\(session.login)"
                account.toolTip = account.stringValue
                let choose = session.pulls.count > 1
                if choose {
                    picker.addItem(withTitle: gitHubReviewString("choosePull"))
                    picker.lastItem?.isEnabled = false
                }
                for pull in session.pulls {
                    picker.addItem(withTitle: "#\(pull.number)  \(pull.title)")
                    picker.lastItem?.tag = pull.number
                }
                if choose {
                    picker.isEnabled = true
                    status.message = gitHubReviewString(composer == nil ? "multiplePulls" : "choosePull")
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
        guard let pull = selected else { return }
        if let destination {
            guard panel.beginReviewAction() else {
                picker.selectItem(withTag: destination)
                return
            }
            draftsByPull[destination, default: Draft()].introduction = introduction.string
            draftsByPull[destination, default: Draft()].pending = pending.state == .on
        }
        destination = pull.number
        retryRead = false
        let draft = draftsByPull[pull.number] ?? Draft()
        branch.stringValue = "\(pull.head.ref) → \(pull.base.ref) · \(pull.head.sha.prefix(12))"
        branch.toolTip = "\(pull.head.ref)  \(pull.head.sha)\n\(pull.base.ref)  \(pull.base.sha)"
        picker.toolTip = picker.titleOfSelectedItem
        open.isHidden = false
        preview = nil
        introduction.string = draft.introduction
        pending.state = draft.pending ? .on : .off
        introduction.isEnabled = false
        pending.isEnabled = false
        format.isEnabled = false
        suggest.isHidden = true
        text.string = ""
        summary.state = .off
        summary.isEnabled = false
        action.isEnabled = false
        picker.isEnabled = false
        if let composer {
            composer.select(pull.number)
            editCopies()
        } else {
            loadPreview()
        }
    }

    @objc private func editCopies() {
        guard editor != nil else { return }
        preview = nil
        copies = nil
        summary.state = .off
        picker.isEnabled = (session?.pulls.count ?? 0) > 1
        status.message = gitHubReviewString("copyHelp")
        action.title = gitHubReviewString("Review preview")
        updatePresentation(editing: false, composing: true)
        updatePreviewAvailability()
    }

    private func updatePreviewAvailability() {
        guard let composer, editor?.isHidden == false else { return }
        action.isEnabled = composer.batch.canPreview
        action.toolTip = action.isEnabled ? nil : gitHubReviewString("fillCopies")
    }

    private func beginRevisionCheck(_ activity: String) {
        picker.isEnabled = false
        action.isEnabled = false
        // A browser failure must never replace a delivery status in progress.
        open.isEnabled = false
        status.working(activity)
        updatePresentation(editing: false)
    }

    private func loadPreview() {
        guard let pull = selected, let session else { return }
        let batch = composer?.batch
        if batch?.canPreview == false {
            status.report(gitHubReviewString("fillCopies"))
            return
        }
        beginRevisionCheck(gitHubReviewString("Checking the pull request diff…"))
        task = Task {
            defer { open.isEnabled = true }
            do {
                var result = try await client.preview(drafts, pull: pull, session: session, copies: batch)
                guard !Task.isCancelled else { return }
                result.restore(draftsByPull[pull.number]?.suggestions ?? [])
                preview = result
                copies = batch
                summary.title = String(format: gitHubReviewString("includeSummary"), result.unmatched.count)
                updateSuggestions()
                editPreview(result)
            } catch { failure(error) }
        }
    }

    private func editPreview(_ preview: GitHubReviewPreview) {
        picker.isEnabled = (session?.pulls.count ?? 0) > 1
        summary.isEnabled = !preview.unmatched.isEmpty
        for control in [pending, format, suggest, revise] { control.isEnabled = true }
        introduction.isEnabled = true
        changeSummary()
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
        guard let preview, suggest.isEnabled, action.isEnabled, let destination else { return }
        let editor = GitHubSuggestionEditor(preview: preview, index: sender.tag)
        editor.present(on: panel) { [weak self] edited in
            guard let self, self.destination == destination else { return }
            draftsByPull[destination, default: Draft()].suggestions = edited.suggestions
            self.preview = edited
            updateSuggestions()
            showPayload()
        }
    }

    private var outgoing: GitHubReviewPreview.Payload? {
        preview?.payload(
            includeSummary: summary.state == .on, submit: pending.state == .off,
            introduction: introduction.string)
    }

    @objc private func changeSummary() {
        showPayload()
        updatePresentation(editing: true)
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    @objc private func showPayload() {
        guard let preview, pending.isEnabled else { return }
        let payload = outgoing
        let submit = pending.state == .off
        action.title = gitHubReviewString(submit ? "submit" : "Create Pending Review")
        if payload == nil {
            status.report(gitHubReviewString(preview.unmatched.isEmpty ? "noFeedback" : "noLines"))
        } else {
            status.message = gitHubReviewString(submit ? "submitHelp" : "previewHelp")
        }
        format.isHidden = payload == nil
        if let payload, format.selectedSegment == 0 {
            let result = NSMutableAttributedString()
            func append(_ location: String, _ body: String, labelled: Bool = false) {
                let separator = result.length == 0 ? "" : "\n\n"
                result.append(
                    NSAttributedString(
                        string: separator + location + "\n",
                        attributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
                result.append(Self.formattedBody(body, labelled: labelled))
            }
            if let body = payload.body { append(gitHubReviewString("Review summary"), body) }
            for item in payload.comments { append(item.location, item.body, labelled: copies == nil) }
            text.textStorage?.setAttributedString(result)
        } else {
            text.string = payload?.text ?? ""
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

    private static let firstStrong = try? NSRegularExpression(pattern: #"(\p{bc=L})|[\p{bc=R}\p{bc=AL}]"#)

    static func formattedBody(_ body: String, labelled: Bool) -> NSAttributedString {
        let raw = NSAttributedString(
            string: body, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.textColor])
        let rendered = AssistantMarkdown.render(raw)
        // A localized intent and a comment share only the first line. Embed the comment
        // in its own reading direction so punctuation stays with it, without inserting
        // control characters into selectable text or changing the Markdown we send.
        guard labelled else { return rendered }
        let text = rendered.string
        let end = text.firstIndex(where: \.isNewline) ?? text.endIndex
        guard let separator = text.range(of: " — ", range: text.startIndex..<end) else { return rendered }
        let range = NSRange(separator.upperBound..<end, in: text)
        guard let match = firstStrong?.firstMatch(in: text, range: range) else { return rendered }
        let direction: NSWritingDirection = match.range(at: 1).location == NSNotFound ? .rightToLeft : .leftToRight
        let result = NSMutableAttributedString(attributedString: rendered)
        result.addAttribute(.writingDirection, value: [NSNumber(value: direction.rawValue)], range: range)
        return result
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        if validateMenuItem(sender) { text.performTextFinderAction(sender) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(findInDocument(_:)) else { return true }
        return !text.string.isEmpty && text.allowsFindAction(item)
    }

    @objc private func confirm() {
        guard action.isEnabled, !action.isHidden, panel.beginReviewAction() else { return }
        if retryRead {
            retryRead = false
            if session == nil { discover() } else { loadPreview() }
            return
        }
        if editor?.isHidden == false {
            loadPreview()
            return
        }
        let includeSummary = summary.state == .on
        guard let pull = selected, let session, action.isEnabled, let preview,
            let payload = outgoing
        else { return }
        let selectedDrafts = preview.selectedDrafts(includeSummary: includeSummary)
        summary.isEnabled = false
        pending.isEnabled = false
        introduction.isEnabled = false
        format.isEnabled = false
        suggest.isEnabled = false
        revise.isEnabled = false
        // Keep the approved preview visible as the receipt. The controls that
        // could change it no longer have a purpose, even on a slow connection.
        beginRevisionCheck(gitHubReviewString("Checking the current revision…"))
        task = Task {
            defer { open.isEnabled = true }
            do {
                let review = try await client.create(
                    payload, pull: pull, session: session, drafts: selectedDrafts, copies: copies
                ) {
                    [self] in
                    // Escape still cancels local and remote checks. Once the request
                    // leaves this Mac we need GitHub's answer before dismissing.
                    try Task.checkCancellation()
                    guard panel.sheetParent != nil else { throw CancellationError() }
                    cancel.isEnabled = false
                    cancel.isHidden = true
                    status.working(gitHubReviewString(payload.event == nil ? "savingDraft" : "sendingReview"))
                }
                record(payload.event == nil ? .pending : .sent, drafts: selectedDrafts, review: review)
                created = selectedDrafts
                status.report(gitHubReviewString(payload.event == nil ? "created" : "submitted"), outcome: .confirmed)
                updatePresentation(editing: false)
                cancel.title = gitHubReviewString("Done")
                cancel.isHidden = false
                cancel.isEnabled = true
            } catch {
                if error as? GitHubReviewError == .uncertain {
                    record(.unconfirmed, drafts: selectedDrafts)
                }
                failure(error)
            }
        }
    }

    private func record(_ state: GitHubReviewReceipt.State, drafts: [ReviewDraft], review: Int? = nil) {
        guard let session, let selected else { return }
        let originals =
            copies?.items
            ?? drafts.map {
                CommentItem(url: $0.url, note: $0.note, path: $0.path(in: client.root))
            }
        GitHubReviewReceipt.Session.shared.record(
            items: originals, sent: drafts, root: client.root, repository: session.repository, number: selected.number,
            state: state, review: review)
    }

    private func failure(_ error: Error) {
        guard !Task.isCancelled else { return }
        let reason = error as? GitHubReviewError ?? .cannotRead
        introduction.isEnabled = false
        pending.isEnabled = false
        format.isEnabled = false
        suggest.isEnabled = false
        if reason == .stale {
            preview = nil
            text.string = ""
        }
        let message = reason.message(for: selected?.number ?? preferredPull?.number)
        action.isEnabled = false
        cancel.isHidden = false
        cancel.isEnabled = true
        picker.isEnabled = (session?.pulls.count ?? 0) > 1 && reason != .uncertain
        summary.isEnabled = false
        let retry = GitHubReviewError.retryableReadMessage(error) != nil
        if !retry, composer != nil, selected != nil, reason != .uncertain, reason != .stale, reason != .pending {
            editCopies()
            status.report(message)
            return
        }
        if reason == .rejected, let preview {
            // GitHub answered, so nothing was sent. Keep the review and its introduction editable.
            editPreview(preview)
            status.report(message)
            return
        }
        status.report(message)
        if retry {
            // A retry only reads the PR. Show the checked preview again
            // before a separate confirmation, even after a preflight error.
            retryRead = true
            summary.state = .off
            preview = nil
            text.string = ""
            updatePresentation(editing: false)
            action.title = pullRequestString("retry")
            action.isEnabled = true
            action.isHidden = false
            panel.makeFirstResponder(action)
            return
        }
        if !picker.isEnabled { cancel.title = gitHubReviewString("Done") }
        updatePresentation(editing: false)
    }

    @objc private func openGitHub() {
        guard open.isEnabled, let pull = selected, let session,
            let url = URL(string: "https://github.com/\(session.repository)/pull/\(pull.number)/files")
        else { return }
        panel.openGitHubPage(url)
    }

    @objc private func close() {
        guard cancel.isEnabled, panel.attachedSheet == nil else { return }
        task?.cancel()
        panel.sheetParent?.endSheet(panel)
    }
}
