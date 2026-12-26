import AppKit

enum PullPublication {
    case create, update

    func title(saving: Bool) -> String {
        if saving { return workspaceAction(self == .create ? "saveCreate" : "saveUpdate") }
        return self == .create ? pullRequestString("createFromFiles") : pullUpdateString("menu")
    }

    @MainActor
    func available(in reader: ReaderWindow, fromFolder: Bool) -> Bool {
        switch self {
        case .create: reader.canCreatePullFromFiles
        case .update: reader.canUpdatePullRequest || (fromFolder && reader.canOpenGitHub)
        }
    }
}

/// A single save, preview and publication cycle. Pin both the submitting
/// tab and its original writer. A later tab with the same path cannot take
/// over a pending review or publish an earlier selection.
@MainActor
final class PullPublicationReview {
    private weak var owner: ReaderWindow?
    private weak var origin: ReaderWindow?
    private let action: PullPublication
    private let scope: CommitTopics.Scope
    private let integrity: ReviewSources.Scope
    private let root: URL
    private let file: URL?
    private let editorID: ObjectIdentifier?
    private let includedFiles: Set<URL>?
    private let includesDraft: Bool
    private let preferred: GitHubReviewClient.Pull?
    private let client: GitHubReviewClient
    private let sessions: WritingSessions
    private var expected: Data?
    private var preparedWriters: [String: ObjectIdentifier] = [:]
    private var published: PullUpdatePreview?

    init?(
        owner: ReaderWindow, action: PullPublication, topic: String?, comments: [CommentItem]?,
        includedFiles: Set<URL>? = nil
    ) {
        guard let root = owner.repositoryRoot else { return nil }
        let document = owner.documentURL
        let source = comments?.first(where: { $0.url == document })?.url ?? comments?.first?.url
        let fromFolder = document == nil && source != nil && topic != nil
        guard action.available(in: owner, fromFolder: fromFolder) else { return nil }
        self.owner = owner
        self.action = action
        self.root = root
        origin = owner.writer?.reviewOrigin ?? owner
        self.includedFiles = includedFiles
        includesDraft =
            includedFiles.map { urls in document.map(urls.contains) == true } ?? (topic == nil || document == source)
        file = includesDraft ? document : includedFiles?.min(by: { $0.path < $1.path }) ?? source
        preferred = owner.writer?.reviewPull ?? owner.activePull
        editorID = owner.writer.map(ObjectIdentifier.init)
        sessions = owner.writingSessions ?? WritingSessions()
        client = GitHubReviewClient(root: root)
        integrity = ReviewSources.Scope(root: root, grant: owner.knowledgeRoot)
        scope = CommitTopics.Scope(
            folder: owner.projectAccessCurrent ? owner.openedProjectRoot : nil,
            document: document, requested: topic, selectedComments: comments)
    }

    func begin() {
        guard let owner, owner.window != nil else { return }
        if includesDraft, let writer = owner.writer, writer.hasChanges {
            writer.save(asCopy: false) { [self] saved in if saved { present() } }
        } else {
            present()
        }
    }

    private var current: ReaderWindow? {
        guard let owner, owner.documentURL == scope.document, owner.repositoryRoot == root,
            owner.writer.map(ObjectIdentifier.init) == editorID,
            !includesDraft || owner.writer?.hasChanges != true,
            integrity.grant == nil || (integrity.folder != nil && integrity.grant == owner.knowledgeRoot),
            scope.folder == nil || (owner.projectAccessCurrent && owner.openedProjectRoot == scope.folder)
        else { return nil }
        return owner
    }

    private func present() {
        guard let owner = current, let window = owner.window,
            action.available(in: owner, fromFolder: scope.document == nil && file != nil)
        else { return }
        expected = includesDraft ? owner.writer?.draft.savedBytes : nil
        switch action {
        case .create:
            PullUpdateSheet.presentCreation(
                on: window, scope: scope, integrity: integrity, review: reviewIssues,
                prepare: prepare, publish: publishCreation,
                completion: finish)
        case .update:
            PullUpdateSheet.present(
                on: window, scope: scope, integrity: integrity, review: reviewIssues,
                prepare: prepare, publish: publishUpdate, completion: finish)
        }
    }

    private func reviewIssues(_ report: KnowledgeIntegrity) {
        guard let owner = current, owner.knowledgeRoot == report.index.root else { return }
        owner.showIntegrity(report, outgoing: true)
    }

    private func validate(_ preview: PullUpdatePreview? = nil) throws -> NSWindow {
        guard let owner = current, let window = owner.window,
            !includesDraft || owner.writer?.draft.savedBytes == expected,
            scope.selectedComments.map(CommentCollection.isCurrent) != false
        else { throw PullUpdateError.updateChanged }
        if let preview, !sessions.validatePullUpdate(preview, sheetHost: window, writers: preparedWriters) {
            throw PullUpdateError.unsavedDraft
        }
        return window
    }

    private func prepare() async throws -> PullUpdatePreview {
        _ = try validate()
        let preview: PullUpdatePreview
        switch action {
        case .create: preview = try await client.prepareCreation(file: file, saved: expected)
        case .update:
            guard let file else { throw PullUpdateError.checkoutRequired }
            preview = try await client.prepareUpdate(file: file, preferred: preferred, saved: expected)
        }
        try Task.checkCancellation()
        let window = try validate()
        var filtered = try sessions.filterPullUpdate(preview, sheetHost: window)
        if let includedFiles {
            try filtered.selectOnly(includedFiles)
        }
        preparedWriters = sessions.pullUpdateWriters(filtered)
        return filtered
    }

    private func publishCreation(
        _ preview: PullUpdatePreview, message: String, details: PullCreationDetails, retry: String?
    ) async throws -> PullUpdateResult {
        _ = try validate(preview)
        return try await sessions.withGitOperation(in: root) {
            try await client.publishCreation(preview, message: message, details: details, retry: retry)
        }
    }

    private func publishUpdate(
        _ preview: PullUpdatePreview, message: String, retry: String?
    ) async throws -> PullUpdateResult {
        _ = try validate(preview)
        let result = try await sessions.withGitOperation(in: root) {
            try await client.publishUpdate(preview, message: message, retry: retry)
        }
        if case .pushed = result { published = preview }
        return result
    }

    private func finish(_ result: PullUpdateResult) {
        // A local commit changes HEAD even when the push could not be verified.
        sessions.refreshPullStatuses(in: root, submitting: owner, branchesChanged: action == .create)
        guard case .pushed(let sha) = result, let published else { return }
        origin?.rememberPublishedReplies(published, head: sha)
        sessions.didPublishPullUpdate(published, head: sha, sheetHost: owner?.window, skipSource: origin)
        if owner?.writingSessions == nil, let file, published.fullyIncludes(file) {
            owner?.writer?.reviewComment = nil
        }
        if let preferred {
            DispatchQueue.main.async { [weak origin, root] in
                origin?.refreshUpdatedPull(preferred, in: root, head: sha)
            }
        }
    }
}

extension ReaderWindow {
    func reviewPullChanges(
        creating: Bool, topic: String? = nil, comments: [CommentItem]? = nil, includedFiles: Set<URL>? = nil
    ) {
        PullPublicationReview(
            owner: self, action: creating ? .create : .update, topic: topic, comments: comments,
            includedFiles: includedFiles)?.begin()
    }
}
