import AppKit
import ReaderRendering
import SwiftUI

func pullUpdateString(_ key: String) -> String {
    localized(key, table: "PullUpdate")
}

@MainActor
final class PullUpdateSheet: NSObject, NSTextFieldDelegate {
    typealias Prepare = @MainActor () async throws -> PullUpdatePreview
    typealias Publish = @MainActor (PullUpdatePreview, String, String?) async throws -> PullUpdateResult

    typealias PublishCreation =
        @MainActor (PullUpdatePreview, String, PullCreationDetails, String?) async throws -> PullUpdateResult

    private enum Action {
        case update(Publish)
        case create(PublishCreation)
    }

    private let action: Action
    private var creating: Bool {
        if case .create = action { return true }
        return false
    }

    private let panel = PullRequestPanel(
        contentRect: NSRect(x: 0, y: 0, width: 510, height: 145),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let stack = NSStackView()
    private let title = NSTextField(labelWithString: pullUpdateString("title"))
    private let status = ReviewStatusLine(width: 470, outcomeIdentifier: "PullPublicationOutcome")
    private let summary = NSTextField()
    private let path = NSTextField(labelWithString: "")
    private var inspectedPath = ""
    private let singleFile = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var fileList: PullUpdateFileList?
    private var topicScope = CommitTopics.Scope()
    private var availableTopics: CommitTopics?
    private var topicSelection: TopicSelection?
    private var displayedTopic: (steps: [[UUID]], file: PullUpdateFile)?
    private var displayedFile: (row: Int, committed: Bool)?
    private var links: PullLinkedFiles?
    private var integrityBar: PullIntegrityBar?
    private var reviewAfterClosing: KnowledgeIntegrity?
    private let linkedFile = NSButton(title: handoffString("includeLinked"), target: nil, action: nil)
    private let titleRow = NSStackView()
    private let topicCount = NSTextField(labelWithString: "")
    private var customMessage = false
    private let cancel = NSButton(title: reviewString("Cancel"), target: nil, action: nil)
    private let primary = ReviewSubmissionButton()
    private let session: DocumentReviewSession
    private let review = NSStackView()
    // Prefer the sidebar proportion over intrinsic sizes, but let the panel
    // shrink even when the sidebar has reached its minimum width.
    private static let columnPriority = NSLayoutConstraint.Priority(
        NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 1)
    private let back = NSButton(title: pullUpdateString("back"), target: nil, action: nil)
    private let open = NSButton(title: pullUpdateString("openGitHub"), target: nil, action: nil)
    private let branch = NSTextField()
    // New previews may suggest different names. Compare edits against the
    // suggestion the author actually saw on opening this sheet.
    private var initialBranch: String?
    private var rejectedBranch: (name: String, reason: String)?
    private var composer: PullRequestComposer?
    private var writing = false
    private var frozenDetails: PullCreationDetails?
    private var createdURL: URL?
    private var loading: Task<Void, Never>?
    private var retryPreparation: Prepare?
    private var preparation: Prepare?
    // Text to keep when a changed file or branch needs a new review.
    private var retryReview: PullReviewRetry?
    private var needsReselection = false
    private var shown = false
    private var publishing = false
    private var preview: PullUpdatePreview?
    private var localCommit: String?
    private var lastResult: PullUpdateResult?

    static func present(
        on parent: NSWindow, scope: CommitTopics.Scope = .init(),
        integrity: ReviewSources.Scope? = nil, review: @escaping (KnowledgeIntegrity) -> Void = { _ in },
        prepare: @escaping Prepare,
        publish: @escaping Publish,
        completion: @escaping (PullUpdateResult) -> Void
    ) {
        PullUpdateSheet(action: .update(publish)).begin(
            on: parent, scope: scope, integrity: integrity, review: review, prepare: prepare, completion: completion)
    }

    static func presentCreation(
        on parent: NSWindow, scope: CommitTopics.Scope = .init(),
        integrity: ReviewSources.Scope? = nil, review: @escaping (KnowledgeIntegrity) -> Void = { _ in },
        prepare: @escaping Prepare,
        publish: @escaping PublishCreation,
        completion: @escaping (PullUpdateResult) -> Void
    ) {
        PullUpdateSheet(action: .create(publish)).begin(
            on: parent, scope: scope, integrity: integrity, review: review, prepare: prepare, completion: completion)
    }

    private func begin(
        on parent: NSWindow, scope: CommitTopics.Scope,
        integrity: ReviewSources.Scope?, review: @escaping (KnowledgeIntegrity) -> Void, prepare: @escaping Prepare,
        completion: @escaping (PullUpdateResult) -> Void
    ) {
        guard parent.attachedSheet == nil else { return }
        topicScope = scope
        if let integrity {
            let bar = PullIntegrityBar(scope: integrity)
            bar.changed = { [weak self] in self?.validate() }
            bar.review = { [weak self] report in self?.reviewFixes(report) }
            bar.inspect = { [weak self] issue in self?.inspectIssue(issue) }
            bar.include = { [weak self] index in
                guard let self else { return }
                if self.writing { self.returnToReview() }
                self.includeFile(index)
            }
            integrityBar = bar
        }
        parent.beginSheet(panel) { [self] _ in
            loading?.cancel()
            integrityBar?.stop()
            if let reviewAfterClosing {
                DispatchQueue.main.async { review(reviewAfterClosing) }
                return
            }
            if let lastResult { completion(lastResult) }
        }
        preparation = prepare
        load(prepare)
    }

    /// Opening fixes leaves this sheet. Back only unmounts the composer, so
    /// its edits still belong to this review even when the diff is visible.
    private func reviewFixes(_ report: KnowledgeIntegrity) {
        guard !publishing, let preview, panel.sheetParent != nil, panel.attachedSheet == nil,
            panel.makeFirstResponder(nil)
        else { return }
        var fields: [String] = []
        if let initialBranch, !branch.stringValue.utf8.elementsEqual(initialBranch.utf8) {
            fields.append(pullUpdateString("branch"))
        }
        if composer?.hasEdits == true { fields.append(pullUpdateString("details")) }
        if let topicSelection {
            if topicSelection.value.groups.contains(where: { !$0.automatic }) {
                fields.append(commitTopicString("title"))
            }
        } else if customMessage, summary.stringValue != preview.message {
            fields.append(pullUpdateString("summary"))
        }
        if fields.isEmpty {
            reviewAfterClosing = report
            close()
            return
        }
        let changes = fields.map { "• " + $0 }.joined(separator: "\n")
        let alert = NSAlert.reviewConfirmation(
            localized("Discard your edits?", table: "Composer"),
            detail: [writingString("closeDetail"), changes, pullIntegrityString("return")].joined(separator: "\n\n"),
            action: writingString("discardAction"), cancel: localized("Keep Editing", table: "Composer"))
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn, !self.publishing,
                self.panel.sheetParent != nil
            else { return }
            self.reviewAfterClosing = report
            self.close()
        }
    }

