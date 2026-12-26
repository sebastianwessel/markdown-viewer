import AppKit
import ReaderRendering

private func proposalString(_ key: String) -> String { localized(key, table: "FileProposal") }

/// A saved file and the exact base checked for path collisions. The fallback URL carries only its destination.
struct FileProposal: Sendable {
    enum Failure: String, LocalizedError {
        case unsaved, invalid, unavailable, existing, changed, clipboard, browser, writeFailed
        var errorDescription: String? { proposalString(rawValue) }
    }

    static var title: String { proposalString("menu") }
    let repository: String
    let branch: String
    let path: String
    let markdown: String
    let url: URL

    let baseCommit: String

    @MainActor
    static func creationReceipt(_ url: URL, pasteboard: NSPasteboard = .general) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = proposalString("created")
        alert.icon = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        alert.informativeText = localized("browserError", table: "ProblemReporter")
        alert.accessoryView = CopyableAlertValue(url.absoluteString, pasteboard: pasteboard)
        alert.addButton(withTitle: sidebarString("Done"))
        return alert
    }

    @MainActor
    func checkUnconfirmedCreation(
        branch: String, open: (URL) -> Bool = { NSWorkspace.shared.open($0) },
        present: (NSAlert) async -> NSApplication.ModalResponse
    ) async {
        let alert = NSAlert()
        alert.messageText = proposalString("creationFailed")
        alert.informativeText = proposalString("creationUncertain") + "\n\n\u{2068}\(repository) • \(branch)\u{2069}"
        alert.addButton(withTitle: proposalString("openRepository"))
        alert.addButton(withTitle: sidebarString("Done")).keyEquivalent = "\u{1b}"
        guard await present(alert) == .alertFirstButtonReturn,
            let url = URL(string: "https://github.com/\(repository)/branches"), !open(url)
        else { return }
        let fallback = ProblemReporter.browserError(url)
        fallback.informativeText = alert.informativeText
        _ = await present(fallback)
    }

    @MainActor
    func continueOnGitHub(
        current: FileProposal,
        copy: (String) -> Bool = { text in
            let board = NSPasteboard.general
            board.prepareForNewContents(with: .currentHostOnly)
            return board.setString(text, forType: .string)
        },
        open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) throws {
        guard url == current.url, markdown.utf8.elementsEqual(current.markdown.utf8) else { throw Failure.changed }
        guard copy(markdown) else { throw Failure.clipboard }
        guard open(url) else { throw Failure.browser }
    }
}

