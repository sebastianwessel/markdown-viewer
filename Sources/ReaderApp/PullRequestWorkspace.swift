import AppKit
import SwiftUI

func workspaceString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "PullRequestWorkspace")
}

@MainActor
final class PullRequestWorkspace: NSObject, NSTextFieldDelegate {
    enum Action: String {
        case open, create, comments
        var title: String { workspaceString(rawValue) }
    }

    private var action: Action
    private let client: GitHubReviewClient
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 510, height: 224),
        styleMask: [.titled], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "")
    private let input = NSTextField()
    private let mode = NSSegmentedControl(
        labels: [workspaceString("changesTab"), workspaceString("commentsTab")],
        trackingMode: .selectOne, target: nil, action: nil)
    private let picker = NSPopUpButton(frame: .zero, pullsDown: true)
    private let detail = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let browser = NSButton(title: gitHubReviewString("Open on GitHub"), target: nil, action: nil)
    private let entry = NSStackView()
    private let preferredPull: GitHubReviewClient.Pull?
    private var repository: String?
    private var creation: PullRequestCreation?
    private var pulls = [GitHubReviewClient.Pull]()
    private var discovery: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var result: (GitComparisonBranch, GitHubReviewClient.Pull)?
    private var selectedPull: GitHubReviewClient.Pull?
    private var edited = false
    private let comments = NSView()
    private var canReveal = false
    private var anchor: PullRequestComment.Anchor?

    static func present(
        _ action: Action, on window: NSWindow, root: URL, preferredPull: GitHubReviewClient.Pull? = nil,
        selectedPull: GitHubReviewClient.Pull? = nil,
        showComment: ((GitComparisonBranch, GitHubReviewClient.Pull, String, Int, Bool) -> Void)? = nil,
        compare: @escaping (GitComparisonBranch, GitHubReviewClient.Pull) -> Void
    ) {
        guard window.attachedSheet == nil else { return }
        let sheet = PullRequestWorkspace(
            action: action, client: GitHubReviewClient(root: root), preferredPull: preferredPull)
        sheet.selectedPull = selectedPull
        sheet.canReveal = showComment != nil
        sheet.begin(on: window) { branch, pull, anchor in
            if let anchor {
                showComment?(branch, pull, anchor.path, anchor.line, anchor.previous)
            } else {
                compare(branch, pull)
            }
        }
    }

    func begin(
        on window: NSWindow,
        completion: @escaping (GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor?) -> Void
    ) {
        window.beginSheet(panel) { [self] _ in
            cancelTasks()
            guard let (branch, pull) = result else { return }
            completion(branch, pull, anchor)
        }
        load()
    }

    init(action: Action, client: GitHubReviewClient, preferredPull: GitHubReviewClient.Pull? = nil) {
        self.action = action
        self.client = client
        self.preferredPull = preferredPull
        super.init()
        panel.isReleasedWhenClosed = false
        panel.title = action.title
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        heading.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingTail
        status.preferredMaxLayoutWidth = 470
        status.isSelectable = true
        input.placeholderString = workspaceString("input")
        input.setAccessibilityLabel(workspaceString("input"))
        input.delegate = self
        mode.selectedSegment = action == .comments ? 1 : 0
        mode.setAccessibilityLabel(gitHubReviewString("Pull request"))
        mode.target = self
        mode.action = #selector(changeMode)
        mode.isHidden = true
        picker.addItem(withTitle: workspaceString("matches"))
        picker.isHidden = true
        // Long titles belong in the pull-down menu, never in the number field's space.
        picker.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
        picker.setAccessibilityLabel(workspaceString("matches"))
        primary.target = self
        primary.action = #selector(confirm)
        primary.keyEquivalent = "\r"
        primary.isEnabled = false
        browser.target = self
        browser.action = #selector(openGitHub)
        browser.isHidden = true
        let cancel = NSButton(title: reviewString("Cancel"), target: self, action: #selector(close))
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [browser, NSView(), cancel, primary])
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
        rows.append(contentsOf: [detail, status, comments, buttons])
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

    private func load() {
        heading.stringValue = workspaceString("loading")
        status.stringValue = ""
        detail.stringValue = ""
        detail.lineBreakMode = .byTruncatingTail
        detail.toolTip = nil
        primary.isEnabled = false
        primary.title = action == .open ? gitHubReviewString("Compare") : workspaceString(action.rawValue + "Button")
        if action != .create {
            entry.isHidden = false
            panel.makeFirstResponder(input)
        }
        discovery = Task {
            do {
                if action == .create {
                    let draft = try await client.preparePullRequest()
                    try Task.checkCancellation()
                    creation = draft
                    heading.stringValue = draft.repository
                    heading.toolTip = draft.repository
                    detail.stringValue = draft.branch
                    detail.toolTip = draft.branch
                    status.stringValue = workspaceString("createHelp")
                    primary.isEnabled = true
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
                    if action == .comments { return }
                } else {
                    updateSelection()
                    guard input.stringValue.isEmpty else { return }
                    detail.stringValue = workspaceString("finding")
                }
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
                picker.toolTip = workspaceString("matches")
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
                    primary.title = workspaceString("retry")
                    primary.isEnabled = true
                    showError(error)
                } else {
                    let reason = error as? GitHubReviewError ?? .cannotRead
                    if input.stringValue.isEmpty {
                        detail.stringValue = workspaceString("manual")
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
    }

    @objc private func pick(_ item: NSMenuItem) {
        edited = true
        input.stringValue = "#\(item.tag)"
        updateSelection()
    }

    func controlTextDidChange(_ notification: Notification) {
        edited = true
        updateSelection()
    }

    private func updateSelection() {
        guard let repository else { return }
        for child in comments.subviews { child.removeFromSuperview() }
        if panel.contentView?.frame.height ?? 0 > 224 {
            panel.setContentSize(NSSize(width: 510, height: 224))
        }
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        picker.isHidden = pulls.isEmpty
        primary.title = action == .open ? gitHubReviewString("Compare") : workspaceString("commentsButton")
        primary.isEnabled = false
        browser.isHidden = true
        status.stringValue = action == .open ? gitHubReviewString("compareHelp") : workspaceString("commentsHelp")
        detail.stringValue = workspaceString("manual")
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
            primary.isEnabled = true
            browser.isHidden = false
        } catch { showError(error) }
    }

    private func showIdentity(_ pull: GitHubReviewClient.Pull) {
        detail.stringValue = "#\(pull.number) · \(pull.head.ref) → \(pull.base.ref) · \(pull.title)"
        detail.toolTip = detail.stringValue
    }

    private func showComments(_ list: PullRequestComments) {
        mode.isEnabled = true
        input.isEnabled = true
        showIdentity(list.pull)
        picker.isEnabled = !pulls.isEmpty
        primary.isEnabled = true
        primary.title = workspaceString("refresh")
        for child in comments.subviews { child.removeFromSuperview() }
        status.stringValue = workspaceString(
            list.items.isEmpty ? "empty" : (list.canCompare ? "replyHelp" : "browserOnly"))
        guard !list.items.isEmpty else {
            panel.setContentSize(NSSize(width: 510, height: 224))
            return
        }
        let availableHeight = (panel.sheetParent?.contentView?.bounds.height ?? 550) - 30
        panel.setContentSize(NSSize(width: 510, height: min(510, max(360, availableHeight))))
        let view = PullRequestCommentList(
            comments: list, canReveal: canReveal,
            open: { [weak self] url in
                if !NSWorkspace.shared.open(url) { self?.showError(PullRequestWorkspaceError.browser) }
            },
            reveal: { [weak self] anchor in
                guard let self, self.primary.isEnabled else { return }
                self.lookup(list.target, reveal: anchor, expected: list.pull)
            })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        comments.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: comments.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: comments.trailingAnchor),
            host.topAnchor.constraint(equalTo: comments.topAnchor),
            host.bottomAnchor.constraint(equalTo: comments.bottomAnchor),
        ])
    }

    @objc private func confirm() {
        guard primary.isEnabled else { return }
        if repository == nil && creation == nil {
            load()
            return
        }
        if action == .create {
            openGitHub()
            return
        }
        guard let repository else { return }
        do {
            let target = try PullRequestTarget(input: input.stringValue, repository: repository)
            lookup(target)
        } catch { showError(error) }
    }

    private func lookup(
        _ target: PullRequestTarget, reveal: PullRequestComment.Anchor? = nil,
        expected: GitHubReviewClient.Pull? = nil, listed: GitHubReviewClient.Pull? = nil
    ) {
        cancelTasks()
        primary.isEnabled = false
        mode.isEnabled = false
        picker.isEnabled = false
        input.isEnabled = false
        let loading = action == .comments && reveal == nil
        status.stringValue =
            loading ? workspaceString("loadingComments") : gitHubReviewString("Checking the current revision…")
        request = Task {
            do {
                if loading {
                    let list = try await client.inlineComments(target)
                    try Task.checkCancellation()
                    showComments(list)
                    return
                }
                let match = try await client.comparePullRequest(target, listed: listed)
                try Task.checkCancellation()
                if let expected, !match.1.matches(expected) {
                    throw GitHubReviewError.stale
                }
                anchor = reveal
                result = match
                close()
            } catch {
                guard !Task.isCancelled else { return }
                mode.isEnabled = true
                input.isEnabled = true
                picker.isEnabled = !pulls.isEmpty
                primary.isEnabled = true
                showError(error, number: target.number)
            }
        }
    }

    @objc private func openGitHub() {
        do {
            let url: URL?
            if let creation {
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
            status.stringValue = workspaceString(error.rawValue)
        } else {
            status.stringValue = (error as? GitHubReviewError ?? .cannotRead).message(for: number)
        }
    }

    private func cancelTasks() {
        discovery?.cancel()
        request?.cancel()
    }

    @objc private func close() {
        cancelTasks()
        panel.sheetParent?.endSheet(panel)
    }
}
