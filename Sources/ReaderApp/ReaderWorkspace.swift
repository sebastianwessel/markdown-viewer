import AppKit
import ReaderRendering
import SwiftUI

func workspaceAction(_ key: String) -> String { localized(key, table: "WorkspaceAction") }

/// Work keeps the file's presentation and undo manager. A visit to Comments
/// or Pull Requests changes neither the file nor the comparison baseline.
@MainActor
extension ReaderWindow {
    var workspaceReviewsAvailable: Bool {
        ReaderDistribution.current.supportsExternalTools && canReviewGitHub && repositoryRoot != nil
    }

    func showWorkspace(_ destination: ReaderWorkspaceDestination) {
        guard destination != workspaceDestination, canVisitWorkspaceSource else {
            refreshWorkspaceToolbar()
            return
        }
        activity.cancel()
        switch destination {
        case .work: restoreWork()
        case .comments: presentComments()
        case .reviews:
            guard workspaceReviewsAvailable else {
                refreshWorkspaceToolbar()
                return
            }
            if let id = comparison.summaryInput?.id, activePull != nil, writer == nil {
                presentPullReport(id)
            } else {
                presentReviewStart()
            }
        }
        refreshWorkspaceToolbar()
    }

    private func presentComments() {
        let view = commentsWorkspace
        let firstComment = firstCommentFromWork
        view.onBack = { [weak self] in self?.showWorkspace(.work) }
        if let scope = knowledgeScope {
            view.loadQuestions = { [weak self, knowledgeSession] in
                guard self?.knowledgeScope == scope else { throw CancellationError() }
                let questions = try await knowledgeSession.questions(in: scope.root, authorizedBy: scope.grant)
                guard self?.knowledgeScope == scope else { throw CancellationError() }
                return questions
            }
            view.onQuestion = { [weak self] record in
                guard let self, self.knowledgeScope == scope else { return }
                self.showFolderQuestions(record)
            }
        } else {
            view.loadQuestions = nil
            view.onQuestion = nil
        }
        view.onSuggestion =
            knowledgeRoot != nil && reviewDestination == .local ? { [weak self] in self?.resumeSuggestion($0) } : nil
        view.onShow = { [weak self] in self?.followComment($0, action: .show) }
        view.onEditComment = { [weak self] in self?.followComment($0, action: .comment) }
        view.onExplore = { [weak self] in self?.followComment($0, action: .explore) }
        view.onAssistant = { [weak self] in self?.discussComments($0) }
        view.onChange = { [weak self] url in
            guard let self, documentURL == url else { return }
            review?.reload()
            refreshWritingNotes()
        }
        configureCommentSharing()
        presentReviewBrief(view, title: ReaderWorkspaceDestination.comments.title, destination: .comments) {
            [weak self, weak view] in
            self?.pullReport = nil
            view?.detachDiscussion()
        }
        view.reload(root: openedProjectRoot, document: documentURL, grant: projectIdentity, firstComment: firstComment)
        if let id = comparison.summaryInput?.id, activePull != nil {
            presentPullReport(id, in: view)
        }
    }

    private var firstCommentFromWork: CommentWorkspace.FirstComment {
        guard workspaceDestination == .work, reviewContent == nil, writer == nil, let documentURL,
            let review, review.canEditNotes
        else { return .unavailable }
        guard let compose = review.selectedPassageComment else { return .selectPassage }
        return .compose { [weak self] in
            guard let self, workspaceDestination == .comments, reviewContent === commentsWorkspace,
                self.documentURL == documentURL, writer == nil, suspendedBrief == nil, canVisitWorkspaceSource
            else { return }
            showWorkspace(.work)
            compose()
        }
    }

    func draftStatusChanged() {
        updateTabTitle()
        refreshModePicker()
        if workspaceDestination == .comments { configureCommentSharing() }
        if let page = reviewContent as? NSHostingView<ReviewStartView> {
            page.rootView.draft = unsavedFilename
        }
    }

    private var unsavedFilename: String? {
        writer?.hasChanges == true ? documentURL?.lastPathComponent : nil
    }