    private init(action: Action) {
        self.action = action
        let reader = ReaderView()
        reader.allowsRemoteImages = false
        session = DocumentReviewSession(reader: reader)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = panel.contentLayoutRect.size
        panel.title = creating ? pullRequestString("publishPull") : pullUpdateString("title")
        title.stringValue = panel.title
        if creating {
            back.target = self
            back.action = #selector(returnToReview)
            open.target = self
            open.action = #selector(openGitHub)
            branch.setAccessibilityLabel(pullUpdateString("branch"))
            branch.usesSingleLineMode = true
            branch.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            branch.delegate = self
        }
        back.isHidden = true
        open.isHidden = true
        title.font = ReviewSheetLayout.headingFont
        title.lineBreakMode = .byTruncatingMiddle
        title.isSelectable = true
        summary.placeholderString = pullUpdateString("summary")
        summary.setAccessibilityLabel(pullUpdateString("summary"))
        summary.usesSingleLineMode = true
        summary.delegate = self
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        primary.isHidden = true
        primary.bezelColor = .controlAccentColor
        primary.target = self
        primary.action = #selector(confirm)
        linkedFile.isHidden = true
        linkedFile.target = self
        linkedFile.action = #selector(includeLinked)
        ReviewSheetLayout.install(stack, in: panel)
        let buttons = ReviewSheetLayout.footer(
            leading: [back, open, linkedFile], cancel: cancel, primary: primary)
        for row in [title, status, buttons] as [NSView] {
            addRow(row)
        }
    }

