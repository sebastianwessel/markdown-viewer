import Foundation

/// One pinned request per tab. Keep loading, failure and reusable feedback
/// mutually exclusive, including while a previous network call is unwinding.
@MainActor
final class PullFeedbackSession {
    typealias Pull = GitHubReviewClient.Pull
    private enum Phase {
        case idle
        case loading
        case loaded(PullRequestComments)
        case failed(String?)
    }

    private var phase = Phase.idle
    private var destination: (root: URL, pull: Pull)?
    private var request: Task<Void, Never>?
    private var mayReuse = false

    deinit { request?.cancel() }

    var feedback: PullRequestComments? {
        guard case .loaded(let list) = phase else { return nil }
        return list
    }

    func matches(_ root: URL?, _ pull: Pull) -> Bool {
        guard let destination else { return false }
        return root == destination.root && destination.pull.matches(pull)
    }

    func invalidateCheckout() { mayReuse = false }

    func takeInitialComments(in root: URL, for pull: Pull?) -> PullRequestComments? {
        guard mayReuse, let pull, matches(root, pull), let feedback else { return nil }
        mayReuse = false
        return feedback
    }

    func reset() {
        request?.cancel()
        request = nil
        destination = nil
        phase = .idle
        mayReuse = false
    }

    func bind(root: URL, pull: Pull) {
        reset()
        destination = (root, pull)
        mayReuse = true
    }

    func load(root: URL, pull: Pull, completed: @escaping (PullRequestComments?, String?) -> Void) {
        bind(root: root, pull: pull)
        phase = .loading
        request = Task {
            let client = GitHubReviewClient(root: root)
            do {
                let origin = try await client.origin()
                guard pull.belongs(to: origin) else { throw GitHubReviewError.stale }
                let target = try PullRequestTarget(input: "#\(pull.number)", repository: origin)
                try Task.checkCancellation()
                let result = try await client.allFeedback(target)
                if !Task.isCancelled { completed(result, nil) }
            } catch {
                if !Task.isCancelled { completed(nil, (error as? GitHubReviewError)?.message) }
            }
        }
    }

    @discardableResult
    func receive(_ list: PullRequestComments?, in root: URL?, for pull: Pull, notice: String? = nil) -> Bool {
        guard matches(root, pull) else { return false }
        request?.cancel()
        request = nil
        if let list {
            phase = list.matchesDestination(pull) ? .loaded(list) : .failed(decisionString("stale"))
        } else {
            phase = .failed(notice)
        }
        return true
    }

    func display(in report: PullReviewReport) {
        guard let destination, destination.pull.matches(report.pull) else { return }
        report.notice = nil
        switch phase {
        case .failed(let reason):
            report.notice = reason
            report.update(nil, failed: true)
        case .loading:
            report.update(nil, failed: false)
            report.refreshing = true
        case .loaded(let list): report.update(list, failed: false)
        case .idle: report.update(nil, failed: false)
        }
    }
}