    func configureCommentSharing() {
        var actions = CommentWorkspace.Actions()
        if canEditFromComments {
            actions.edit = { [weak self] in self?.followComment($0, action: .edit) }
        }
        if workspaceReviewsAvailable {
            actions.draftURL = writer?.hasChanges == true ? documentURL : nil
            if canReviewTopic(creating: true) {
                actions.create = { [weak self] in self?.reviewTopic($0, items: $1, creating: true) }
            }
            if canReviewTopic(creating: false) {
                actions.update = { [weak self] in self?.reviewTopic($0, items: $1, creating: false) }
            }
            actions.share = { [weak self] in self?.prepareReview($0) }
            if activePull == nil && canOpenGitHub {
                actions.openPull = { [weak self] in self?.pullComments() }
            }
        }
        commentsWorkspace.actions = actions
    }

    private var canEditFromComments: Bool {
        let destination = reviewDestination
        return destination == .local || destination.pull != nil
    }

    private func canReviewTopic(creating: Bool) -> Bool {
        guard workspaceReviewsAvailable else { return false }
        if creating { return reviewDestination == .local && canCreatePullFromFiles }
        return canEditFromComments && (canUpdatePullRequest || (documentURL == nil && canOpenGitHub))
    }

    private func reviewTopic(_ topic: String, items: [CommentItem], creating: Bool) {
        guard canReviewTopic(creating: creating), canUseComments(items),
            CommentCollection.topicSections(items).map(\.topic) == [topic]
        else { return commentNotice("changed") }
        reviewPullChanges(creating: creating, topic: topic, comments: items)
    }

    private func prepareReview(_ items: [CommentItem]) {
        guard let window, let root = repositoryRoot, workspaceReviewsAvailable, canUseComments(items) else {
            return commentNotice("changed")
        }
        GitHubReviewSheet.presentSelected(
            on: window, root: root, drafts: items, preferredPull: activePull ?? writer?.reviewPull
        ) { [weak self] pull, pending in
            guard !pending, let self, activePull?.matches(pull) == true, repositoryRoot == root else { return }
            loadPullComments(root: root, pull: pull)
        }
    }

    private func canUseComments(_ items: [CommentItem]) -> Bool {
        workspaceDestination == .comments && reviewContent === commentsWorkspace
            && canVisitWorkspaceSource && commentsWorkspace.canAct(on: items)
    }

    private enum CommentAction { case show, edit, comment, explore }

    private func followComment(_ item: CommentItem, action: CommentAction) {
        guard canUseComments([item]) else {
            commentNotice("changed")
            return
        }
        let destination = reviewDestination
        if action == .edit {
            guard canEditFromComments, item.note.source?.side != "previous"
            else {
                commentNotice("changed")
                return
            }
        }
        if action == .show || action == .edit, let writer, writer.draft.fileURL == item.url,
            !item.note.resolved, item.note.source?.side != "previous"
        {
            guard writer.canPerformCommands else { return commentNotice("busy") }
            review?.reload()
            refreshWritingNotes()
            guard let notes = writer.writingNotes,
                let entry = notes.entries.first(where: { $0.note.id == item.note.id }),
                entry.state == .document || entry.range != nil
            else { return commentNotice("changed") }
            closeReviewBrief()
            writer.showEditor()
            if entry.range != nil { notes.show(item.note.id) }
            return
        }
        guard let target = commentTarget(item, localCopy: action == .edit) else {
            commentNotice("changed")
            return
        }
        guard let controller = target.review else { return }
        controller.reload()
        guard controller.notes.contains(item.note) else {
            target.commentNotice("changed")
            return
        }
        if action == .comment {
            controller.openCommentEditor(item.note)
            return
        }
        if !item.note.isDocument, !controller.focusComment(item.note) {
            target.commentNotice("changed")
            return
        }
        switch action {
        case .edit:
            guard target.canEditMarkdown else {
                target.commentNotice("changed")
                return
            }
            // Keep the pinned review open. Only an identical checkout can
            // carry the original PR back into the new editor's Update action.
            if let pull = destination.pull, target !== self {
                guard let text = target.reader.rawMarkdown, let sessions = target.writingSessions,
                    item.note.source?.digest == PassageAnchor.fingerprint(text),
                    target.repositoryRoot == repositoryRoot, target.canBeginEditing(item.url)
                else {
                    target.commentNotice("changed")
                    return
                }
                sessions.edit(item.url, selection: item.note.source?.range, source: text, owner: target) {
                    [weak self] writer in
                    guard let self, self.reviewDestination.pull?.matches(pull) == true,
                        writer.draft.savedBytes == Data(text.utf8)
                    else { return }
                    writer.reviewOrigin = self
                    writer.reviewPull = pull
                }
            } else {
                target.editMarkdown(nil)
            }
        case .explore:
            guard !item.note.isDocument else {
                target.openAssistant(automatic: true)
                return
            }
            target.relatedPassages.show(explainSelection: true)
        case .show, .comment: break
        }
    }

