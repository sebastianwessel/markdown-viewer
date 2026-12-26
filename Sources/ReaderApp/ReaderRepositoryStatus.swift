import Combine
import Foundation

/// One tab can have a working-tree scan, a folder comparison lookup or a
/// shared post-push refresh in flight. Only the latest may publish results.
@MainActor
final class ReaderRepositoryStatus: ObservableObject {
    enum Phase { case outsideRepository, loading, ready, unavailable }
    enum Destination {
        case review(URL, PullRequestComment.Anchor?)
        case sidebar(URL)
    }
    enum FirstChange {
        case file(GitChange)
        case noMarkdown
        case unavailable
    }

    private(set) var root: URL?
    private(set) var baseline: GitComparisonBaseline = .workingTree
    @Published private(set) var phase: Phase = .outsideRepository
    @Published private(set) var files = [String: GitChange]()

    /// A comparison can show a different branch or even a different author's
    /// work. Only a current working-tree scan belongs on the publication page.
    func localChanges(in repository: URL) -> [GitChange] {
        guard phase == .ready, root == repository, baseline == .workingTree else { return [] }
        return files.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
    private var request: Task<Void, Never>?
    private var revision = 0
    private var sharedRoot: URL?
    private var pending: Destination?

    var isLoading: Bool { phase == .loading }
    var scanning: Bool { request != nil }
    var isBusy: Bool { isLoading || scanning }
    var awaitingReview: Bool {
        if case .review = pending { return true }
        return false
    }

    static func repository(containing file: URL?, folder: URL? = nil, snapshot: URL? = nil) -> URL? {
        guard ReaderDistribution.current.supportsExternalTools else { return nil }
        if let snapshot {
            return GitInspection.root(containing: snapshot)?.path == snapshot.path ? snapshot : nil
        }
        guard let directory = file?.deletingLastPathComponent() ?? folder else { return nil }
        return GitInspection.root(containing: directory)
    }

    func display(_ project: ProjectChanges?, in root: URL?, baseline: GitComparisonBaseline, loading: Bool) {
        cancel()
        self.root = root
        self.baseline = baseline
        if root == nil {
            phase = .outsideRepository
        } else if loading {
            phase = .loading
        } else {
            phase = project == nil ? .unavailable : .ready
        }
        files = Dictionary(
            (project?.markdown ?? []).map { ($0.url.path, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    func change(at url: URL) -> GitChange? {
        files[url.path]
            ?? files.values.first {
                guard let old = $0.oldPath else { return false }
                return $0.root.appendingPathComponent(old).path == url.path
            }
    }

    // Ordinary links, Back, editing or an explicit mode choice revoke a
    // pending click. A guided review owns its comment and takes precedence.
    func deferReview(at url: URL, comment: PullRequestComment.Anchor? = nil) {
        pending = .review(url, comment)
    }

    func deferSelection(at url: URL) {
        if !awaitingReview { pending = .sidebar(url) }
    }

    func clearSelection() {
        if case .sidebar = pending { pending = nil }
    }

    func clearReview() {
        if awaitingReview { pending = nil }
    }

    func clearDestination() { pending = nil }

    func takeDestination(for document: URL?) -> Destination? {
        guard !isLoading else { return nil }
        defer { pending = nil }
        switch pending {
        case .review(let url, _) where url == document: return pending
        case .sidebar(let url) where url == document && phase == .ready: return pending
        default: return nil
        }
    }

    func cancel() {
        request?.cancel()
        request = nil
        sharedRoot = nil
        revision &+= 1
    }

    func beginSharedRefresh(in root: URL) -> Int {
        cancel()
        sharedRoot = root
        return revision
    }

    func acceptsSharedRefresh(in root: URL, revision: Int) -> Bool {
        !awaitingReview && sharedRoot == root && self.revision == revision
    }

    func refresh(
        in root: URL,
        scan: @escaping @Sendable (URL) async throws -> ProjectChanges = {
            try await GitInspection().projectChanges(in: $0)
        },
        completion: @escaping (ProjectChanges?) -> Void
    ) {
        load({ try await scan(root) }, completion: completion)
    }

    /// A folder can open a review on a deleted Markdown file. Match a
    /// requested comment first, then fall back to the first changed file.
    func firstChange(
        in root: URL, baseline: GitComparisonBaseline, pull: GitHubReviewClient.Pull?, path: String?,
        completion: @escaping (FirstChange) -> Void
    ) {
        load(
            { () async throws -> [GitChange] in
                if let pull {
                    return try await GitInspection().pullRequestFiles(
                        in: root, base: pull.base.sha, head: pull.head.sha)
                }
                guard case .branch(let ref) = baseline else { throw GitInspectionError.unsupported }
                return try await GitInspection().changes(in: root, against: ref)
            },
            completion: { files in
                guard let files else { return completion(.unavailable) }
                guard let file = files.first(where: { $0.path == path }) ?? files.first else {
                    return completion(.noMarkdown)
                }
                completion(.file(file))
            })
    }

    private func load<Value: Sendable>(
        _ fetch: @escaping @Sendable () async throws -> Value, completion: @escaping (Value?) -> Void
    ) {
        cancel()
        let current = revision
        request = Task { [weak self] in
            let result = try? await fetch()
            guard !Task.isCancelled, let self, revision == current else { return }
            request = nil
            completion(result)
        }
    }

    deinit { request?.cancel() }
}
