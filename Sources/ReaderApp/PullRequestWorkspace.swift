import AppKit
import SwiftUI

func pullRequestString(_ key: String) -> String {
    localized(key, table: "PullRequestWorkspace")
}

@MainActor
final class PullRequestWorkspace: NSObject, NSTextFieldDelegate, NSWindowDelegate, NSMenuItemValidation {
    enum Action: String {
        case open, create, comments
        var title: String { pullRequestString(rawValue) }
    }

    private enum CommentAction {
        case reveal(PullRequestComment.Anchor)
        case edit(PullRequestComment)
    }

    private enum Destination {
        case review(GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor?)
        case edit(PullRequestEdit)
    }

    private var action: Action
    private let client: GitHubReviewClient
    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 510, height: 224),
        styleMask: [.titled], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "")
    private let input = NSTextField()
    private let mode = NSSegmentedControl(
        labels: [pullRequestString("changesTab"), pullRequestString("commentsTab")],
        trackingMode: .selectOne, target: nil, action: nil)
    private let picker = NSPopUpButton(frame: .zero, pullsDown: true)
    private let detail = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator.smallSpinner()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let browser = NSButton(title: gitHubReviewString("Open on GitHub"), target: nil, action: nil)
    private let entry = NSStackView()
    private let preferredPull: GitHubReviewClient.Pull?
    private var repository: String?
    private var creation: PullRequestCreation?
    private var pushed: PushedPullRequest?
    private lazy var composer = PullRequestComposer(frame: .zero)
    private var creatingPull = false
    private var createdURL: URL?
    private let cancel = NSButton(title: reviewString("Cancel"), target: nil, action: nil)
    private var pulls = [GitHubReviewClient.Pull]()
    private var discovery: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var updatingThread = false
    private var destination: Destination?
    private var selectedPull: GitHubReviewClient.Pull?
    private var initialComments: PullRequestComments?
    var commentsUpdated: ((PullRequestTarget, PullRequestComments?) -> Void)?
    private var edited = false
    private let filter = NSSearchField()
    private let comments = NSHostingView<PullRequestCommentList?>(rootView: nil)
    private let replyDrafts = PullRequestReplyDrafts()
    private var commentsGeneration = UUID()
    private var canReveal = false
    private var editComment: ((PullRequestEdit) -> Void)?

    static func present(
        _ action: Action, on window: NSWindow, root: URL, preferredPull: GitHubReviewClient.Pull? = nil,
        selectedPull: GitHubReviewClient.Pull? = nil,
        initialComments: PullRequestComments? = nil,
        commentsUpdated: ((PullRequestTarget, PullRequestComments?) -> Void)? = nil,
        editComment: ((PullRequestEdit) -> Void)? = nil,
        showComment: ((GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor) -> Void)? = nil,
        compare: @escaping (GitComparisonBranch, GitHubReviewClient.Pull) -> Void
    ) {
        guard window.attachedSheet == nil else { return }
        let sheet = PullRequestWorkspace(
            action: action, client: GitHubReviewClient(root: root), preferredPull: preferredPull)
        sheet.selectedPull = selectedPull
        sheet.initialComments = initialComments
        sheet.commentsUpdated = commentsUpdated
        sheet.begin(on: window, canReveal: showComment != nil, editComment: editComment) { branch, pull, anchor in
            if let anchor {
                showComment?(branch, pull, anchor)
            } else {
                compare(branch, pull)
            }
        }
    }

    func begin(
        on window: NSWindow, canReveal: Bool = false, editComment: ((PullRequestEdit) -> Void)? = nil,
        completion: @escaping (GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor?) -> Void
    ) {
        self.canReveal = canReveal
        self.editComment = canReveal ? editComment : nil
        window.beginSheet(panel) { [self] _ in
            cancelTasks()
            switch destination {
            case .review(let branch, let pull, let anchor): completion(branch, pull, anchor)
            case .edit(let edit):
                // Wait until AppKit detaches the sheet before adding a tab.
                DispatchQueue.main.async { editComment?(edit) }
            case nil: break
            }
        }
        load()
    }

    init(action: Action, client: GitHubReviewClient, preferredPull: GitHubReviewClient.Pull? = nil) {
        self.action = action
        self.client = client
        self.preferredPull = preferredPull
        super.init()
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        comments.sizingOptions = []
        filter.isHidden = true
        filter.placeholderString = pullRequestString("filter")
        filter.setAccessibilityLabel(filter.placeholderString)
        filter.sendsSearchStringImmediately = true
        filter.target = self
        filter.action = #selector(filterComments)
        panel.title = action.title
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        heading.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingTail
        status.preferredMaxLayoutWidth = 470
        status.isSelectable = true
        input.placeholderString = pullRequestString("input")
        input.setAccessibilityLabel(pullRequestString("input"))
        input.delegate = self
        mode.selectedSegment = action == .comments ? 1 : 0
        mode.setAccessibilityLabel(gitHubReviewString("Pull request"))
        mode.target = self
        mode.action = #selector(changeMode)
        mode.isHidden = true
        picker.addItem(withTitle: pullRequestString("matches"))
        picker.isHidden = true
        // Long titles belong in the pull-down menu, never in the number field's space.
        picker.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
        picker.setAccessibilityLabel(pullRequestString("matches"))
        primary.target = self
        primary.action = #selector(confirm)
        primary.isEnabled = false
        browser.target = self
        browser.action = #selector(openGitHub)
        browser.isHidden = true
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [browser, NSView(), progress, cancel, primary])
        entry.orientation = .horizontal
        entry.addArrangedSubview(input)
        entry.addArrangedSubview(picker)
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        panel.contentView = root
        root.addSubview(stack)
        var rows: [NSView] = []
        if action == .create {
            rows.append(heading)
        } else {
            heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
            rows.append(NSStackView(views: [heading, mode]))
            rows.append(entry)
        }
        rows.append(contentsOf: [detail, status])
        if action == .create {
            rows.append(composer)
            composer.onValidation = { [weak self] valid in
                guard let self, !creatingPull, pushed != nil else { return }
                primary.isEnabled = valid
            }
        } else {
            rows.append(contentsOf: [filter, comments])
        }
        rows.append(buttons)
        for row in rows {
            stack.addArrangedSubview(row)
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
    }

    private func enablePrimary() {
        primary.isEnabled = true
        // AppKit can clear Return when mounting the disabled button.
        // Leave it to the search field while filtering loaded comments.
        primary.keyEquivalent = filter.isHidden ? "\r" : ""
    }

    private func load() {
        heading.stringValue = pullRequestString("loading")
        status.stringValue = ""
        detail.stringValue = ""
        detail.lineBreakMode = .byTruncatingTail
        detail.toolTip = nil
        primary.isEnabled = false
        primary.title = action == .open ? gitHubReviewString("Compare") : pullRequestString(action.rawValue + "Button")
        if action != .create {
            entry.isHidden = false
            panel.makeFirstResponder(input)
        }
        progress.indicate(heading.stringValue)
        discovery = Task {
            defer { if !Task.isCancelled { progress.indicate(nil) } }
            do {
                if action == .create {
                    let draft = try await client.preparePullRequest()
                    try Task.checkCancellation()
                    creation = draft
                    heading.stringValue = draft.repository
                    heading.toolTip = draft.repository
                    detail.stringValue = draft.branch
                    detail.toolTip = draft.branch
                    let verified = try? await client.preparePushedPullRequest()
                    try Task.checkCancellation()
                    guard let verified, verified.repository == draft.repository,
                        verified.head.utf8.elementsEqual(draft.branch.utf8)
                    else {
                        status.stringValue = pullRequestString("createHelp")
                        enablePrimary()
                        return
                    }
                    pushed = verified
                    heading.stringValue = "\(verified.repository) · @\(verified.login)"
                    heading.toolTip = heading.stringValue
                    detail.stringValue = "\(verified.head) → \(verified.base) · \(verified.headSHA.prefix(12))"
                    detail.toolTip = detail.stringValue
                    status.stringValue = pullRequestString("publishHelp")
                    panel.setContentSize(NSSize(width: 540, height: 440))
                    composer.display(verified)
                    primary.title = pullRequestString("publishPull")
                    primary.isEnabled = composer.valid
                    primary.keyEquivalent = "\r"
                    primary.keyEquivalentModifierMask = [.command]
                    return
                }
                let origin = try await client.origin()
                try Task.checkCancellation()
                repository = origin
                heading.stringValue = origin
                heading.toolTip = origin
                mode.isHidden = false
                if let selectedPull, !edited, action == .open {
                    self.selectedPull = nil
                    input.stringValue = "#\(selectedPull.number)"
                    updateSelection()
                    let target = try PullRequestTarget(input: input.stringValue, repository: origin)
                    lookup(target, listed: selectedPull)
                    return
                }
                if let preferredPull, !edited {
                    guard preferredPull.belongs(to: origin) else {
                        updateSelection()
                        showError(GitHubReviewError.stale)
                        return
                    }
                    input.stringValue = "#\(preferredPull.number)"
                    updateSelection()
                    showIdentity(preferredPull)
                    if action == .comments {
                        if let list = initialComments,
                            list.target.repository.caseInsensitiveCompare(origin) == .orderedSame,
                            list.pull.matches(preferredPull)
                        {
                            initialComments = nil
                            let target = try PullRequestTarget(input: "#\(list.target.number)", repository: origin)
                            var cached = PullRequestComments(
                                target: target, pull: list.pull, canCompare: list.canCompare,
                                isCheckedOut: list.isCheckedOut, items: list.items, login: list.login)
                            cached.setThreads(list.threads)
                            showComments(cached)
                            return
                        }
                        lookup(try PullRequestTarget(input: input.stringValue, repository: origin))
                        return
                    }
                } else {
                    updateSelection()
                    guard input.stringValue.isEmpty else { return }
                    detail.stringValue = pullRequestString("finding")
                }
                progress.indicate(pullRequestString("finding"))
                // HEAD is a convenience for suggestions, never a comparison endpoint.
                let head = try? await client.git(["rev-parse", "--verify", "HEAD^{commit}"])
                let available = try await client.openPulls(in: origin)
                try Task.checkCancellation()
                let matches = available.filter { $0.head.sha == head }
                pulls = matches + available.filter { $0.head.sha != head }
                for pull in pulls {
                    picker.addItem(withTitle: "#\(pull.number)  \(pull.title.prefix(72))")
                    picker.lastItem?.target = self
                    picker.lastItem?.action = #selector(pick(_:))
                    picker.lastItem?.tag = pull.number
                }
                picker.toolTip = pullRequestString("matches")
                if !edited && input.stringValue.isEmpty, matches.count == 1, let first = matches.first {
                    input.stringValue = "#\(first.number)"
                    input.selectText(nil)
                }
                updateSelection()
                if input.stringValue.isEmpty, matches.count > 1 {
                    status.stringValue = gitHubReviewString("multiplePulls")
                }
            } catch {
                guard !Task.isCancelled else { return }
                if repository == nil {
                    entry.isHidden = true
                    heading.stringValue = action.title
                    detail.stringValue = client.root.path
                    detail.lineBreakMode = .byTruncatingMiddle
                    detail.toolTip = client.root.path
                    primary.title = pullRequestString("retry")
                    enablePrimary()
                    showError(error)
                } else {
                    let reason = error as? GitHubReviewError ?? .cannotRead
                    if input.stringValue.isEmpty {
                        detail.stringValue = pullRequestString("manual")
                        showError(reason)
                    }
                }
            }
        }
    }

    @objc private func changeMode() {
        action = mode.selectedSegment == 0 ? .open : .comments
        panel.title = action.title
        updateSelection()
        if action == .comments { loadSelectedComments() }
    }

    @objc private func pick(_ item: NSMenuItem) {
        edited = true
        input.stringValue = "#\(item.tag)"
        updateSelection()
        if action == .comments { loadSelectedComments() }
    }

    private func loadSelectedComments() {
        guard let repository, let target = try? PullRequestTarget(input: input.stringValue, repository: repository)
        else { return }
        lookup(target)
    }

    func controlTextDidChange(_ notification: Notification) {
        edited = true
        updateSelection()
    }

    private func updateSelection() {
        guard let repository else { return }
        filter.isHidden = true
        filter.stringValue = ""
        comments.rootView = nil
        if panel.contentView?.frame.height ?? 0 > 224 {
            panel.setContentSize(NSSize(width: 510, height: 224))
        }
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        picker.isHidden = pulls.isEmpty
        primary.title = action == .open ? gitHubReviewString("Compare") : pullRequestString("commentsButton")
        primary.isEnabled = false
        browser.isHidden = true
        status.stringValue = action == .open ? gitHubReviewString("compareHelp") : pullRequestString("commentsHelp")
        detail.stringValue = pullRequestString("manual")
        detail.toolTip = nil
        guard !text.isEmpty else { return }
        do {
            let target = try PullRequestTarget(input: text, repository: repository)
            if let pull = pulls.first(where: { $0.number == target.number }) {
                picker.isHidden = pulls.count == 1
                showIdentity(pull)
            } else {
                detail.stringValue = "\(repository)#\(target.number)"
            }
            enablePrimary()
            browser.isHidden = false
        } catch { showError(error) }
    }

    private func showIdentity(_ pull: GitHubReviewClient.Pull) {
        detail.stringValue = "#\(pull.number) · \(pull.head.ref) → \(pull.base.ref) · \(pull.title)"
        detail.toolTip = detail.stringValue
    }

    private func showComments(_ list: PullRequestComments) {
        commentsUpdated?(list.target, list)
        mode.isEnabled = true
        input.isEnabled = true
        showIdentity(list.pull)
        picker.isEnabled = !pulls.isEmpty
        filter.isHidden = list.items.isEmpty
        primary.title = pullRequestString("refresh")
        enablePrimary()
        status.stringValue = list.help(canEdit: editComment != nil)
        guard !list.items.isEmpty else {
            comments.rootView = nil
            panel.setContentSize(NSSize(width: 510, height: 224))
            return
        }
        let availableHeight = (panel.sheetParent?.contentView?.bounds.height ?? 550) - 30
        panel.setContentSize(NSSize(width: 510, height: min(510, max(360, availableHeight))))
        comments.rootView = PullRequestCommentList(
            generation: commentsGeneration, drafts: replyDrafts, comments: list, canReveal: canReveal,
            open: { [weak self] url in
                if !NSWorkspace.shared.open(url) { self?.showError(PullRequestWorkspaceError.browser) }
            },
            reveal: { [weak self] anchor in
                guard let self, self.primary.isEnabled else { return }
                self.lookup(list.target, comment: (list, .reveal(anchor)))
            },
            edit: editComment == nil
                ? nil
                : { [weak self] item in
                    guard let self, primary.isEnabled else { return }
                    lookup(list.target, comment: (list, .edit(item)))
                },
            reply: { [weak self] item, body in
                self?.updateThread(item, in: list, reply: body)
            },
            changeResolution: { [weak self] item in
                self?.updateThread(item, in: list, reply: nil)
            }, filter: filter.stringValue)
    }

    private func updateThread(_ item: PullRequestComment, in list: PullRequestComments, reply: String?) {
        guard primary.isEnabled else { return }
        cancelTasks()
        primary.isEnabled = false
        mode.isEnabled = false
        input.isEnabled = false
        picker.isEnabled = false
        comments.rootView?.canReply = false
        status.stringValue = pullRequestString(reply == nil ? "changingThread" : "sendingReply")
        progress.indicate(status.stringValue)
        updatingThread = true
        request = Task {
            do {
                defer { updatingThread = false }
                if let reply {
                    try await client.postReply(reply, to: item, in: list)
                } else {
                    try await client.changeResolution(of: item, in: list)
                }
                try Task.checkCancellation()
                let refreshed = try? await client.feedback(list.target)
                try Task.checkCancellation()
                progress.indicate(nil)
                if reply != nil { replyDrafts.text[item.id] = nil }
                commentsGeneration = UUID()
                showComments(refreshed ?? list)
                if refreshed == nil { commentsUpdated?(list.target, nil) }
                if reply != nil {
                    status.stringValue = pullRequestString(refreshed == nil ? "replySentRefresh" : "replySent")
                } else {
                    let resolved = list.thread(for: item)?.isResolved == false
                    let confirmed = refreshed?.thread(for: item)?.isResolved == resolved
                    status.stringValue = pullRequestString(
                        confirmed ? (resolved ? "threadResolved" : "threadReopened") : "threadRefresh")
                    comments.rootView?.canReply = confirmed
                }
            } catch {
                guard !Task.isCancelled else { return }
                progress.indicate(nil)
                mode.isEnabled = true
                input.isEnabled = true
                picker.isEnabled = !pulls.isEmpty
                enablePrimary()
                if error as? GitHubReviewError == .uncertain {
                    status.stringValue = pullRequestString(reply == nil ? "threadUncertain" : "replyUncertain")
                } else if error as? GitHubReviewError == .rejected {
                    comments.rootView?.canReply = true
                    status.stringValue = pullRequestString(reply == nil ? "threadRejected" : "replyRejected")
                } else {
                    comments.rootView?.canReply = true
                    showError(error, number: list.target.number)
                }
            }
        }
    }

    @objc private func filterComments() {
        comments.rootView?.filter = filter.stringValue
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(findInDocument(_:)) && !filter.isHidden
            && item.tag == NSTextFinder.Action.showFindInterface.rawValue
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        if validateMenuItem(sender) { filter.selectText(nil) }
    }

    @objc private func confirm() {
        guard primary.isEnabled else { return }
        if repository == nil && creation == nil {
            load()
            return
        }
        if action == .create {
            if let pushed { publish(pushed) } else { openGitHub() }
            return
        }
        guard let repository else { return }
        do {
            let target = try PullRequestTarget(input: input.stringValue, repository: repository)
            lookup(target)
        } catch { showError(error) }
    }

    private func publish(_ draft: PushedPullRequest) {
        guard !creatingPull, composer.valid, panel.sheetParent != nil else { return }
        creatingPull = true
        composer.freeze()
        primary.isEnabled = false
        cancel.isEnabled = false
        status.stringValue = pullRequestString("publishing")
        progress.indicate(status.stringValue)
        request = Task {
            defer {
                progress.indicate(nil)
                creatingPull = false
                cancel.isEnabled = true
                cancel.title = gitHubReviewString("Done")
                primary.isHidden = true
                pushed = nil
            }
            do {
                let url = try await client.createPushedPullRequest(draft, title: composer.title, body: composer.body)
                createdURL = url
                status.stringValue = url.absoluteString
                browser.isHidden = false
            } catch GitHubReviewError.uncertain {
                status.stringValue = pullRequestString("creationCheckGitHub")
                createdURL = URL(string: "https://github.com/\(draft.repository)/pulls")
                browser.isHidden = false
            } catch {
                status.stringValue = pullRequestString("publishFailed")
            }
        }
    }

    private func lookup(
        _ target: PullRequestTarget, listed: GitHubReviewClient.Pull? = nil,
        comment: (list: PullRequestComments, action: CommentAction)? = nil
    ) {
        cancelTasks()
        primary.isEnabled = false
        mode.isEnabled = false
        picker.isEnabled = false
        input.isEnabled = false
        let loading = action == .comments && comment == nil
        status.stringValue =
            loading ? pullRequestString("loadingComments") : gitHubReviewString("Checking the current revision…")
        progress.indicate(status.stringValue)
        request = Task {
            defer { if !Task.isCancelled { progress.indicate(nil) } }
            do {
                if loading {
                    let list = try await client.feedback(target)
                    try Task.checkCancellation()
                    showComments(list)
                    return
                }
                let (branch, pull) = try await client.comparePullRequest(target, listed: listed)
                try Task.checkCancellation()
                if let comment {
                    guard pull.matches(comment.list.pull) else { throw GitHubReviewError.stale }
                    switch comment.action {
                    case .edit(let item):
                        let edit = try await client.localEdit(for: item, in: comment.list, against: branch)
                        try Task.checkCancellation()
                        destination = .edit(edit)
                    case .reveal(let anchor): destination = .review(branch, pull, anchor)
                    }
                } else {
                    destination = .review(branch, pull, nil)
                }
                close()
            } catch {
                guard !Task.isCancelled else { return }
                if loading { commentsUpdated?(target, nil) }
                mode.isEnabled = true
                input.isEnabled = true
                picker.isEnabled = !pulls.isEmpty
                enablePrimary()
                showError(error, number: target.number)
            }
        }
    }

    @objc private func openGitHub() {
        do {
            let url: URL?
            if let createdURL {
                url = createdURL
            } else if let creation {
                url = creation.url
            } else if let repository {
                url = try PullRequestTarget(input: input.stringValue, repository: repository).conversation
            } else {
                return
            }
            guard let url, NSWorkspace.shared.open(url) else { throw PullRequestWorkspaceError.browser }
            close()
        } catch { showError(error) }
    }

    private func showError(_ error: Error, number: Int? = nil) {
        if let error = error as? PullRequestWorkspaceError {
            status.stringValue = pullRequestString(error.rawValue)
        } else {
            status.stringValue = (error as? GitHubReviewError ?? .cannotRead).message(for: number)
        }
    }

    private func cancelTasks() {
        discovery?.cancel()
        request?.cancel()
        progress.indicate(nil)
    }

    @objc private func close() {
        guard !updatingThread, !creatingPull else { return }
        cancelTasks()
        panel.sheetParent?.endSheet(panel)
    }
}
