import AppKit
import ReaderRendering

/// Both the File menu and the outline pass an explicit local URL. Never consult
/// the current row again after the user has started a sheet.
@MainActor
final class WorkspaceFileActions {
    enum Action { case rename, trash, propose }

    private let writing: WritingSessions
    private let readers: () -> [ReaderWindow]
    private(set) var isMoving = false
    private var isProposing = false

    init(writing: WritingSessions, readers: @escaping () -> [ReaderWindow]) {
        self.writing = writing
        self.readers = readers
    }

    private func title(_ key: String) -> String { localized(key, table: "FileActions") }

    func request(_ action: Action, url: URL, from reader: ReaderWindow) {
        guard let window = reader.window, window.attachedSheet == nil, let root = reader.treeRoot else { return }
        Task {
            do {
                let file = try WorkspaceFile(url, in: root)
                if action != .propose, let draft = writing.existing(for: url) {
                    let alert = NSAlert()
                    alert.messageText = flowString("draft", url.lastPathComponent)
                    alert.informativeText = flowString("draftDetail")
                    alert.addButton(withTitle: flowString("goDraft"))
                    let cancel = alert.addButton(withTitle: writingString("cancel"))
                    alert.layout()
                    cancel.keyEquivalent = "\u{1b}"
                    if await alert.beginSheetModal(for: window) == .alertFirstButtonReturn { draft.activate() }
                    return
                }
                switch action {
                case .propose:
                    guard ReaderDistribution.current.supportsExternalTools else { return }
                    try await propose(file, from: window, reader: reader)
                case .rename:
                    try checkAvailability(file)
                    guard let context = await fileContext(file, in: root, reader: reader) else { return }
                    var proposed = url.lastPathComponent
                    var issue: String?
                    while let name = await askForName(
                        in: window, proposed: proposed, file: file, issue: issue, context: context)
                    {
                        do {
                            guard try file.destination(named: name).path != url.path else { return }
                            let folder = reader.knowledgeRoot
                            try await apply(file, renameTo: name)
                            if let folder, let destination = try? file.destination(named: name) {
                                await reviewIncomingLinks(
                                    from: file, to: destination, in: folder, reader: reader, writing: writing)
                            }
                            return
                        } catch let error as WorkspaceFile.Failure
                            where [.invalidName, .duplicate, .retainedNotes].contains(error)
                        {
                            proposed = name
                            issue = error.localizedDescription
                        }
                    }
                case .trash:
                    try checkAvailability(file)
                    guard let context = await fileContext(file, in: root, reader: reader) else { return }
                    let alert = NSAlert.reviewConfirmation(
                        String(format: title("trashTitle"), url.lastPathComponent),
                        detail: context + "\n\n" + title("trashDetail"), action: localized("trash", table: "Files"),
                        cancel: writingString("cancel"))
                    guard await alert.beginSheetModal(for: window) == .alertSecondButtonReturn else { return }
                    try await apply(file, renameTo: nil)
                }
            } catch {
                let alert = NSAlert(error: error)
                if window.isVisible { await alert.beginSheetModal(for: window) }
            }
        }
    }

