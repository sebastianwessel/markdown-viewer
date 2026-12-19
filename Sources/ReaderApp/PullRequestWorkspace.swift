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

    private let action: Action
    private let client: GitHubReviewClient
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 510, height: 224),
        styleMask: [.titled], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "")
    private let input = NSTextField()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: true)
    private let detail = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let browser = NSButton(title: gitHubReviewString("Open on GitHub"), target: nil, action: nil)
    private var repository: String?
    private var creation: PullRequestCreation?
    private var pulls = [GitHubReviewClient.Pull]()
    private var discovery: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var result: (GitComparisonBranch, GitHubReviewClient.Pull)?
    private var edited = false
    private let comments = NSView()
    private var canReveal = false
    private var anchor: PullRequestComment.Anchor?

    static func present(
        _ action: Action, on window: NSWindow, root: URL, preferredNumber: Int? = nil,
        showComment: ((GitComparisonBranch, GitHubReviewClient.Pull, String, Int, Bool) -> Void)? = nil,
        compare: @escaping (GitComparisonBranch, GitHubReviewClient.Pull) -> Void
    ) {
        guard window.attachedSheet == nil else { return }
        let sheet = PullRequestWorkspace(action: action, client: GitHubReviewClient(root: root))
        sheet.canReveal = showComment != nil
        window.beginSheet(sheet.panel) { _ in
            sheet.cancelTasks()
            guard let (branch, pull) = sheet.result else { return }
            if let anchor = sheet.anchor {
                showComment?(branch, pull, anchor.path, anchor.line, anchor.previous)
            } else {
                compare(branch, pull)
            }
        }
        sheet.load(root: root, preferredNumber: preferredNumber)
    }

    private init(action: Action, client: GitHubReviewClient) {
        self.action = action
        self.client = client
        super.init()
        panel.isReleasedWhenClosed = false
        panel.title = action.title
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.stringValue = workspaceString("loading")
        detail.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        heading.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingTail
        status.preferredMaxLayoutWidth = 470
        input.placeholderString = workspaceString("input")
        input.setAccessibilityLabel(workspaceString("input"))
        input.delegate = self
        picker.addItem(withTitle: workspaceString("matches"))
        picker.isEnabled = false
        picker.setAccessibilityLabel(workspaceString("matches"))
        primary.title = action == .open ? gitHubReviewString("Compare") : workspaceString(action.rawValue + "Button")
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
        let entry = NSStackView(views: [input, picker])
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
        var rows: [NSView] = [heading]
        if action != .create { rows.append(entry) }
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

    private func load(root: URL, preferredNumber: Int?) {
        if action != .create {
            if let preferredNumber { input.stringValue = "#\(preferredNumber)" }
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
                let checkout = try await client.checkout()
                try Task.checkCancellation()
                repository = checkout.repository
                heading.stringValue = checkout.repository
                heading.toolTip = checkout.repository
                updateSelection()
                picker.toolTip = gitHubReviewString("Finding pull requests for this commit…")
                if input.stringValue.isEmpty { detail.stringValue = picker.toolTip ?? "" }
                // A manual lookup needn't wait for pagination across every open PR.
                let matches = try await GitHubReviewClient(root: root).discover()
                guard !Task.isCancelled, matches.repository == repository else { return }
                pulls = matches.pulls
                for pull in pulls {
                    picker.addItem(withTitle: "#\(pull.number)  \(pull.title.prefix(72))")
                    picker.lastItem?.target = self
                    picker.lastItem?.action = #selector(pick(_:))
                    picker.lastItem?.tag = pull.number
                }
                picker.toolTip = workspaceString("matches")
                picker.isEnabled = true
                if !edited && input.stringValue.isEmpty, let first = pulls.first {
                    input.stringValue = "#\(first.number)"
                }
                updateSelection()
            } catch {
                guard !Task.isCancelled else { return }
                if repository == nil {
                    heading.stringValue = action.title
                    showError(error)
                } else {
                    let reason = error as? GitHubReviewError ?? .cannotRead
                    picker.toolTip = reason.message
                    if input.stringValue.isEmpty {
                        detail.stringValue = workspaceString("manual")
                        if action == .open && reason != .noPull { showError(reason) }
                    }
                }
            }
        }
    }

    @objc private func pick(_ item: NSMenuItem) {
        input.stringValue = "#\(item.tag)"
        updateSelection()
    }

    func controlTextDidChange(_ notification: Notification) {
        edited = true
        updateSelection()
    }

    private func updateSelection() {
        guard let repository else { return }
        let target = try? PullRequestTarget(input: input.stringValue, repository: repository)
        if let pull = pulls.first(where: { $0.number == target?.number }) {
            detail.stringValue = "\(pull.head.ref) → \(pull.base.ref) · \(pull.title)"
        } else {
            detail.stringValue = workspaceString("manual")
        }
        detail.toolTip = detail.stringValue
        status.stringValue = action == .open ? gitHubReviewString("compareHelp") : workspaceString("commentsHelp")
        primary.isEnabled = !input.stringValue.isEmpty
        browser.isHidden = target == nil
        if action == .comments {
            for child in comments.subviews { child.removeFromSuperview() }
            primary.title = workspaceString("commentsButton")
            if panel.contentView?.frame.height ?? 0 > 224 {
                panel.setContentSize(NSSize(width: 510, height: 224))
            }
        }
    }

    private func showComments(_ list: PullRequestComments) {
        input.isEnabled = true
        picker.isEnabled = !pulls.isEmpty
        primary.isEnabled = true
        primary.title = workspaceString("refresh")
        for child in comments.subviews { child.removeFromSuperview() }
        status.stringValue = workspaceString(list.items.isEmpty ? "empty" : "replyHelp")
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
        expected: GitHubReviewClient.Pull? = nil
    ) {
        cancelTasks()
        primary.isEnabled = false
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
                let match = try await client.comparePullRequest(target)
                try Task.checkCancellation()
                if let expected, match.1.head != expected.head || match.1.base != expected.base {
                    throw GitHubReviewError.stale
                }
                anchor = reveal
                result = match
                close()
            } catch {
                guard !Task.isCancelled else { return }
                input.isEnabled = true
                picker.isEnabled = !pulls.isEmpty
                primary.isEnabled = true
                showError(error)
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

    private func showError(_ error: Error) {
        if let error = error as? PullRequestWorkspaceError {
            status.stringValue = workspaceString(error.rawValue)
        } else {
            status.stringValue = (error as? GitHubReviewError ?? .cannotRead).message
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
