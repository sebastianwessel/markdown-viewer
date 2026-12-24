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
    func creationConfirmation(
        file: URL, branch: String, login: String?, integrity: PullIntegrityBar? = nil
    ) throws -> NSAlert {
        let alert = NSAlert()
        alert.messageText = proposalString("createTitle")
        let account = login.map { "@" + $0 } ?? proposalString("accountUnavailable")
        alert.informativeText = [
            "\(repository) • \(branch) → \(self.branch)", account, "Add \(path)",
            proposalString(login == nil ? "detail" : "createDetail"),
        ].joined(separator: "\n")
        let preview = ReaderView()
        preview.frame.size = NSSize(width: 440, height: 160)
        preview.allowsRemoteImages = false
        preview.setAccessibilityLabel(proposalString("preview"))
        try preview.showDocument(markdown, at: file)
        let source = NSTextView.scrollableTextView()
        source.frame.size = NSSize(width: 440, height: 120)
        let text = source.documentView as! NSTextView
        text.isEditable = false
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = markdown
        text.setAccessibilityLabel(proposalString("preview"))
        let stack = NSStackView(views: [preview, source])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame.size = NSSize(width: 440, height: 288)
        preview.widthAnchor.constraint(equalToConstant: 440).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 160).isActive = true
        source.widthAnchor.constraint(equalToConstant: 440).isActive = true
        source.heightAnchor.constraint(equalToConstant: 120).isActive = true
        alert.accessoryView = stack
        if login != nil { alert.addButton(withTitle: proposalString("createAction")) }
        alert.addButton(withTitle: proposalString("continue"))
        alert.addButton(withTitle: writingString("cancel")).keyEquivalent = "\u{1b}"
        if let integrity {
            stack.insertArrangedSubview(integrity, at: 1)
            integrity.widthAnchor.constraint(equalToConstant: 440).isActive = true
            stack.frame.size.height += 56
            integrity.changed = { [weak integrity, weak alert] in
                guard let integrity, let alert else { return }
                let verified = integrity.permits(self)
                for button in alert.buttons.dropLast() { button.isEnabled = verified }
            }
            integrity.changed()
        }
        return alert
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