    private func commentTarget(_ item: CommentItem, localCopy: Bool = false) -> ReaderWindow? {
        if documentURL == item.url, writer == nil, suspendedBrief == nil, !comparison.isPreviewingHistory,
            !localCopy || !comparison.isActive
        {
            closeReviewBrief()
            return self
        }
        if let tab = openReadingTab(for: item.url, matching: { $0.workspaceDestination == .work }) {
            tab.rememberPassageReturn(to: self) {}
            return tab
        }
        guard writer == nil, suspendedBrief == nil, !comparison.isActive, !comparison.isPreviewingHistory,
            onOpenSourceTab == nil, canLeaveDocument()
        else { return nil }
        closeReviewBrief()
        navigate(to: item.url)
        return documentURL == item.url ? self : nil
    }

    private func resumeSuggestion(_ item: CommentItem) {
        guard let id = item.note.evidenceID, let root = knowledgeRoot, let grant = projectIdentity,
            reviewDestination == .local, canUseComments([item])
        else { return }
        Task { [weak self] in
            guard let self else { return }
            var found: KnowledgeFix?
            let checked = await activity.check(knowledgeFixString("checking"), on: commentsWorkspace) { [weak self] in
                guard let self, let index = try? await knowledgeSession.reconcile(root, authorizedBy: grant) else {
                    return false
                }
                found = index.fixes.first { fix in
                    fix.source.url == item.url && fix.source.range == item.note.source?.range
                        && fix.replacement.utf8.elementsEqual(item.note.comment.utf8) && fix.decisionID == id
                }
                return found != nil
            }
            guard checked != nil, canUseComments([item]), knowledgeRoot == root, reviewDestination == .local else {
                return
            }
            guard let found else {
                commentsWorkspace.showException([item], reason: knowledgeFixString("unavailable"))
                return
            }
            inspectChange(found.change, previewed: false, topic: item.topic) { [weak self] in
                self?.canUseComments([item]) == true && self?.projectIdentity == grant
            }
        }
    }

    private func discussComments(_ items: [CommentItem]) {
        guard let first = items.first, canUseComments(items),
            items.allSatisfy({ !$0.isReference && !$0.note.resolved })
        else {
            commentNotice("changed")
            return
        }
        let review = reviewDestination
        let readOnly = review.isReview || review == .history || items.contains { $0.note.source?.side == "previous" }
        let batch = readOnly ? nil : CommentReviewBatch(items: items)
        // Historical and third-party changes may not exist on this checkout.
        // Discuss the quoted material without substituting a local file.
        guard batch != nil || readOnly && items.allSatisfy({ $0.note.isDocument || !$0.note.anchor.quote.isEmpty })
        else {
            let blocked = items.filter { CommentReviewBatch(items: [$0]) == nil }
            commentsWorkspace.showException(
                blocked.isEmpty ? items : blocked, in: items, reason: flowString(blocked.isEmpty ? "smaller" : "stale"))
            return
        }
        let target = readOnly && canAsk ? self : commentTarget(first)
        guard let target else {
            commentNotice("changed")
            return
        }
        if readOnly, target === self { closeReviewBrief() }
        target.openAssistant(automatic: true)
        guard let chat = target.activeAssistant, chat.canReplaceDraft else {
            target.commentNotice("busy")
            return
        }
        if let batch {
            chat.prepareCommentReview(batch, editable: true) {
                CommentCollection.isCurrent(items) && batch.project.current
            }
        } else {
            let quotes = items.map {
                $0.url.lastPathComponent + "\n" + $0.note.anchor.quote + "\n" + $0.note.comment
            }.joined(separator: "\n\n")
            chat.discussFeedback(quotes, scope: .notes) { CommentCollection.isCurrent(items) }
        }
    }

