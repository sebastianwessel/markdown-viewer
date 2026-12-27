import AppKit
import ReaderRendering
import SwiftUI

func pullRequestString(_ key: String) -> String {
    localized(key, table: "PullRequestWorkspace")
}

extension NSWindow {
    /// Never drop a failed handoff. Offer the address to copy instead.
    @discardableResult
    func openGitHubPage(_ url: URL, using open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        if open(url) { return true }
        guard attachedSheet == nil else { return false }
        let alert = ProblemReporter.browserError(url)
        let done = alert.addButton(withTitle: gitHubReviewString("Done"))
        alert.layout()
        alert.window.defaultButtonCell = nil
        done.keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: self)
        return false
    }
}

/// A failed browser handoff must not replace the status of a GitHub write.
/// Keep the receipt on the original sheet and offer just the destination to copy.
@MainActor
final class PullRequestPanel: NSPanel {
    var openInBrowser: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    @discardableResult
    func openGitHubPage(_ url: URL) -> Bool {
        guard sheetParent != nil, attachedSheet == nil else { return false }
        return openGitHubPage(url, using: openInBrowser)
    }
}

@MainActor
final class PullRequestWorkspace: NSObject, NSSearchFieldDelegate, NSWindowDelegate, NSMenuItemValidation {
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

    private let recovery: ((GitHubReviewError) -> Void)?
    private var issue: GitHubReviewError?
    private var action: Action
    private let client: GitHubReviewClient
    let panel = PullRequestPanel(
        contentRect: NSRect(x: 0, y: 0, width: 560, height: 236),
        styleMask: [.titled], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "")
    private let input = NSSearchField()
    private let mode = NSSegmentedControl(
        labels: [pullRequestString("changesTab"), pullRequestString("commentsTab")],
        trackingMode: .selectOne, target: nil, action: nil)
    private let picker = PullRequestList()
    private let refresh = NSButton()
    private let back = NSButton(title: pullRequestString("matches"), target: nil, action: nil)
    private var target: PullRequestTarget?
    private var enteredReference = false
    private var didDiscover = false
    private let detail = NSTextField(labelWithString: "")
    private let status = ReviewStatusLine(
        width: 520 - ReaderChrome.actionSize - ReaderChrome.gap, outcomeIdentifier: "pullRequest.outcome")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let browser = NSButton(title: gitHubReviewString("Open on GitHub"), target: nil, action: nil)
    private let entry = NSStackView()
    private var download: GitHubReviewClient.Pull?
    private let checkout = NSButton(title: pullRequestString("checkoutAction"), target: nil, action: nil)
    private var branchAction: PullBranchAction?
    private var displayedPull: GitHubReviewClient.Pull?
    private var checkoutCheck: Task<Void, Never>?
    private var switching = false
    private let preferredPull: GitHubReviewClient.Pull?
    private var repository: String?
    private var creation: PullRequestCreation?
    private var pushed: PushedPullRequest?
    private var publicationIssue: PullUpdateError?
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
    private weak var filteredDrafts: PullRequestReplyDrafts?
    private var lastFilter = ""
    private let comments = NSHostingView<PullRequestCommentList?>(rootView: nil)
    private var replySession = PullReplySession()
    private var commentsGeneration = UUID()
    // Keep list position on refresh while invalidating actions retained by a popover.
    private var displayedComments: UUID?
    private var canReveal = false
    private var editComment: ((PullRequestEdit) -> Void)?

    static func present(
        _ action: Action, on window: NSWindow, root: URL, preferredPull: GitHubReviewClient.Pull? = nil,
        recovery: ((GitHubReviewError) -> Void)? = nil,
        selectedPull: GitHubReviewClient.Pull? = nil,
        initialComments: PullRequestComments? = nil, writers: WritingSessions? = nil,
        replySession: PullReplySession? = nil,
        commentsUpdated: ((PullRequestTarget, PullRequestComments?) -> Void)? = nil,
        editComment: ((PullRequestEdit) -> Void)? = nil,
        showComment: ((GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor) -> Void)? = nil,
        compare: @escaping (GitComparisonBranch, GitHubReviewClient.Pull) -> Void
    ) {
        guard window.attachedSheet == nil else { return }
        let sheet = PullRequestWorkspace(
            action: action, client: GitHubReviewClient(root: root), preferredPull: preferredPull,
            initialComments: initialComments, recovery: recovery)
        if let replySession { sheet.replySession = replySession }
        sheet.selectedPull = selectedPull
        sheet.commentsUpdated = commentsUpdated
        sheet.begin(on: window, writers: writers, canReveal: showComment != nil, editComment: editComment) {
            branch, pull, anchor in
            if let anchor {
                showComment?(branch, pull, anchor)
            } else {
                compare(branch, pull)
            }
        }
    }