    private func propose(_ file: WorkspaceFile, from window: NSWindow, reader: ReaderWindow) async throws {
        guard !isProposing else { throw WorkspaceFile.Failure.busy }
        isProposing = true
        defer { isProposing = false }
        let client = GitHubReviewClient(root: ReaderWindow.inferredRoot(for: file.url))
        let scope = ReviewSources.Scope(root: client.root, grant: reader.knowledgeRoot)
        func checkEditor() throws {
            guard reader.window === window,
                scope.grant == nil || (scope.folder != nil && scope.grant == reader.knowledgeRoot)
            else { throw FileProposal.Failure.changed }
            if let writer = writing.existing(for: file.url), writer.isSaving || writer.hasChanges {
                throw FileProposal.Failure.unsaved
            }
            guard !isMoving else { throw WorkspaceFile.Failure.busy }
        }
        func checkedProposal(includeLogin: Bool) async throws -> (FileProposal, String?)? {
            try checkEditor()
            let result = await reader.activity.check(
                pullRequestString("loading"), on: reader.comparison.view
            ) { () -> Result<(FileProposal, String?), Error> in
                do {
                    let proposal = try await client.fileProposal(file)
                    try Task.checkCancellation()
                    try checkEditor()
                    let login = includeLogin ? try? await client.signedInLogin() : nil
                    return .success((proposal, login))
                } catch {
                    return .failure(error)
                }
            }
            guard let result, window.isVisible, window.attachedSheet == nil else { return nil }
            try checkEditor()
            return try result.get()
        }
        guard let (proposal, login) = try await checkedProposal(includeLogin: true) else { return }
        let branch = "markdown-viewer/docs-" + UUID().uuidString.lowercased().prefix(12)
        var review: KnowledgeIntegrity?
        let bar = PullIntegrityBar(scope: scope)
        let sheet = try FileProposalSheet(
            proposal: proposal, file: file.url, branch: branch, login: login, integrity: bar)
        bar.review = { [weak sheet, weak window] report in
            guard let sheet, let window, window.attachedSheet === sheet.panel else { return }
            review = report
            window.endSheet(sheet.panel, returnCode: .cancel)
        }
        let result = await window.beginSheet(sheet.panel)
        defer { bar.stop() }
        if let review {
            try checkEditor()
            reader.showIntegrity(review, outgoing: true)
            return
        }
        guard result == .OK, let decision = sheet.decision, bar.permits(proposal) else { return }
        guard let (current, _) = try await checkedProposal(includeLogin: false) else { return }
        guard proposal.url == current.url, proposal.baseCommit == current.baseCommit,
            proposal.markdown.utf8.elementsEqual(current.markdown.utf8)
        else {
            throw FileProposal.Failure.changed
        }
        if decision == .copyAndOpen {
            try proposal.continueOnGitHub(current: current)
            return
        }
        guard let login else { throw GitHubReviewError.signIn }
        do {
            let url: URL
            do {
                let progress = progressSheet(in: window, message: pullRequestString("publishing"))
                defer { window.endSheet(progress) }
                url = try await client.createFileProposal(proposal, branch: branch, login: login)
            }
            if !NSWorkspace.shared.open(url), window.isVisible {
                await FileProposal.creationReceipt(url).beginSheetModal(for: window)
            }
        } catch let error as GitHubReviewClient.ProposalCreationFailure {
            guard let branch = error.branch else {
                if let failure = error.underlying as? FileProposal.Failure { throw failure }
                throw FileProposal.Failure.writeFailed
            }
            let alert = NSAlert()
            alert.messageText = localized("creationFailed", table: "FileProposal")
            alert.informativeText =
                localized("creationUncertain", table: "FileProposal")
                + "\n\n\(proposal.repository) • \(branch)"
            alert.addButton(withTitle: localized("openRepository", table: "FileProposal"))
            alert.addButton(withTitle: writingString("cancel"))
            if window.isVisible, await alert.beginSheetModal(for: window) == .alertFirstButtonReturn,
                let url = URL(string: "https://github.com/\(proposal.repository)/branches")
            {
                _ = NSWorkspace.shared.open(url)
            }
        }

    }

    static func folderLabel(for file: URL, in root: URL) -> String {
        let parent = file.deletingLastPathComponent()
        guard parent.pathComponents.starts(with: root.pathComponents), root.path != "/" else { return parent.path }
        return parent.pathComponents.dropFirst(root.pathComponents.count - 1).joined(separator: "/")
    }

    private func fileContext(_ file: WorkspaceFile, in folder: URL, reader: ReaderWindow) async -> String? {
        let location = String(format: title("folder"), Self.folderLabel(for: file.url, in: folder))
        guard let root = reader.knowledgeRoot, let grant = reader.projectIdentity,
            file.url.pathComponents.starts(with: root.pathComponents)
        else { return location }
        var summary: String?
        let checked = await reader.activity.check(knowledgeFixString("checking"), on: reader.comparison.view) {
            let links = await Task.detached(priority: .userInitiated) {
                try? LinkRepair.incoming(to: file, in: root)
            }.value
            guard reader.knowledgeRoot == root, reader.projectIdentity == grant else { return false }
            var lines = [String]()
            if let paths = links?.paths, let first = paths.first {
                lines.append(flowString("incoming", paths.count, first))
            }
            if links?.partial != false { lines.append(flowString("partialLinks")) }
            summary = ([location] + lines).joined(separator: "\n")
            return true
        }
        guard checked == true, reader.treeRoot == folder, reader.window?.attachedSheet == nil else { return nil }
        return summary
    }