/// Switching the presentation keeps each scroll position and does not
/// restart the outgoing check. Both public choices require an explicit action.
@MainActor
final class FileProposalSheet: NSObject {
    enum Decision { case publish, copyAndOpen }

    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 456),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let destination = NSTextField(wrappingLabelWithString: "")
    let choice = NSSegmentedControl()
    let rendered = ReaderView()
    let source = NSTextView.scrollableTextView()
    let publish = ReviewSubmissionButton()
    let copyAndOpen = NSButton()
    let cancel = NSButton()
    private(set) var decision: Decision?

    init(
        proposal: FileProposal, file: URL, branch: String, login: String?, integrity: PullIntegrityBar? = nil
    ) throws {
        super.init()
        panel.isReleasedWhenClosed = false
        panel.title = login == nil ? pullRequestString("createButton") : proposalString("createTitle")
        let title = NSTextField(labelWithString: panel.title)
        title.font = ReviewSheetLayout.headingFont
        let account = login.map { "@" + $0 } ?? proposalString("accountUnavailable")
        let target = login == nil ? proposal.branch : "\(branch) → \(proposal.branch)"
        destination.stringValue = "\(proposal.repository) • \(target)\n\(account)"
        destination.isSelectable = true
        let detail = NSTextField(wrappingLabelWithString: proposalString(login == nil ? "detail" : "createDetail"))
        detail.textColor = .secondaryLabelColor

        let name = NSTextField(labelWithString: proposal.path)
        name.toolTip = proposal.path
        name.font = .preferredFont(forTextStyle: .headline)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        DocumentChangesView.configureRendering(
            choice, revision: proposalString("preview"), target: self, action: #selector(switchPreview))
        let header = NSStackView(views: [name, NSView(), choice])
        header.alignment = .centerY
        header.spacing = ReaderChrome.gap
        let size = NSSize(width: 440, height: 202)
        let box = NSView(frame: NSRect(origin: .zero, size: size))
        for view in [rendered, source] {
            view.frame = box.bounds
            view.autoresizingMask = [.width, .height]
            box.addSubview(view)
        }
        rendered.allowsRemoteImages = false
        rendered.setAccessibilityLabel(DocumentChangesView.RenderMode.rendered.title)
        try rendered.showDocument(proposal.markdown, at: file)
        if let text = source.documentView as? NSTextView {
            text.isEditable = false
            text.isRichText = false
            text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            text.textContainerInset = NSSize(width: ReaderChrome.gap, height: ReaderChrome.gap)
            text.string = proposal.markdown
            text.setAccessibilityLabel(DocumentChangesView.RenderMode.raw.title)
        }
        switchPreview()
        cancel.title = writingString("cancel")
        cancel.target = self
        cancel.action = #selector(closeSheet)
        cancel.keyEquivalent = "\u{1b}"
        copyAndOpen.title = proposalString("continue")
        copyAndOpen.target = self
        copyAndOpen.action = #selector(confirm(_:))
        publish.title = proposalString("createAction")
        publish.target = self
        publish.action = #selector(confirm(_:))
        publish.isHidden = login == nil
        let actions = ReviewSheetLayout.footer(
            leading: login == nil ? [] : [copyAndOpen], cancel: cancel, primary: login == nil ? copyAndOpen : publish)
        let stack = NSStackView(views: [title, destination, detail, header, box])
        if let integrity {
            stack.addArrangedSubview(integrity)
            integrity.heightAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
        }
        stack.addArrangedSubview(actions)
        ReviewSheetLayout.install(stack, in: panel)
        for row in stack.arrangedSubviews {
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        box.heightAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        let width = max(panel.contentLayoutRect.width, actions.fittingSize.width + 2 * ReviewSheetLayout.insets.left)
        panel.setContentSize(NSSize(width: width, height: panel.contentLayoutRect.height))
        panel.contentMinSize = panel.contentLayoutRect.size
        if let integrity {
            integrity.changed = { [weak self, weak integrity] in
                guard let self, let integrity else { return }
                let permitted = integrity.permits(proposal)
                publish.isEnabled = permitted
                copyAndOpen.isEnabled = permitted
            }
            integrity.changed()
        }
        publish.bezelColor = .controlAccentColor
    }

    @objc private func confirm(_ sender: NSButton) {
        guard let parent = panel.sheetParent, sender.isEnabled, !sender.isHidden,
            sender === publish || sender === copyAndOpen, panel.beginReviewAction()
        else { return }
        decision = sender === publish ? .publish : .copyAndOpen
        parent.endSheet(panel, returnCode: .OK)
    }

    @objc private func closeSheet() {
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    @objc private func switchPreview() {
        let raw = choice.selectedSegment == DocumentChangesView.RenderMode.raw.rawValue
        rendered.isHidden = raw
        source.isHidden = !raw
    }
}

extension PullUpdateGit {
    static func userIgnoreFile(in root: URL, user: GitUserSettings) throws -> [String] {
        var ignore = user.directory.appendingPathComponent("ignore")
        for config in user.files {
            let data = try user.query(["-z", "--get", "core.excludesFile"], file: config, in: root)
            if data.isEmpty { continue }
            guard data.last == 0, let path = String(data: data.dropLast(), encoding: .utf8) else {
                throw FileProposal.Failure.unavailable
            }
            if path.hasPrefix("~/") {
                ignore = user.home.appendingPathComponent(String(path.dropFirst(2)))
            } else if path.hasPrefix("/") {
                ignore = URL(fileURLWithPath: path)
            } else {
                throw FileProposal.Failure.unavailable
            }
            break
        }
        guard FileManager.default.fileExists(atPath: ignore.path) else { return [] }
        guard (try? ignore.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw FileProposal.Failure.unavailable
        }
        return ["--exclude-from=" + ignore.path]
    }

    static func untrackedFiles(
        in root: URL, summarizeDirectories: Bool = false, user: GitUserSettings = .init()
    ) throws -> Data {
        let ignores = try userIgnoreFile(in: root, user: user)
        let options = summarizeDirectories ? ["--directory", "--no-empty-directory"] : []
        return try GitInspection().run(
            ["ls-files", "-z", "--others", "--exclude-standard"] + ignores + options, in: root)
    }

    static func untrackedMarkdown(in root: URL) throws -> [String] {
        let listing = try untrackedFiles(in: root)
        return try listing.split(separator: 0).compactMap { raw in
            try Task.checkCancellation()
            guard let path = String(data: raw, encoding: .utf8),
                ReaderView.isMarkdownFile(root.appendingPathComponent(path)),
                path.rangeOfCharacter(from: .controlCharacters) == nil, visiblePath(path, in: root)
            else { return nil }
            return path
        }
    }
}

extension GitHubReviewClient {
    func fileProposal(
        _ file: WorkspaceFile, home: URL = FileManager.default.homeDirectoryForCurrentUser,
        xdg: URL? = GitUserSettings.xdgHome
    ) throws -> FileProposal {
        typealias Failure = FileProposal.Failure
        guard file.url.pathComponents.starts(with: root.pathComponents), file.version == WorkspaceFile.Version(file.url)
        else { throw Failure.changed }
        let components = file.url.pathComponents.dropFirst(root.pathComponents.count)
        var location = root
        var paths: [String] = []
        for component in components {
            location.appendPathComponent(component)
            paths.append(paths.last.map { $0 + "/" + component } ?? component)
            guard !component.hasPrefix("."), component.rangeOfCharacter(from: .controlCharacters) == nil,
                (try? location.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == false
            else { throw Failure.invalid }
        }
        guard let path = paths.last else { throw Failure.invalid }
        let checkout: (repository: String, head: String)
        do {
            checkout = try self.checkout()
        } catch let error as GitHubReviewError {
            throw NSError(domain: "GitHub", code: 1, userInfo: [NSLocalizedDescriptionKey: error.message])
        }
        // --others excludes tracked and staged paths. A missing default-branch
        // ref is common when a local project was connected to an origin later.
        let remote = try? git(["symbolic-ref", "-q", "refs/remotes/origin/HEAD"])
        let prefix = remote == nil ? "refs/heads/" : "refs/remotes/origin/"
        guard let reference = remote ?? (try? git(["symbolic-ref", "-q", "HEAD"])),
            reference.hasPrefix(prefix), (try? git(["check-ref-format", reference])) != nil
        else {
            throw Failure.unavailable
        }
        let branch = String(reference.dropFirst(prefix.count))
        let ignored = try PullUpdateGit.userIgnoreFile(in: root, user: .init(home: home, xdg: xdg))
        let listing =
            ["--literal-pathspecs", "ls-files", "-z", "--others", "--exclude-standard"] + ignored + ["--", path]
        guard (try? git(listing)) == path + "\0" else { throw Failure.existing }
        // A directory in the working tree may be a file, link or submodule
        // on the target branch. Inspect all parent paths in the same query.
        let base = try git(["rev-parse", "--verify", reference + "^{commit}"])
        guard GitInspection.isCommitID(base) else { throw Failure.unavailable }
        for revision in [checkout.head, base] {
            guard let matches = try? git(["--literal-pathspecs", "ls-tree", "-z", revision, "--"] + paths) else {
                throw Failure.unavailable
            }
            for entry in matches.split(separator: "\0") {
                guard let separator = entry.firstIndex(of: "\t") else { throw Failure.unavailable }
                let name = entry[entry.index(after: separator)...]
                if name == path || (!entry.hasPrefix("040000 ") && path.hasPrefix(name + "/")) {
                    throw Failure.existing
                }
            }
        }
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encodedBranch = branch.addingPercentEncoding(withAllowedCharacters: safe),
            let name = path.addingPercentEncoding(withAllowedCharacters: safe),
            let url = URL(string: "https://github.com/\(checkout.repository)/new/\(encodedBranch)?filename=\(name)")
        else { throw Failure.invalid }
        guard
            let data = try? ReaderFileData.read(
                file.url, maximumBytes: ReaderFileData.markdownLimit, requireSingleLink: true),
            let markdown = String(data: data, encoding: .utf8), !markdown.utf8.contains(0),
            !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure.invalid }
        guard file.version == WorkspaceFile.Version(file.url) else { throw Failure.changed }
        return FileProposal(
            repository: checkout.repository, branch: branch, path: path, markdown: markdown, url: url, baseCommit: base)
    }
}