    private func commentNotice(_ key: String) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = workspaceAction(key)
        alert.beginSheetModal(for: window)
    }

    private func presentReviewStart() {
        guard let root = repositoryRoot else { return }
        let host = NSHostingView(
            rootView: ReviewStartView(
                root: root, status: repositoryStatus, draft: unsavedFilename,
                inspect: { [weak self] change in
                    guard let self, self.repositoryRoot == root,
                        self.repositoryStatus.localChanges(in: root).contains(change)
                    else {
                        self?.commentNotice("changed")
                        return
                    }
                    self.openSidebarFile(change.url)
                },
                open: canOpenGitHub ? { [weak self] in self?.reviewPullRequest() } : nil,
                create: canCreatePullFromFiles ? { [weak self] in self?.createPullFromFiles() } : nil,
                update: canUpdatePullRequest ? { [weak self] in self?.updatePullRequest() } : nil,
                comments: { [weak self] in self?.showWorkspace(.comments) }
            ))
        host.sizingOptions = []
        host.identifier = NSUserInterfaceItemIdentifier("ReviewStart")
        presentReviewBrief(host, title: ReaderWorkspaceDestination.reviews.title, destination: .reviews) {}
    }
}

private struct ReviewStartView: View {
    let root: URL
    @ObservedObject var status: ReaderRepositoryStatus
    var draft: String?
    let inspect: (GitChange) -> Void
    let open: (() -> Void)?
    let create: (() -> Void)?
    let update: (() -> Void)?
    let comments: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(root.lastPathComponent).font(.subheadline).foregroundStyle(.secondary)
                Text(ReaderWorkspaceDestination.reviews.title).font(.largeTitle.bold())
                if let open {
                    row("arrow.triangle.pull", PullRequestWorkspace.Action.open.title, "open", open)
                }
                row("bubble.left.and.bubble.right", ReaderWorkspaceDestination.comments.title, "collect", comments)
                if create != nil || update != nil { Divider() }
                if let draft, create != nil || update != nil {
                    Label(String(format: workspaceAction("saveFirst"), draft), systemImage: "square.and.arrow.down")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let create {
                    row("plus.square.on.square", PullPublication.create.title(saving: draft != nil), "create", create)
                }
                if let update {
                    row("arrow.up.circle", PullPublication.update.title(saving: draft != nil), "update", update)
                }
                let changes = status.localChanges(in: root)
                if !changes.isEmpty {
                    Divider()
                    Text(localized("changes.only")).font(.headline)
                    LazyVStack(alignment: .leading) {
                        ForEach(changes, id: \.path) { file in
                            if let marker = FileMarker(file.status, folder: false) {
                                Button {
                                    inspect(file)
                                } label: {
                                    HStack {
                                        Image(systemName: marker.symbol).foregroundStyle(Color(nsColor: marker.color))
                                            .frame(width: 24).accessibilityHidden(true)
                                        Text(verbatim: file.path).lineLimit(2).truncationMode(.middle)
                                            .multilineTextAlignment(.leading)
                                        Spacer()
                                        Text(marker.description).foregroundStyle(.secondary)
                                    }.padding(.vertical, 6).contentShape(Rectangle())
                                }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .padding().frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, _ perform: @escaping () -> Void) -> some View
    {
        Button(action: perform) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(workspaceAction(detail)).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
            }.padding(.vertical, 8).padding(.horizontal, 4).contentShape(Rectangle())
        }.buttonStyle(.borderless)
    }
}