    func begin(
        on window: NSWindow, writers: WritingSessions? = nil, canReveal: Bool = false,
        editComment: ((PullRequestEdit) -> Void)? = nil,
        completion: @escaping (GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor?) -> Void
    ) {
        if let writers, action != .create { branchAction = PullBranchAction(client: client, writers: writers) }
        self.canReveal = canReveal
        self.editComment = canReveal ? editComment : nil
        window.beginSheet(panel) { [self] _ in
            checkoutCheck?.cancel()
            cancelTasks()
            switch destination {
            case .review(let branch, let pull, let anchor): completion(branch, pull, anchor)
            case .edit(let edit):
                // Wait until AppKit detaches the sheet before adding a tab.
                DispatchQueue.main.async { editComment?(edit) }
            case nil:
                if let issue, let recovery { DispatchQueue.main.async { recovery(issue) } }
            }
        }
        load()
    }

    init(
        action: Action, client: GitHubReviewClient, preferredPull: GitHubReviewClient.Pull? = nil,
        initialComments: PullRequestComments? = nil, recovery: ((GitHubReviewError) -> Void)? = nil
    ) {
        self.action = action
        self.client = client
        self.preferredPull = preferredPull
        self.initialComments = initialComments
        self.recovery = recovery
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
        heading.font = ReviewSheetLayout.headingFont
        detail.font = action == .create ? ReviewSheetLayout.pathFont : .systemFont(ofSize: NSFont.systemFontSize)
        detail.textColor = .secondaryLabelColor
        heading.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingTail
        input.placeholderString = pullRequestString("input")
        input.setAccessibilityLabel(pullRequestString("input"))
        input.delegate = self
        mode.selectedSegment = action == .comments ? 1 : 0
        mode.setAccessibilityLabel(gitHubReviewString("Pull request"))
        mode.target = self
        mode.action = #selector(changeMode)
        mode.isHidden = true
        picker.onSelection = { [weak self] pull in
            guard let self, !picker.scroll.isHidden else { return }
            edited = true
            if enteredReference { input.stringValue = "" }
            updateSelection(known: pull)
        }
        picker.onOpen = { [weak self] in
            guard let self, download == nil else { return }
            confirm()
        }
        ReviewSheetLayout.symbol(refresh, title: pullRequestString("refresh"), image: "arrow.clockwise")
        refresh.target = self
        refresh.action = #selector(refreshPulls)
        refresh.isEnabled = false
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.target = self
        back.action = #selector(backToPulls)
        back.isHidden = true
        primary.target = self
        primary.action = #selector(confirm)
        primary.isEnabled = false
        browser.target = self
        browser.action = #selector(openGitHub)
        browser.isHidden = true
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        let buttons = ReviewSheetLayout.footer(
            leading: [browser], cancel: cancel, primary: primary)
        entry.orientation = .horizontal
        entry.addArrangedSubview(input)
        entry.addArrangedSubview(refresh)
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView()
        ReviewSheetLayout.install(stack, in: panel)
        var rows: [NSView] = []
        if action == .create {
            rows.append(heading)
        } else {
            heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
            rows.append(NSStackView(views: [heading, NSView(), mode]))
            rows.append(contentsOf: [entry, picker.scroll])
        }
        if action == .create {
            rows.append(detail)
        } else {
            checkout.target = self
            checkout.action = #selector(checkoutSelected)
            checkout.isHidden = true
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            detail.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let identity = NSStackView(views: [back, detail, NSView(), checkout])
            identity.setHuggingPriority(.required, for: .vertical)
            rows.append(identity)
            comments.isHidden = true
        }
        rows.append(status)
        if action == .create {
            rows.append(composer)
            composer.onChange = { [weak self] in self?.validatePublication() }
        } else {
            rows.append(contentsOf: [filter, comments])
        }
        rows.append(buttons)
        for row in rows {
            stack.addArrangedSubview(row)
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func enablePrimary() {
        primary.isEnabled = true
        // AppKit can clear Return when mounting the disabled button.
        // Leave it to the search field while filtering loaded comments.
        primary.keyEquivalent = filter.isHidden ? "\r" : ""
    }

    private func validatePublication() {
        guard !creatingPull, pushed != nil else { return }
        let issue = composer.issue
        primary.isEnabled = issue == nil
        primary.bezelColor = issue == nil ? .controlAccentColor : nil
        primary.keyEquivalent = issue == nil ? "\r" : ""
        primary.keyEquivalentModifierMask = [.command]
        // Keep delivery errors in view while the user edits a valid form.
        guard issue != publicationIssue else { return }
        publicationIssue = issue
        if let issue {
            status.report(issue.localizedDescription)
        } else {
            status.message = pullRequestString("publishHelp")
        }
    }

    @objc private func refreshPulls() {
        guard refresh.isEnabled, !entry.isHidden else { return }
        edited = true
        load()
    }

    private func load() {
        discovery?.cancel()
        refresh.isEnabled = false
        heading.stringValue = pullRequestString("loading")
        status.message = ""
        detail.stringValue = ""
        detail.lineBreakMode = .byTruncatingTail
        detail.toolTip = nil
        primary.isEnabled = false
        primary.title = action == .open ? gitHubReviewString("Compare") : pullRequestString(action.rawValue + "Button")
        if action != .create {
            entry.isHidden = false
            panel.makeFirstResponder(input)
        }
        status.indicate(heading.stringValue)
        discovery = Task {
            var checkedOrigin = false
            defer {
                if !Task.isCancelled {
                    status.indicate(nil)
                    refresh.isEnabled = true
                }
            }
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
                        status.message = pullRequestString("createHelp")
                        if let content = panel.contentView {
                            content.layoutSubtreeIfNeeded()
                            panel.setContentSize(
                                NSSize(width: content.bounds.width, height: content.fittingSize.height))
                        }
                        enablePrimary()
                        return
                    }
                    pushed = verified
                    heading.stringValue = "\(verified.repository) · @\(verified.login)"
                    heading.toolTip = heading.stringValue
                    detail.stringValue = "\(verified.head) → \(verified.base) · \(verified.headSHA.prefix(12))"
                    detail.toolTip = detail.stringValue
                    status.message = pullRequestString("publishHelp")
                    panel.setContentSize(NSSize(width: 560, height: 460))
                    composer.display(verified)
                    primary.title = pullRequestString("publishPull")
                    validatePublication()
                    return
                }
                let origin = try await client.origin()
                try Task.checkCancellation()
                checkedOrigin = true
                if let repository, repository.caseInsensitiveCompare(origin) != .orderedSame {
                    clearRepository()
                    input.stringValue = ""
                }
                repository = origin
                heading.stringValue = origin
                heading.toolTip = origin
                mode.isHidden = false
                if let selectedPull, !edited, action == .open {
                    self.selectedPull = nil
                    guard selectedPull.belongs(to: origin) else {
                        updateSelection()
                        showError(GitHubReviewError.stale)
                        return
                    }
                    input.stringValue = "#\(selectedPull.number)"
                    updateSelection(known: selectedPull, loading: true)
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
                    updateSelection(known: preferredPull, loading: action == .comments)
                    if action == .comments {
                        if let list = initialComments, list.conversation != nil,
                            list.target.repository.caseInsensitiveCompare(origin) == .orderedSame,
                            list.pull.matches(preferredPull), !replySession.hasPrivateDrafts(for: list)
                        {
                            initialComments = nil
                            let target = try PullRequestTarget(input: "#\(list.target.number)", repository: origin)
                            var cached = PullRequestComments(
                                target: target, pull: list.pull, canCompare: list.canCompare,
                                isCheckedOut: list.isCheckedOut, items: list.items, login: list.login,
                                conversation: list.conversation)
                            cached.setThreads(list.threads)
                            showComments(cached)
                            return
                        }
                        if let target { lookup(target) }
                        return
                    }
                } else {
                    updateSelection(known: displayedPull)
                }
                status.working(pullRequestString("finding"))
                // HEAD only ranks the local list. Opening still checks the current revisions.
                let head = try? await client.git(["rev-parse", "--verify", "HEAD^{commit}"])
                try Task.checkCancellation()
                let available = try await client.openPulls(in: origin)
                try Task.checkCancellation()
                didDiscover = true
                let matches = available.filter { $0.head.sha == head }
                pulls = matches + available.filter { $0.head.sha != head }
                let selected = pulls.first { $0.number == target?.number }
                let suggest = !edited && target == nil && (matches.count == 1 || pulls.count == 1)
                updateSelection(known: suggest ? pulls.first : selected, filtering: target == nil)
                if target == nil, input.stringValue.isEmpty, matches.count > 1 {
                    status.message = gitHubReviewString("multiplePulls")
                }
            } catch {
                guard !Task.isCancelled else { return }
                #if !APP_STORE
                    // Only hand off initial read failures. Keep edits, drafts and writes in place.
                    if action == .open, recovery != nil, !edited, input.stringValue.isEmpty,
                        request == nil, let reason = error as? GitHubReviewError,
                        PullRequestGuide.Issue(reason) != nil
                    {
                        issue = reason
                        close()
                        return
                    }
                #endif
                if !checkedOrigin {
                    if action != .create { clearRepository() }
                    entry.isHidden = true
                    heading.stringValue = action.title
                    detail.stringValue = client.root.path
                    detail.lineBreakMode = .byTruncatingMiddle
                    detail.toolTip = client.root.path
                    if let reason = error as? GitHubReviewError, reason == .noOrigin || reason == .unsupportedOrigin {
                        primary.isHidden = true
                        cancel.title = gitHubReviewString("Done")
                    } else {
                        primary.title = pullRequestString("retry")
                        enablePrimary()
                    }
                    showError(error)
                } else {
                    // A failed refresh must not silently replace the user's selection.
                    updateSelection(known: displayedPull)
                    showError(error)
                }
            }
        }
    }

    // A failed list request can leave useful rows available. A changed or
    // missing repository invalidates every row, including browser actions.
    private func clearRepository() {
        clearIdentity()
        target = nil
        repository = nil
        didDiscover = false
        pulls.removeAll()
        picker.display([], selected: nil)
        picker.scroll.isHidden = true
        mode.isHidden = true
        browser.isHidden = true
        detail.isHidden = false
        heading.toolTip = nil
        primary.isEnabled = false
        sizeForComments(false)
    }

    @objc private func changeMode() {
        guard mode.isEnabled, !mode.isHidden else { return }
        action = mode.selectedSegment == 0 ? .open : .comments
        panel.title = action.title
        updateSelection(known: displayedPull)
        if action == .comments, let target { lookup(target) }
    }

    @objc private func backToPulls() {
        guard back.isEnabled else { return }
        updateSelection(known: displayedPull)
        if !didDiscover { refreshPulls() }
        panel.makeFirstResponder(input)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSSearchField === input, input.isEnabled,
            (input.currentEditor() as? NSTextView)?.hasMarkedText() != true
        else { return }
        edited = true
        updateSelection(filtering: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === input, input.isEnabled, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)): return picker.moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): return picker.moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            guard primary.isEnabled else { return false }
            confirm()
            return true
        default: return false
        }
    }

    private func updateSelection(
        known: GitHubReviewClient.Pull? = nil, loading: Bool = false, filtering: Bool = false
    ) {
        guard let repository else { return }
        displayedComments = nil
        download = nil
        target = nil
        enteredReference = false
        filter.isHidden = true
        filter.stringValue = ""
        comments.rootView = nil
        comments.isHidden = true
        entry.isHidden = false
        back.isHidden = true
        primary.title = action == .open ? gitHubReviewString("Compare") : pullRequestString("commentsButton")
        primary.isEnabled = false
        browser.isHidden = true
        detail.isHidden = true
        detail.stringValue = ""
        detail.toolTip = nil
        picker.scroll.isHidden = pulls.isEmpty
        status.showHint(action == .open ? gitHubReviewString("compareHelp") : pullRequestString("commentsHelp"))
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { sizeForComments(false) }
        do {
            switch try PullRequestQuery(text, repository: repository, pulls: pulls) {
            case .reference(let reference):
                enteredReference = true
                target = reference
                picker.display(pulls, selected: reference.number)
            case .results(let results):
                // A title, branch or author can change while the list is refreshing.
                // Never activate an invisible row or silently substitute another PR.
                let visible = known.flatMap { pull in
                    !didDiscover || results.contains { $0.number == pull.number } ? pull : nil
                }
                let selected = visible ?? (filtering && !text.isEmpty && results.count == 1 ? results.first : nil)
                picker.display(results, selected: selected?.number)
                if let selected {
                    target = try PullRequestTarget(input: "#\(selected.number)", repository: repository)
                } else if results.isEmpty, didDiscover {
                    status.showHint(
                        text.isEmpty
                            ? localized("emptyPulls", table: "RepositoryNavigation")
                            : pullRequestString("noPullMatches"))
                }
            }
            guard let target else { return clearIdentity() }
            if let pull = known ?? pulls.first(where: { $0.number == target.number }) ?? displayedPull,
                pull.number == target.number
            {
                showIdentity(pull, canCheckOut: loading ? true : nil)
            } else {
                clearIdentity()
                detail.isHidden = false
                detail.stringValue = "\(repository)#\(target.number)"
                checkout.isHidden = branchAction == nil
            }
            enablePrimary()
            browser.isHidden = false
        } catch {
            clearIdentity()
            enteredReference = true
            picker.display(pulls, selected: nil)
            showError(error)
        }
    }

    private func clearIdentity() {
        checkoutCheck?.cancel()
        displayedPull = nil
        checkout.isHidden = true
    }

    private func showIdentity(_ pull: GitHubReviewClient.Pull, canCheckOut: Bool? = nil) {
        detail.isHidden = !picker.scroll.isHidden && picker.table.selectedRow >= 0
        detail.stringValue = "#\(pull.number) · \(pull.title)"
        detail.toolTip = "\(detail.stringValue) · \(pull.head.ref) → \(pull.base.ref)"
        guard displayedPull != pull || canCheckOut != nil else { return }
        clearIdentity()
        displayedPull = pull
        guard branchAction != nil, pull.supportsCheckout(in: repository ?? "") else { return }
        if let canCheckOut {
            checkout.isHidden = !canCheckOut
        } else {
            checkoutCheck = Task {
                guard !Task.isCancelled else { return }
                let current = await client.isOnBranch(of: pull)
                guard !Task.isCancelled else { return }
                let ready = current ? (try? await client.requireRevisions(pull)) != nil : false
                guard !Task.isCancelled else { return }
                checkout.isHidden = ready
            }
        }
    }

    private func sizeForComments(_ visible: Bool) {
        let availableHeight = (panel.sheetParent?.contentView?.bounds.height ?? 590) - 30
        let limit = min(560, max(400, availableHeight))
        // Reserve room for the original list while filtering. Keep the primary
        // action in place when a search narrows the rows or a number is pasted.
        let pickerHeight = picker.scroll.isHidden ? 236 : 212 + picker.height(for: pulls.count)
        let height: CGFloat = visible ? limit : min(limit, pickerHeight)
        guard panel.contentLayoutRect.height != height else { return }
        panel.setContentSize(NSSize(width: 560, height: height))
    }

    private func showComments(_ list: PullRequestComments, confirmation: String? = nil) {
        let token = UUID()
        displayedComments = token
        commentsUpdated?(list.target, list)
        // Changes → Comments restores the query only for the same verified
        // account and revision pair. A different target starts unfiltered.
        let drafts = replySession.drafts(for: list)
        let earlier = replySession.earlierDrafts(for: list)
        filter.stringValue = drafts === filteredDrafts ? lastFilter : ""
        setBusy(false)
        picker.scroll.isHidden = true
        entry.isHidden = true
        back.isHidden = false
        comments.isHidden = !list.hasMessages && earlier.isEmpty
        showIdentity(list.pull, canCheckOut: list.canCheckOut)
        filter.isHidden = !list.hasMessages
        primary.title = pullRequestString("refresh")
        enablePrimary()
        let offersEdit = editComment != nil && list.canPrepareLocalEdit
        if let warning = list.refreshWarning {
            status.report([confirmation, warning].compactMap { $0 }.joined(separator: " "))
        } else if let confirmation {
            status.report(confirmation, outcome: .confirmed)
        } else {
            status.message = list.help(canEdit: offersEdit)
        }
        guard list.hasMessages || !earlier.isEmpty else {
            comments.rootView = nil
            sizeForComments(false)
            return
        }
        sizeForComments(true)
        comments.rootView = PullRequestCommentList(
            generation: commentsGeneration, drafts: drafts, earlierDrafts: earlier, comments: list,
            canReveal: canReveal,
            open: { [weak self] url in
                guard let self, canAct(on: token) else { return }
                panel.openGitHubPage(url)
            },
            reveal: { [weak self] anchor in
                guard let self, canAct(on: token) else { return }
                self.lookup(list.target, comment: (list, .reveal(anchor)))
            },
            edit: !offersEdit
                ? nil
                : { [weak self] item in
                    guard let self, canAct(on: token), comments.rootView?.canRespond == true else { return }
                    lookup(list.target, comment: (list, .edit(item)), switchBranch: !list.isCheckedOut)
                },
            reply: { [weak self] item, body in
                guard let self, canAct(on: token), comments.rootView?.canRespond == true else { return }
                updateThread(item, in: list, reply: body)
            },
            changeResolution: { [weak self] item in
                guard let self, canAct(on: token), comments.rootView?.canRespond == true else { return }
                updateThread(item, in: list, reply: nil)
            }, canCheckOut: branchAction != nil, filter: filter.stringValue)
    }

    private func canAct(on token: UUID) -> Bool {
        displayedComments == token && action == .comments && primary.isEnabled && panel.sheetParent != nil
    }

    private func updateThread(_ item: PullRequestComment, in list: PullRequestComments, reply: String?) {
        guard primary.isEnabled, replySession.beginWrite() else { return }
        cancelTasks()
        setBusy(true)
        comments.rootView?.canRespond = false
        status.working(pullRequestString(reply == nil ? "changingThread" : "sendingReply"))
        updatingThread = true
        cancel.isEnabled = false
        request = Task {
            do {
                defer {
                    updatingThread = false
                    cancel.isEnabled = true
                    replySession.endWrite()
                }
                let result = try await client.updateDiscussion(item, in: list, reply: reply)
                if let reply { replySession.drafts(for: list).sent(reply, to: item) }
                try Task.checkCancellation()
                status.indicate(nil)
                commentsGeneration = UUID()
                if let latest = result.feedback {
                    showComments(latest, confirmation: result.message)
                } else {
                    setBusy(false)
                    commentsUpdated?(list.target, nil)
                    status.report(result.message)
                }
                comments.rootView?.canRespond = result.feedback != nil
            } catch {
                guard !Task.isCancelled else { return }
                status.indicate(nil)
                setBusy(false)
                let needsRefresh = [GitHubReviewError.uncertain, .stale].contains(error as? GitHubReviewError)
                if needsRefresh {
                    if let reply, error as? GitHubReviewError == .uncertain {
                        replySession.drafts(for: list).awaitingConfirmation(reply, to: item, in: list)
                    }
                    commentsUpdated?(list.target, nil)
                }
                comments.rootView?.canRespond = !needsRefresh
                if let message = PullThreadUpdate.failure(error, reply: reply) {
                    status.report(message)
                } else {
                    showError(error, number: list.target.number)
                }
            }
        }
    }

    @objc private func filterComments() {
        guard let drafts = comments.rootView?.drafts else { return }
        filteredDrafts = drafts
        lastFilter = filter.stringValue
        comments.rootView?.filter = filter.stringValue
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let canSearch = !filter.isHidden || (didDiscover && !entry.isHidden && input.isEnabled)
        return item.action == #selector(findInDocument(_:)) && canSearch
            && item.tag == NSTextFinder.Action.showFindInterface.rawValue
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        if validateMenuItem(sender) { (filter.isHidden ? input : filter).selectText(nil) }
    }

    @objc private func confirm() {
        guard primary.isEnabled, !primary.isHidden, panel.sheetParent != nil, panel.attachedSheet == nil else { return }
        if action == .create, !panel.beginReviewAction() { return }
        if repository == nil && creation == nil {
            load()
            return
        }
        if action == .create {
            if let pushed { publish(pushed) } else { openGitHub() }
            return
        }
        guard let target else { return }
        do {
            if let download {
                guard download.number == target.number, download.belongs(to: target.repository) else {
                    throw GitHubReviewError.stale
                }
                lookup(target, listed: download, downloadFirst: true)
            } else {
                lookup(target)
            }
        } catch { showError(error) }
    }

    private func publish(_ draft: PushedPullRequest) {
        guard !creatingPull, composer.issue == nil, panel.sheetParent != nil else { return }
        let title = composer.title
        let body = composer.body
        creatingPull = true
        composer.freeze()
        primary.isEnabled = false
        cancel.isEnabled = false
        status.working(pullRequestString("publishing"))
        request = Task {
            var editable = false
            defer {
                status.indicate(nil)
                creatingPull = false
                cancel.isEnabled = true
                if editable {
                    composer.freeze(false)
                    validatePublication()
                } else {
                    cancel.title = gitHubReviewString("Done")
                    primary.isHidden = true
                    pushed = nil
                }
            }
            do {
                let url = try await client.createPushedPullRequest(draft, title: title, body: body)
                createdURL = url
                status.report(
                    localized("created", table: "FileProposal") + "\n" + url.absoluteString, outcome: .confirmed)
                browser.isHidden = false
            } catch GitHubReviewError.uncertain {
                status.report(pullRequestString("creationCheckGitHub"))
                createdURL = URL(string: "https://github.com/\(draft.repository)/pulls")
                browser.isHidden = false
            } catch GitHubReviewError.stale {
                status.report(GitHubReviewError.stale.message)
            } catch GitHubReviewError.rejected {
                // GitHub answered, so nothing was created. The title or description may be the reason.
                editable = true
                status.report(pullRequestString("publishFailed"))
            } catch {
                if let reason = GitHubReviewError.retryableReadMessage(error) {
                    editable = true
                    status.report(reason)
                } else {
                    status.report(pullRequestString("publishFailed"))
                }
            }
        }
    }

    private func setBusy(_ busy: Bool) {
        mode.isEnabled = !busy
        picker.table.isEnabled = !busy
        back.isEnabled = !busy
        refresh.isEnabled = !busy
        input.isEnabled = !busy
        checkout.isEnabled = !busy
        browser.isEnabled = !busy
        comments.rootView?.enabled = !busy
        if busy { primary.isEnabled = false } else { enablePrimary() }
    }

    @objc private func checkoutSelected() {
        guard let target, checkout.isEnabled, !checkout.isHidden else { return }
        lookup(target, switchBranch: true)
    }

    private func lookup(
        _ target: PullRequestTarget, listed: GitHubReviewClient.Pull? = nil,
        comment: (list: PullRequestComments, action: CommentAction)? = nil, switchBranch: Bool = false,
        downloadFirst: Bool = false
    ) {
        cancelTasks()
        setBusy(true)
        let previous = status.message
        let loading = action == .comments && comment == nil
        status.working(
            switchBranch
                ? pullRequestString("checkingPRBranch")
                : loading ? pullRequestString("loadingComments") : gitHubReviewString("Checking the current revision…"))
        request = Task {
            defer {
                if !Task.isCancelled {
                    status.indicate(nil)
                    switching = false
                    cancel.isEnabled = true
                }
            }
            var verified = listed
            do {
                var current = comment
                if downloadFirst, let listed {
                    status.working(handoffString("downloading"))
                    try await client.downloadForComparison(listed)
                    try Task.checkCancellation()
                }
                if switchBranch {
                    guard let branchAction else { throw PullCheckoutError.checkoutUnsupported }
                    let result = try await branchAction.run(
                        target: target, expected: comment?.list.pull ?? displayedPull, panel: panel,
                        willSwitch: { [self] pull in
                            verified = pull
                            switching = true
                            cancel.isEnabled = false
                            status.working(pullRequestString("switchingPR"))
                        })
                    try Task.checkCancellation()
                    guard let result else {
                        status.message = previous
                        setBusy(false)
                        return
                    }
                    verified = result
                }
                if loading || (switchBranch && comment != nil) {
                    let list = try await client.allFeedback(target)
                    try Task.checkCancellation()
                    if let verified, !list.pull.matches(verified) { throw GitHubReviewError.stale }
                    if let comment, case .edit(let item) = comment.action {
                        guard let discussion = PullDiscussion(comment.list, root: item.inReplyTo ?? item.id),
                            discussion.matches(list),
                            let refreshed = list.items.first(where: { $0.id == item.id }),
                            refreshed.location(on: list.pull) == item.location(on: list.pull)
                        else { throw GitHubReviewError.stale }
                        commentsUpdated?(list.target, list)
                        current = (list, .edit(refreshed))
                    } else {
                        let changed = switchBranch && list.isCheckedOut
                        showComments(list, confirmation: changed ? branchNotice(list.pull) : nil)
                        return
                    }
                }
                let (branch, pull) = try await client.comparePullRequest(target, listed: verified)
                try Task.checkCancellation()
                if let current {
                    guard pull.matches(current.list.pull) else { throw GitHubReviewError.stale }
                    switch current.action {
                    case .edit(let item):
                        let updated = try await client.allFeedback(target)
                        guard ReviewDestination.forPull(pull, feedback: updated).pull != nil,
                            let group = PullDiscussion(current.list, root: item.inReplyTo ?? item.id),
                            group.matches(updated)
                        else { throw GitHubReviewError.stale }
                        let edit = try await client.localEdit(for: item, in: updated, against: branch)
                        try Task.checkCancellation()
                        destination = .edit(edit)
                    case .reveal(let anchor): destination = .review(branch, pull, anchor)
                    }
                } else {
                    destination = .review(branch, pull, nil)
                }
                switching = false
                close()
            } catch {
                guard !Task.isCancelled else { return }
                if loading && !switchBranch { commentsUpdated?(target, nil) }
                if error as? GitHubReviewError == .stale || loading {
                    comments.rootView?.canRespond = false
                }
                let current: GitHubReviewClient.Pull?
                if switching, let verified, await client.isOnBranch(of: verified) {
                    current = verified
                } else {
                    current = nil
                }
                if action == .open, !switchBranch, error as? GitHubReviewError == .missingRevisions {
                    let pull: GitHubReviewClient.Pull?
                    if let verified { pull = verified } else { pull = try? await client.pullRequest(target) }
                    guard !Task.isCancelled else { return }
                    if let pull, pull.supportsCheckout(in: target.repository) {
                        showIdentity(pull)
                        download = pull
                        status.message = handoffString("downloadHelp")
                        primary.title = handoffString("download")
                        setBusy(false)
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                if error as? PullCheckoutError == .checkoutChanged || error as? GitHubReviewError == .stale {
                    download = nil
                    if action == .open { primary.title = gitHubReviewString("Compare") }
                }
                setBusy(false)
                showError(error, number: target.number, switchedTo: current)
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
            } else if let target {
                url = target.conversation
            } else {
                return
            }
            guard let url else { throw PullRequestWorkspaceError.browser }
            if panel.openGitHubPage(url) { close() }
        } catch { showError(error) }
    }

    private func branchNotice(_ pull: GitHubReviewClient.Pull) -> String {
        String(format: pullRequestString("switchedPR"), pull.head.ref)
    }

    private func showError(
        _ error: Error, number: Int? = nil, switchedTo current: GitHubReviewClient.Pull? = nil
    ) {
        let message: String
        if error as? GitHubReviewError == .missingRevisions, !checkout.isHidden, let number {
            message = String(format: pullRequestString("checkoutMissing"), number)
        } else if let error = error as? PullCheckoutError {
            message = error.localizedDescription
        } else if let error = error as? PullRequestWorkspaceError {
            message = pullRequestString(error.rawValue)
        } else {
            message = (error as? GitHubReviewError ?? .cannotRead).message(for: number)
        }
        status.report([current.map(branchNotice), message].compactMap { $0 }.joined(separator: " "))
    }

    private func cancelTasks() {
        discovery?.cancel()
        request?.cancel()
        status.indicate(nil)
    }

    @objc private func close() {
        guard !updatingThread, !creatingPull, !switching, panel.attachedSheet == nil else { return }
        displayedComments = nil
        checkoutCheck?.cancel()
        cancelTasks()
        panel.sheetParent?.endSheet(panel)
    }
}
