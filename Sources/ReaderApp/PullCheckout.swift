import Foundation

/// The sheet pins the selected GitHub revisions and the two relevant local refs.
/// Fetching is deferred until the author confirms the repository and branch.
struct PullCheckout: Sendable {
    let root: URL
    let repository: String
    let pull: GitHubReviewClient.Pull
    let login: String
    let currentBranch: String
    let currentHead: String
    let localHead: String?
    let needsFetch: Bool

    var isCurrent: Bool {
        currentBranch.utf8.elementsEqual(pull.head.ref.utf8) && currentHead == pull.head.sha
    }
}

enum PullCheckoutError: String, LocalizedError {
    case checkoutUnsupported, checkoutDirty, checkoutBusy, checkoutDiverged, checkoutChanged
    case checkoutFetchFailed, checkoutFailed
    var errorDescription: String? { pullRequestString(rawValue) }
}

extension GitHubReviewClient.Pull {
    func supportsCheckout(in repository: String) -> Bool {
        state == "open" && belongs(to: repository) && head.repo?.name.lowercased() == repository.lowercased()
            && base.ref != head.ref && GitInspection.isCommitID(head.sha)
    }
}

extension GitHubReviewClient {
    func prepareCheckout(_ pull: Pull) throws -> PullCheckout {
        try Task.checkCancellation()
        let repository = try origin()
        guard pull.supportsCheckout(in: repository),
            GitInspection.isCommitID(pull.base.sha),
            pull.base.sha.utf8.count == pull.head.sha.utf8.count
        else { throw PullCheckoutError.checkoutUnsupported }
        let local = PullCheckoutGit(root: root)
        try local.checkNames(pull)
        let login = try verifyCheckoutTarget(pull, repository: repository)
        return try local.snapshot(pull, repository: repository, login: login)
    }

    private func verifyCheckoutTarget(_ pull: Pull, repository: String) throws -> String {
        let target = try PullRequestTarget(input: String(pull.number), repository: repository)
        let login = try signedInLogin()
        let current = try pullRequest(target)
        guard current.state == "open", current.matches(pull),
            try remoteRevision(repository: repository, branch: pull.head.ref) == pull.head.sha,
            try origin() == repository
        else { throw PullCheckoutError.checkoutChanged }
        return login
    }

    func checkOut(
        _ preview: PullCheckout,
        fetch: @Sendable (PullCheckout) throws -> Void = { try PullCheckoutGit.fetch($0) }
    ) async throws {
        try Task.checkCancellation()
        guard preview.root == root, preview.repository == (try origin()) else {
            throw PullCheckoutError.checkoutChanged
        }
        let local = PullCheckoutGit(root: root)
        func revalidate() throws -> PullCheckout {
            let actual = try prepareCheckout(preview.pull)
            guard actual.repository == preview.repository, actual.login == preview.login,
                actual.currentBranch.utf8.elementsEqual(preview.currentBranch.utf8),
                actual.currentHead == preview.currentHead, actual.localHead == preview.localHead
            else { throw PullCheckoutError.checkoutChanged }
            return actual
        }
        if try revalidate().needsFetch {
            guard preview.needsFetch else { throw PullCheckoutError.checkoutChanged }
            do { try fetch(preview) } catch {
                try Task.checkCancellation()
                throw PullCheckoutError.checkoutFetchFailed
            }
            guard try !revalidate().needsFetch else { throw PullCheckoutError.checkoutFetchFailed }
        }
        guard !preview.isCurrent else { return }
        // Cancellation is safe through the last preflight. Once Git starts writing
        // working files, let the command finish even if the sheet closes.
        try Task.checkCancellation()
        try await Task.detached(priority: .userInitiated) { try local.apply(preview) }.value
    }
}