    private func askForName(
        in window: NSWindow, proposed: String, file: WorkspaceFile, issue: String?, context: String
    ) async -> String? {
        let alert = NSAlert()
        alert.messageText = String(format: title("renameTitle"), file.url.lastPathComponent)
        alert.informativeText = context
        alert.addButton(withTitle: title("rename"))
        let cancel = alert.addButton(withTitle: writingString("cancel"))
        let field = RenameInput(file: file, proposed: proposed, issue: issue, alert: alert).field
        cancel.keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async {
            field.selectText(nil)
            let stem = (proposed as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: stem.utf16.count)
        }
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func checkAvailability(_ file: WorkspaceFile) throws {
        guard !isMoving else { throw WorkspaceFile.Failure.busy }
        for reader in readers() { try reader.checkMove(file) }
    }

    // A provider can wait for network access. Prevent comments and comparisons
    // from starting on the moving document without blocking other documents.
    private func protectOpenCopies(of file: URL) -> [NSPanel] {
        readers().compactMap { reader in
            guard reader.documentURL?.path == file.path, let window = reader.window,
                window.isVisible || window.tabGroup != nil
            else { return nil }
            return progressSheet(in: window, message: file.lastPathComponent)
        }
    }

    private func progressSheet(in window: NSWindow, message: String) -> NSPanel {
        let spinner = NSProgressIndicator.smallSpinner()
        spinner.indicate(message)
        let label = NSTextField(labelWithString: message)
        label.lineBreakMode = .byTruncatingMiddle
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        let row = NSStackView(views: [spinner, label])
        row.edgeInsets = ReviewSheetLayout.insets
        row.spacing = ReaderChrome.gap
        let sheet = NSPanel(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        sheet.contentView = row
        sheet.setContentSize(row.fittingSize)
        sheet.animationBehavior = .none
        window.beginSheet(sheet)
        return sheet
    }

    func apply(_ file: WorkspaceFile, renameTo name: String?) async throws {
        try checkAvailability(file)
        let target = try name.map(file.destination(named:))
        if target?.path == file.url.path { return }
        if let target, readers().contains(where: { $0.documentURL?.path == target.path }) {
            throw WorkspaceFile.Failure.duplicate
        }
        isMoving = true
        let sheets = protectOpenCopies(of: file.url)
        defer {
            for sheet in sheets { sheet.sheetParent?.endSheet(sheet) }
            isMoving = false
        }
        var cleanupFailed = false
        var original: Data?
        let scopes = Set(readers().compactMap { $0.integrityScope(for: file.url) })
        do {
            try await writing.reserveFiles([file.url, target].compactMap { $0 }) {
                original = await Task.detached(priority: .userInitiated) {
                    guard !scopes.isEmpty, WorkspaceFile.Version(file.url) == file.version else { return nil as Data? }
                    return try? ReaderFileData.read(
                        file.url, maximumBytes: RelatedPassageInventory.fileByteLimit, requireSingleLink: true)
                }.value
                try await Task.detached(priority: .userInitiated) {
                    _ = try file.perform(renameTo: name)
                }.value
            }
        } catch ReviewStore.MoveFailure.occupied {
            throw WorkspaceFile.Failure.retainedNotes
        } catch ReviewStore.MoveFailure.cleanup {
            cleanupFailed = true
        }
        for scope in scopes {
            if let original {
                var changes = [KnowledgeIntegrity.Change(url: file.url, before: original, after: nil)]
                if let target { changes.append(.init(url: target, before: nil, after: original)) }
                scope.record(changes)
            } else {
                scope.unavailable(file.url)
            }
        }
        for reader in readers() { reader.fileMoved(from: file.url, to: target) }
        if let target { NSDocumentController.shared.noteNewRecentDocumentURL(target) }
        if cleanupFailed { throw WorkspaceFile.Failure.cleanup }
    }
}

/// Validate just the visible name while typing. The coordinated file move
/// still checks the saved version, competing files and retained notes.
@MainActor
private final class RenameInput: NSStackView, NSTextFieldDelegate {
    let field = NSTextField()
    private let file: WorkspaceFile
    private weak var alert: NSAlert?
    private let feedback = ReviewStatusLine(width: 290, outcomeIdentifier: "filenameWarning")

    init(file: WorkspaceFile, proposed: String, issue: String?, alert: NSAlert) {
        self.file = file
        self.alert = alert
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = ReaderChrome.gap
        field.toolTip = file.url.deletingLastPathComponent().path
        field.usesSingleLineMode = true
        field.stringValue = proposed
        field.setAccessibilityLabel(localized("name", table: "FileActions"))
        field.delegate = self
        addArrangedSubview(field)
        addArrangedSubview(feedback)
        field.widthAnchor.constraint(equalToConstant: 320).isActive = true
        feedback.widthAnchor.constraint(equalTo: field.widthAnchor).isActive = true
        feedback.isHidden = true
        alert.accessoryView = self
        validate(issue: issue)
    }

    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ notification: Notification) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        validate(issue: nil)
    }

    private func validate(issue: String?) {
        guard let alert else { return }
        let target = try? file.destination(named: field.stringValue)
        let warning = issue ?? (target == nil ? WorkspaceFile.Failure.invalidName.localizedDescription : nil)
        alert.buttons.first?.isEnabled = warning == nil && target?.path != file.url.path
        guard frame.isEmpty || feedback.message != (warning ?? "") else { return }
        feedback.isHidden = warning == nil
        if let warning { feedback.report(warning) } else { feedback.message = "" }
        field.setAccessibilityHelp(warning ?? field.toolTip)
        setFrameSize(fittingSize)
        alert.layout()
    }
}