    private func addRow(_ row: NSView, at index: Int? = nil) {
        stack.insertArrangedSubview(row, at: index ?? stack.arrangedSubviews.count)
        row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func primaryAction(_ label: String, symbol: String) {
        primary.title = label
        primary.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        primary.imagePosition = .imageLeading
        primary.keyEquivalent = "\r"
        primary.keyEquivalentModifierMask = [.command]
    }

    private func load(_ prepare: @escaping Prepare) {
        retryPreparation = nil
        primary.isHidden = true
        primaryAction(
            pullUpdateString(creating ? "continue" : "publish"), symbol: creating ? "arrow.forward" : "arrow.up.circle")
        status.working(pullUpdateString(creating ? "checkingBase" : "checking"))
        loading = Task {
            do {
                let prepared = try await prepare()
                try Task.checkCancellation()
                let scope = topicScope
                let retry = retryReview
                let scan = Task.detached(priority: .userInitiated) {
                    var draft = prepared
                    var changed = try retry?.restore(in: &draft) ?? false
                    var topics = CommitTopics(draft, scope: scope)
                    if retry?.topics != nil, topics.parts.isEmpty { throw PullUpdateError.updateChanged }
                    retry?.restoreTopics(in: &topics, draft: draft)
                    if let previous = retry?.topics {
                        changed = previous.parts.filter(\.included).count != topics.parts.filter(\.included).count
                    }
                    return (draft, topics, PullLinkedFiles(draft), changed)
                }
                let (draft, topics, links, changed) = try await withTaskCancellationHandler(
                    operation: { try await scan.value }, onCancel: { scan.cancel() })
                guard !Task.isCancelled, let parent = panel.sheetParent else { return }
                needsReselection = changed
                self.links = links
                availableTopics = topics.parts.isEmpty ? nil : topics
                show(draft, in: parent)
                retryReview = nil
            } catch {
                guard !Task.isCancelled, panel.sheetParent != nil else { return }
                if let message = GitHubReviewError.retryableReadMessage(error) {
                    retryPreparation = preparation
                    primaryAction(pullRequestString("retry"), symbol: "arrow.clockwise")
                    primary.isHidden = false
                    panel.makeFirstResponder(primary)
                    status.report(message)
                } else {
                    fail(error)
                }
            }
        }
    }

    private func show(_ draft: PullUpdatePreview, in parent: NSWindow) {
        guard !draft.files.isEmpty else { return fail(PullUpdateError.changeRequired) }
        guard creating == (draft.number == nil) else { return fail(PullUpdateError.updateChanged) }
        if shown { removePreparedReview() }
        shown = true
        let automatic =
            retryReview?.topics != nil
            || (retryReview == nil
                && (availableTopics.map {
                    $0.matched || $0.initialTopicMissing || $0.parts.count > draft.files.count
                } ?? false))
        let multiple = creating || draft.files.count > 1 || automatic
        let size = parent.contentLayoutRect.size
        let minimum: CGFloat = multiple ? 780 : 520
        let minimumHeight: CGFloat = creating ? 520 : 440
        panel.contentMinSize = NSSize(width: minimum, height: minimumHeight)
        panel.setContentSize(
            NSSize(
                width: min(multiple ? 1180 : 960, max(minimum, size.width - 18)),
                height: min(720, max(minimumHeight, size.height - 30))))
        if let number = draft.number {
            title.stringValue = "\(draft.repository)  ·  #\(number)  ·  \(draft.branch)"
        } else {
            title.stringValue = draft.repository + "  ·  " + String(format: pullUpdateString("base"), draft.base.ref)
            if initialBranch == nil {
                initialBranch = draft.branch
                branch.stringValue = draft.branch
            }
        }
        title.toolTip = title.stringValue
        let author = NSTextField(labelWithString: String(format: pullUpdateString("author"), draft.login, draft.email))
        for label in [path, author] {
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = label.stringValue
            label.isSelectable = true
        }
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        author.textColor = .secondaryLabelColor
        if !customMessage || draft.pendingCommit != nil { summary.stringValue = draft.message }
        summary.setPullFieldReadOnly(draft.pendingCommit != nil)
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleRow.addArrangedSubview(NSTextField(labelWithString: pullUpdateString("summary")))
        titleRow.addArrangedSubview(summary)
        if !automatic, let topics = availableTopics, topics.parts.count > 1 {
            titleRow.addArrangedSubview(
                NSButton(title: commitTopicString("separate"), target: self, action: #selector(groupByTopic)))
        }
        let row = draft.selection.first ?? 0
        if multiple {
            let list = PullUpdateFileList(draft)
            fileList = list
            let scroll = ReviewScrollView()
            scroll.documentView = list
            let header = NSStackView(views: [list.controls, path])
            review.addArrangedSubview(scroll)
            review.addArrangedSubview(session.view)
            review.distribution = .fill
            session.view.setContentHuggingPriority(.init(1), for: .horizontal)
            addRow(header, at: 1)
            addRow(review, at: 2)
            // Allow space for nested paths and the status label without squeezing the diff.
            let listWidth = scroll.widthAnchor.constraint(equalTo: review.widthAnchor, multiplier: 0.30)
            listWidth.priority = Self.columnPriority
            NSLayoutConstraint.activate([
                listWidth,
                scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 242),
                scroll.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
                list.controls.widthAnchor.constraint(equalTo: scroll.widthAnchor),
                scroll.heightAnchor.constraint(equalTo: review.heightAnchor),
                session.view.heightAnchor.constraint(equalTo: review.heightAnchor),
            ])
            list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            list.onInspect = { [weak self] in self?.inspect($0) }
            list.onInclude = { [weak self] in self?.include($0) }
        } else {
            singleFile.target = self
            singleFile.action = #selector(toggleSingleFile)
            singleFile.state = draft.selection.isEmpty ? .off : .on
            singleFile.setAccessibilityLabel(draft.files[0].path)
            addRow(NSStackView(views: [singleFile, path]), at: 1)
            addRow(session.view, at: 2)
        }
        addRow(titleRow, at: 3)
        addRow(author, at: 4)
        if let integrityBar { addRow(integrityBar, at: 5) }
        session.view.setContentHuggingPriority(.init(1), for: .vertical)
        panel.contentView?.layoutSubtreeIfNeeded()
        fileList?.scrollRowToVisible(row)
        preview = draft
        if automatic { groupByTopic() } else { inspect(row) }
        guard preview != nil else { return }
        if let commit = draft.pendingCommit {
            fileList?.markCommitted()
            freezeSelection()
            offerRetry(commit, key: "pending")
        } else if topicSelection != nil {
            panel.makeFirstResponder(cancel)
        } else if let fileList {
            panel.makeFirstResponder(fileList)
        } else {
            summary.selectText(nil)
        }
        primary.isHidden = false
        validate()
    }

    private func removePreparedReview() {
        for row in stack.arrangedSubviews.dropFirst().dropLast(2) { row.removeFromSuperview() }
        for view in review.arrangedSubviews + titleRow.arrangedSubviews { view.removeFromSuperview() }
        titleRow.isHidden = false
        fileList = nil
        topicSelection = nil
        displayedTopic = nil
        displayedFile = nil
        writing = false
        frozenDetails = nil
        rejectedBranch = nil
        branch.setPullFieldReadOnly(false)
        composer?.freeze(false)
        back.isHidden = true
        freezeSelection(false)
    }

    @objc private func groupByTopic() {
        guard !writing, !publishing, let draft = preview, var topics = availableTopics,
            let list = fileList, let scroll = list.enclosingScrollView,
            let header = list.controls.superview as? NSStackView
        else { return }
        if draft.pendingCommit == nil && topicScope.requested == nil && retryReview?.topics == nil {
            let paths = Set(draft.selectedFiles.map { Data($0.path.utf8) })
            for index in topics.parts.indices {
                topics.parts[index].included = paths.contains(Data(topics.parts[index].edit.path.utf8))
            }
            topics.updateTitles(from: draft)
            if customMessage, topics.groups.count == 1 {
                topics.groups[0].title = message
                topics.groups[0].automatic = false
            }
        }
        let selection = TopicSelection(topics, draft: draft)
        topicSelection = selection
        availableTopics = nil
        fileList = nil
        titleRow.isHidden = true
        let sidebar = NSHostingView(rootView: CommitTopicSidebar(model: selection))
        sidebar.sizingOptions = []
        sidebar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        review.removeArrangedSubview(scroll)
        scroll.removeFromSuperview()
        header.removeArrangedSubview(list.controls)
        list.controls.removeFromSuperview()
        header.insertArrangedSubview(topicCount, at: 0)
        review.insertArrangedSubview(sidebar, at: 0)
        topicCount.font = .preferredFont(forTextStyle: .headline)
        let proportional = sidebar.widthAnchor.constraint(equalTo: review.widthAnchor, multiplier: 0.32)
        proportional.priority = Self.columnPriority
        NSLayoutConstraint.activate([
            proportional, sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: 242),
            sidebar.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            topicCount.widthAnchor.constraint(equalTo: sidebar.widthAnchor),
            sidebar.heightAnchor.constraint(equalTo: review.heightAnchor),
        ])
        selection.changed = { [weak self] change in self?.refreshTopics(change) }
        refreshTopics(.edits)
    }

    private func refreshTopics(_ change: TopicSelection.Change) {
        guard !writing, !publishing, let draft = preview, let selection = topicSelection else { return }
        let topics = selection.value
        if change == .edits, retryReview == nil { needsReselection = false }
        if change != .focus {
            let updated = topics.applying(to: draft)
            preview = updated
            topicCount.stringValue = String(
                format: commitTopicString("selected"), updated.topics.count, topics.parts.filter(\.included).count)
        }
        if change != .title, let inspection = topics.inspection(in: draft) {
            showPath(inspection.file.path + (inspection.focus.included ? "" : " · " + commitTopicString("excluded")))
            // The edit IDs belong to immutable ranges in one pinned draft.
            // Moving focus within that projection only moves the highlight.
            let steps = inspection.steps.map { $0.map(\.id) }
            if displayedTopic?.steps != steps {
                guard let file = try? inspection.projection() else {
                    return finish(pullUpdateString("previewFailure"))
                }
                displayedTopic = (steps, file)
                session.showCheckpoint(
                    root: draft.root, path: file.path, original: file.original, current: file.current,
                    excerpt: "", labels: (commitTopicString("previous"), commitTopicString("next")),
                    rendering: session.isReady ? nil : .rendered)
                if session.reviewContexts.isEmpty { return finish(pullUpdateString("previewFailure")) }
            }
            if let file = displayedTopic?.file, let passage = inspection.passage(in: file),
                let reader = session.reviewContexts.first(where: { $0.side == passage.side })?.reader,
                let range = reader.assistantDisplayRange(forSourceRange: passage.range)
            {
                reader.revealRange(range)
                session.followPassage(reader, range: range)
            }
        }
        if change != .focus { validate() }
    }

    private func showPath(_ label: String) {
        inspectedPath = label
        path.font = ReviewSheetLayout.pathFont
        path.stringValue = label
        path.toolTip = label
    }

    private func inspect(_ row: Int) {
        guard topicSelection == nil else { return }
        guard !writing, let draft = preview, draft.files.indices.contains(row) else { return }
        let file = draft.files[row]
        showPath(file.path)
        let committed = (draft.pendingCommit ?? localCommit) != nil && draft.selection.contains(row)
        guard displayedFile?.row != row || displayedFile?.committed != committed else { return }
        displayedFile = (row, committed)
        let current = pullUpdateString(committed ? "local" : "saved")
        let previous = draft.number.map { "#\($0)" } ?? draft.base.ref
        let baseline = file.original == nil ? previous : "\(previous) · \(draft.head.prefix(8))"
        session.showCheckpoint(
            root: draft.root, path: file.path, original: file.original, current: file.current, excerpt: "",
            labels: (baseline, current),
            rendering: session.isReady ? nil : .rendered)
        if session.reviewContexts.isEmpty && !publishing { finish(pullUpdateString("previewFailure")) }
    }

    private func inspectIssue(_ issue: KnowledgeIndex.Issue) {
        guard let draft = preview, !publishing else { return }
        if writing { returnToReview() }
        let passages = [issue.source] + issue.related
        let paths = passages.compactMap { CheckpointFile.path(of: $0.url, in: draft.root) }
        guard let index = draft.selection.first(where: { paths.contains(draft.files[$0].path) }) else { return }
        if let topicSelection {
            let path = draft.files[index].path
            let parts = topicSelection.value.parts.filter { $0.included && $0.edit.path == path }
            let match = parts.first { part in
                !part.edit.replacement.isEmpty
                    && passages.contains {
                        $0.quote.contains(part.edit.replacement) || part.edit.replacement.contains($0.quote)
                    }
            }
            if let part = match ?? parts.first { topicSelection.inspect(part) }
        } else {
            fileList?.selectRowIndexes([index], byExtendingSelection: false)
            fileList?.scrollRowToVisible(index)
            inspect(index)
            let url = draft.root.appendingPathComponent(draft.files[index].path)
            if let source = passages.first(where: { $0.url == url }),
                let reader = session.reviewContexts.first(where: { $0.side == "current" })?.reader,
                let range = reader.assistantDisplayRange(forSourceRange: source.range)
            {
                reader.revealRange(range)
                session.followPassage(reader, range: range)
            }
        }
    }

    @objc private func toggleSingleFile() {
        include(singleFile.state == .on ? [0] : [])
    }

    private func include(_ selection: IndexSet) {
        needsReselection = false
        guard !writing, !publishing, localCommit == nil, var draft = preview else { return }
        draft.selection = selection
        preview = draft
        if !customMessage { summary.stringValue = draft.message }
        validate()
    }

    @objc private func includeLinked() {
        guard !writing, !publishing, localCommit == nil, let draft = preview,
            let index = links?.missing(in: draft)
        else { return }
        includeFile(index)
    }

    private func includeFile(_ index: Int) {
        guard !writing, !publishing, localCommit == nil, let draft = preview,
            draft.files.indices.contains(index), !draft.selection.contains(index)
        else { return }
        if let topicSelection {
            let ids = topicSelection.value.parts.filter {
                $0.edit.path.utf8.elementsEqual(draft.files[index].path.utf8)
            }.map(\.id)
            topicSelection.include(Set(ids), true)
        } else {
            fileList?.includeAndInspect(index)
        }
    }

    private func freezeSelection(_ frozen: Bool = true) {
        if frozen { linkedFile.isHidden = true }
        singleFile.isEnabled = !frozen
        fileList?.freeze(frozen)
        topicSelection?.frozen = frozen
    }

    private var message: String {
        preview?.topics.first?.message ?? summary.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === summary { customMessage = true }
        validate()
    }

    private func writeDetails() {
        guard fileList != nil || topicSelection != nil else { return }
        panel.makeFirstResponder(nil)
        writing = true
        let form: PullRequestComposer
        if let composer {
            form = composer
        } else {
            form = PullRequestComposer(branch: branch)
            form.onChange = { [weak self] in self?.validate() }
            composer = form
        }
        form.suggestTitle(preview?.suggestedTopicTitle ?? message)
        fileList?.showCheckedFiles(true)
        topicSelection?.details = true
        for item in titleRow.arrangedSubviews.dropFirst(2) { item.isHidden = true }
        replaceReviewPane(session.view, with: form)
        path.font = .systemFont(ofSize: 12, weight: .medium)
        path.stringValue = pullUpdateString("details")
        path.toolTip = nil
        back.isHidden = false
        primaryAction(pullRequestString("publishPull"), symbol: "arrow.triangle.branch")
        branch.selectText(nil)
        validate()
    }

    private func replaceReviewPane(_ current: NSView, with next: NSView) {
        review.removeArrangedSubview(current)
        current.removeFromSuperview()
        review.addArrangedSubview(next)
        next.heightAnchor.constraint(equalTo: review.heightAnchor).isActive = true
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    @objc private func returnToReview() {
        guard writing, !publishing, frozenDetails == nil, let composer else { return }
        panel.makeFirstResponder(nil)
        replaceReviewPane(composer, with: session.view)
        fileList?.showCheckedFiles(false)
        topicSelection?.details = false
        for item in titleRow.arrangedSubviews.dropFirst(2) { item.isHidden = false }
        writing = false
        back.isHidden = true
        primaryAction(pullUpdateString("continue"), symbol: "arrow.forward")
        // The disabled list cannot change the active diff while composing.
        // Leave the reader’s own scroll position and selection intact.
        showPath(inspectedPath)
        if let fileList { panel.makeFirstResponder(fileList) }
        validate()
    }

    private var details: PullCreationDetails? {
        guard writing, let composer else { return nil }
        return frozenDetails
            ?? PullCreationDetails(branch: branch.stringValue, title: composer.title, body: composer.body)
    }

    private func blockSubmission(_ message: String) {
        primary.isEnabled = false
        // A field edit can trigger multiple validation passes. Announce a
        // changed problem once and keep it visible until the user fixes it.
        if status.message != message { status.report(message) }
    }

    private func validate() {
        guard !publishing, let preview else { return }
        primary.isEnabled = !preview.selection.isEmpty
        if localCommit == nil {
            let eligibility =
                preview.unsavedTabs > 0
                ? String(format: pullUpdateString("unsavedTabs"), preview.unsavedTabs)
                : pullUpdateString("eligible")
            let unsaved = preview.unsavedTabs > 0 ? " " + eligibility : ""
            if let topicSelection, preview.selection.isEmpty {
                status.message =
                    commitTopicString(topicSelection.value.initialTopicMissing ? "unmatched" : "empty") + unsaved
            } else if topicSelection != nil
                && (preview.topics.isEmpty
                    || preview.topics.contains(where: { !PullUpdatePreview.isValidSummary($0.message) }))
            {
                blockSubmission(commitTopicString("invalid"))
            } else if preview.selection.isEmpty {
                status.message = pullUpdateString("chooseFiles") + " " + eligibility
            } else if !PullUpdatePreview.isValidSummary(message) {
                blockSubmission(pullRequestString("invalidSummary"))
            } else if let details {
                if let rejectedBranch, details.branch == rejectedBranch.name {
                    blockSubmission(rejectedBranch.reason)
                } else if details.branch.lowercased() == preview.base.ref.lowercased() {
                    blockSubmission(pullRequestString("invalidBranch"))
                } else if let issue = details.issue {
                    blockSubmission(issue.localizedDescription)
                } else {
                    status.message =
                        topicSelection == nil ? pullUpdateString("createHelp") : commitTopicString("create")
                }
            } else if topicSelection != nil {
                status.message = commitTopicString("explain") + unsaved
            } else {
                let key = creating ? "chooseForBranch" : (preview.files.count == 1 ? "onlyFile" : "checkedFiles")
                status.message = pullUpdateString(key) + " " + eligibility
            }
        }
        if needsReselection, !writing, localCommit == nil, primary.isEnabled || preview.selection.isEmpty {
            status.message = pullUpdateString("reselect")
        }
        linkedFile.isHidden = true
        if let index = links?.missing(in: preview), localCommit == nil, primary.isEnabled {
            let path = preview.files[index].path
            let warning = String(format: handoffString("missingLinked"), path)
            status.message += " " + warning
            linkedFile.setAccessibilityHelp(warning)
            linkedFile.isHidden = writing
        }
        if let integrityBar, localCommit == nil || preview.pendingCommit != nil {
            if !integrityBar.permits(preview) { primary.isEnabled = false }
        }
        // AppKit can clear the Return equivalent when the field editor takes focus.
        if primary.isEnabled && primary.keyEquivalent.isEmpty {
            primary.keyEquivalent = "\r"
            primary.keyEquivalentModifierMask = [.command]
        }
    }

    @objc private func confirm() {
        guard !publishing, primary.isEnabled, !primary.isHidden else { return }
        guard panel.beginReviewAction() else { return }
        if let retryPreparation { return load(retryPreparation) }
        validate()
        guard primary.isEnabled else { return }
        guard let preview else { return }
        if topicSelection != nil {
            guard !preview.topics.isEmpty, (try? preview.topicFiles()) != nil else {
                return fail(PullUpdateError.updateChanged)
            }
        }
        if creating && !writing { return writeDetails() }
        let text = message
        let submit: @MainActor () async throws -> PullUpdateResult
        let retry = localCommit
        switch action {
        case .update(let publish):
            submit = { try await publish(preview, text, retry) }
        case .create(let publish):
            guard let details else { return }
            frozenDetails = details
            branch.setPullFieldReadOnly(true)
            branch.toolTip = details.branch
            composer?.freeze()
            back.isHidden = true
            submit = { try await publish(preview, text, details, retry) }
        }
        if let topicSelection, topicSelection.value.focus?.included == false,
            let first = topicSelection.value.parts.first(where: \.included)
        {
            topicSelection.inspect(first)
        }
        publishing = true
        integrityBar?.isHidden = true
        freezeSelection()
        summary.stringValue = text
        summary.setPullFieldReadOnly(true)
        primary.isEnabled = false
        cancel.isEnabled = false
        let activity = pullUpdateString(
            creating ? (retry == nil ? "creating" : "retrying") : (retry == nil ? "publishing" : "pushing"))
        status.working(preview.topics.count > 1 && retry == nil ? commitTopicString("progress") : activity)
        Task {
            do {
                let result = try await submit()
                lastResult = result
                fileList?.markCommitted()
                publishing = false
                cancel.isEnabled = true
                switch result {
                case .created(let sha, let url):
                    createdURL = url
                    open.toolTip = url.absoluteString
                    open.isHidden = false
                    finish(description("created", sha), outcome: .confirmed)
                case .branchPushed(let sha):
                    offerRetry(sha, key: "branchPushed", retry: "retryCreation")
                case .pushed(let sha):
                    finish(
                        preview.topics.count > 1
                            ? String(format: commitTopicString("finished"), preview.topics.count)
                            : description("pushed", sha),
                        outcome: .confirmed)
                case .indexFailure(let sha):
                    finish(description("indexFailure", sha))
                case .committed(let sha):
                    offerRetry(sha, key: "committed")
                case .uncertain(let sha):
                    offerRetry(sha, key: "uncertain")
                }
            } catch { fail(error) }
        }
    }

    @objc private func openGitHub() {
        if let createdURL { panel.openGitHubPage(createdURL) }
    }

    private func description(_ key: String, _ sha: String) -> String {
        status.toolTip = sha
        let text = String(format: pullUpdateString(key), String(sha.prefix(12)))
        if let frozenDetails {
            return String(format: pullUpdateString("onBranch"), frozenDetails.branch) + " " + text
        }
        return text
    }

    private func offerRetry(_ sha: String, key: String, retry: String = "retry") {
        let row = fileList?.selectedRow ?? 0
        let refresh =
            !creating && localCommit == nil && preview?.pendingCommit == nil && preview?.selection.contains(row) == true
        localCommit = sha
        // Closing can never undo a commit that already exists on this Mac.
        cancel.title = gitHubReviewString("Done")
        if refresh { inspect(row) }
        status.report(key == "pending" && topicSelection != nil ? commitTopicString("retry") : description(key, sha))
        primaryAction(pullUpdateString(retry), symbol: "arrow.clockwise")
        validate()
    }

    private func fail(_ error: Error) {
        publishing = false
        let errorMessage =
            (error as? LocalizedError)?.errorDescription
            ?? (error as? GitHubReviewError)?.message ?? pullUpdateString("unavailable")
        let issue = error as? PullUpdateError
        let editBranch = writing && (issue == .branchExists || issue == .invalidBranch)
        if let localCommit {
            finish(description("retained", localCommit) + " " + errorMessage)
        } else if preview != nil, editBranch || GitHubReviewError.retryableReadMessage(error) != nil {
            // These failures precede commit creation. Restore the exact draft,
            // then require another explicit confirmation and full validation.
            frozenDetails = nil
            summary.setPullFieldReadOnly(false)
            if writing {
                branch.setPullFieldReadOnly(false)
                branch.toolTip = nil
                composer?.freeze(false)
                back.isHidden = false
                if editBranch {
                    rejectedBranch = (branch.stringValue, errorMessage)
                    branch.selectText(nil)
                }
            }
            freezeSelection(false)
            cancel.isEnabled = true
            integrityBar?.isHidden = false
            validate()
            if !editBranch { status.report(errorMessage) }
        } else {
            let reload = error as? PullEditorReload
            let canRefresh = preview != nil && issue != nil
            if let draft = preview, canRefresh {
                retryReview = PullReviewRetry(previous: draft, topics: topicSelection?.value)
            }
            finish(errorMessage)
            // Nothing was committed. Review the current files again without losing the text.
            if canRefresh || reload != nil {
                retryPreparation = reload?.prepare ?? preparation
                cancel.title = reviewString("Cancel")
                let label = reload == nil ? pullRequestString("retry") : pullUpdateString("reloadReview")
                primaryAction(label, symbol: "arrow.clockwise")
                primary.isHidden = false
                primary.isEnabled = true
                panel.makeFirstResponder(primary)
            }
        }
    }

    private func finish(_ message: String, outcome: ReviewStatusLine.Outcome = .attention) {
        integrityBar?.stop()
        freezeSelection()
        fileList?.isEnabled = false
        preview = nil
        cancel.title = gitHubReviewString("Done")
        cancel.isEnabled = true
        status.report(message, outcome: outcome)
        primary.isHidden = true
        panel.makeFirstResponder(cancel)
    }

    @objc private func close() {
        guard !publishing, panel.attachedSheet == nil || reviewAfterClosing != nil else { return }
        loading?.cancel()
        panel.sheetParent?.endSheet(panel)
    }
}

/// The highlighted row chooses the diff. Only checkmarks choose commit contents.
@MainActor
private final class PullUpdateFileList: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    let controls = NSStackView()
    private let count = NSTextField(labelWithString: "")
    private let all = NSButton(title: pullUpdateString("all"), target: nil, action: nil)
    private let none = NSButton(title: pullUpdateString("none"), target: nil, action: nil)
    private let files: [PullUpdateFile]
    private let showsStatus: Bool
    private var fileLabel = pullUpdateString("files")
    private var rows: [Int]
    private var previousRow: Int?
    private var checked: IndexSet
    private var frozen = false
    var onInspect: ((Int) -> Void)?
    var onInclude: ((IndexSet) -> Void)?

    init(_ draft: PullUpdatePreview) {
        files = draft.files
        showsStatus = draft.number == nil || draft.files.contains { $0.original == nil }
        rows = Array(draft.files.indices)
        checked = draft.selection
        super.init(frame: .zero)
        addTableColumn(NSTableColumn(identifier: .init("path")))
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        headerView = nil
        style = .inset
        rowHeight = ReaderChrome.actionSize
        allowsEmptySelection = false
        delegate = self
        dataSource = self
        count.font = .preferredFont(forTextStyle: .callout)
        controls.spacing = ReaderChrome.gap
        count.lineBreakMode = .byTruncatingTail
        count.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controls.addArrangedSubview(count)
        controls.addArrangedSubview(NSView())
        for button in [all, none] {
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.target = self
            button.action = #selector(changeAll(_:))
            controls.addArrangedSubview(button)
        }
        reloadData()
        updateControls()
    }

    required init?(coder: NSCoder) { nil }

    func showCheckedFiles(_ active: Bool) {
        let saved = previousRow
        previousRow = active ? selectedRow : nil
        isEnabled = !active
        allowsEmptySelection = active
        rows = active ? Array(checked) : Array(files.indices)
        updateSelectionSummary()
        reloadData()
        if active {
            deselectAll(nil)
            scrollRowToVisible(0)
        } else if let saved {
            selectRowIndexes([saved], byExtendingSelection: false)
            scrollRowToVisible(saved)
        }
    }

    func freeze(_ value: Bool) {
        guard frozen != value, isEnabled else { return }
        frozen = value
        updateControls()
    }

    func markCommitted() {
        fileLabel = localized("repository.files")
        updateSelectionSummary()
    }

    private func updateSelectionSummary() {
        let editable = previousRow == nil && !frozen
        setAccessibilityLabel(fileLabel)
        setAccessibilityHelp(editable ? pullUpdateString("fileHelp") : nil)
        count.stringValue =
            previousRow == nil
            ? String(format: pullUpdateString("selected"), checked.count, files.count)
            : "\(fileLabel) (\(checked.count))"
        count.toolTip = count.stringValue
        all.isHidden = !editable
        none.isHidden = !editable
        all.isEnabled = editable && checked.count < files.count
        none.isEnabled = editable && !checked.isEmpty
    }

    private func updateControls(row: Int? = nil) {
        updateSelectionSummary()
        // A full reload would move the highlighted file back to the first row.
        let rows = row.map { IndexSet(integer: $0) } ?? IndexSet(files.indices)
        reloadData(forRowIndexes: rows, columnIndexes: [0])
    }

    func includeAndInspect(_ index: Int) {
        guard !frozen, isEnabled, let row = rows.firstIndex(of: index) else { return }
        checked.insert(index)
        updateControls(row: row)
        onInclude?(checked)
        selectRowIndexes([row], byExtendingSelection: false)
        scrollRowToVisible(row)
    }

    @objc private func changeAll(_ button: NSButton) {
        guard !frozen, isEnabled else { return }
        checked = button === all ? IndexSet(integersIn: files.indices) : []
        updateControls()
        onInclude?(checked)
    }

    @objc private func toggle(_ button: NSButton) {
        toggleRow(row(for: button))
    }

    private func toggleRow(_ row: Int) {
        guard isEnabled, !frozen, files.indices.contains(row) else { return }
        checked.formSymmetricDifference(IndexSet(integer: row))
        updateControls(row: row)
        onInclude?(checked)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ",
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        {
            if !event.isARepeat { toggleRow(selectedRow) }
        } else {
            super.keyDown(with: event)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if isEnabled, files.indices.contains(selectedRow) { onInspect?(selectedRow) }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let file = files[rows[row]]
        let path = file.path
        let cell = NSTableCellView()
        let line = NSStackView()
        line.spacing = 6
        if previousRow == nil {
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            box.setAccessibilityLabel(path)
            box.state = checked.contains(row) ? .on : .off
            box.isEnabled = !frozen
            line.addArrangedSubview(box)
        }
        let label = NSTextField(labelWithString: path)
        label.lineBreakMode = .byTruncatingHead
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(label)
        cell.toolTip = path
        if showsStatus {
            line.addArrangedSubview(NSView())
            let added = file.original == nil
            let title = pullUpdateString(added ? "new" : "modified")
            let kind = NSTextField(labelWithString: title)
            kind.font = .preferredFont(forTextStyle: .caption1)
            kind.textColor = .secondaryLabelColor
            let marker = NSImageView()
            marker.image = NSImage(
                systemSymbolName: added ? "plus.circle.fill" : "circle.fill", accessibilityDescription: nil)
            marker.symbolConfiguration = .init(textStyle: .caption1, scale: .medium)
            marker.contentTintColor = added ? .systemGreen : .systemOrange
            marker.setContentCompressionResistancePriority(.required, for: .horizontal)
            marker.widthAnchor.constraint(equalToConstant: 16).isActive = true
            marker.setAccessibilityElement(false)
            line.addArrangedSubview(kind)
            line.addArrangedSubview(marker)
            cell.toolTip = path + " · " + title
            cell.setAccessibilityLabel(cell.toolTip)
        }
        line.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(line)
        cell.textField = label
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            line.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
