import Foundation

/// Window-local cache of a checkout's verified github.com origin. This reads
/// local config only. Network and account checks still require an explicit action.
@MainActor
final class GitHubAvailability {
    private var root: URL?
    private var origin: String?
    private var lookup: Task<Void, Never>?
    var onChange: (() -> Void)?

    func repository(in root: URL?) -> String? {
        guard let root, root == self.root else { return nil }
        return origin
    }

    func refresh(root: URL?, force: Bool = false) {
        guard ReaderDistribution.current.supportsExternalTools, force || self.root != root else { return }
        lookup?.cancel()
        if self.root != root {
            self.root = root
            origin = nil
            onChange?()
        }
        guard let root else { return }
        lookup = Task { [weak self] in
            let result = try? await GitHubReviewClient(root: root).origin()
            guard !Task.isCancelled, let self, self.root == root, origin != result else { return }
            origin = result
            onChange?()
        }
    }
}
