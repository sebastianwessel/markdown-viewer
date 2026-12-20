import Foundation
import ReaderRendering

struct PullUpdatePreview: Sendable {
    let root: URL
    let path: String
    let repository: String
    let number: Int
    let branch: String
    let head: String
    let login: String
    let email: String
    let original: String
    let current: String
    let pendingCommit: String?
    let message: String
    let base: GitHubReviewClient.Pull.Branch

    static func isValidSummary(_ summary: String) -> Bool {
        !summary.isEmpty && summary.count <= 256 && summary.rangeOfCharacter(from: .controlCharacters) == nil
            && !summary.contains(where: \.isNewline)
    }
}

enum PullUpdateResult: Equatable, Sendable {
    case pushed(String)
    case committed(String)
    case uncertain(String)
    case indexFailure(String)
}

enum PullUpdateError: String, LocalizedError {
    case checkoutRequired, changeRequired, stagedFile, unsafeCheckout, commitFailed, updateChanged, ambiguousPull,
        invalidSummary
    var errorDescription: String? { pullRequestString(rawValue) }
}

extension GitHubReviewClient {
    private struct CommitAuthor: Decodable {
        let login: String
        let id: Int
        var email: String { "\(id)+\(login)@users.noreply.github.com" }
    }

    private func commitAuthor() throws -> CommitAuthor {
        let account: CommitAuthor = try read("user")
        guard account.id > 0, account.login.range(of: #"\A[a-zA-Z0-9_-]+\z"#, options: .regularExpression) != nil
        else { throw GitHubReviewError.signIn }
        return account
    }

    private func isSource(_ pull: Pull, repository: String, branch: String) -> Bool {
        pull.state == "open" && pull.belongs(to: repository)
            && pull.head.repo?.name.lowercased() == repository.lowercased()
            && pull.head.ref.utf8.elementsEqual(branch.utf8) && pull.base.ref != branch
            && GitInspection.isCommitID(pull.head.sha)
    }

    func prepareUpdate(file: URL, preferred: Pull? = nil, saved: Data? = nil) throws -> PullUpdatePreview {
        let local = PullUpdateGit(root: root)
        let path = try local.path(of: file)
        let checkout = try checkout()
        let branch = try local.branch()
        let pull: Pull
        if let preferred {
            guard isSource(preferred, repository: checkout.repository, branch: branch) else {
                throw PullUpdateError.checkoutRequired
            }
            let target = try PullRequestTarget(input: String(preferred.number), repository: checkout.repository)
            pull = try pullRequest(target)
            guard preferred.matches(pull) else { throw PullUpdateError.updateChanged }
        } else {
            let candidates = try openPulls(in: checkout.repository).filter {
                isSource($0, repository: checkout.repository, branch: branch)
            }
            guard candidates.count == 1, let match = candidates.first else { throw PullUpdateError.ambiguousPull }
            pull = match
        }
        guard isSource(pull, repository: checkout.repository, branch: branch) else {
            throw PullUpdateError.checkoutRequired
        }
        let author = try commitAuthor()
        let current = try local.savedFile(path)
        if let saved, saved != Data(current.utf8) { throw PullUpdateError.updateChanged }
        guard let original = try GitInspection().reviewText(path: path, commit: pull.head.sha, root: root) else {
            throw PullUpdateError.checkoutRequired
        }
        guard !current.utf8.elementsEqual(original.utf8) else { throw PullUpdateError.changeRequired }
        let pending = checkout.head == pull.head.sha ? nil : checkout.head
        let message =
            try pending.map { try local.summary(of: $0) }
            ?? String(format: pullRequestString("updateMessage"), file.lastPathComponent)
        let preview = PullUpdatePreview(
            root: root, path: path, repository: checkout.repository, number: pull.number, branch: branch,
            head: pull.head.sha, login: author.login, email: author.email, original: original, current: current,
            pendingCommit: pending, message: message, base: pull.base)
        try local.validate(preview, commit: pending)
        return preview
    }

    /// The displayed file is the only input. Never infer a different destination on retry.
    func publishUpdate(
        _ preview: PullUpdatePreview, message: String, retry: String?,
        push: @Sendable (PullUpdatePreview, String) throws -> Void = { try PullUpdateGit.push($0, commit: $1) }
    ) throws -> PullUpdateResult {
        let local = PullUpdateGit(root: root)
        let pending = retry ?? preview.pendingCommit
        let summary = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PullUpdatePreview.isValidSummary(summary) else { throw PullUpdateError.invalidSummary }
        guard root == preview.root, try origin() == preview.repository else { throw PullUpdateError.updateChanged }
        let target = try PullRequestTarget(input: String(preview.number), repository: preview.repository)
        func remoteHead() throws -> String {
            let author = try commitAuthor()
            let pull = try pullRequest(target)
            guard author.login == preview.login, author.email == preview.email,
                isSource(pull, repository: preview.repository, branch: preview.branch),
                preview.base.matches(pull.base), try origin() == preview.repository,
                try remoteRevision(repository: preview.repository, branch: preview.branch) == pull.head.sha
            else { throw PullUpdateError.updateChanged }
            return pull.head.sha
        }
        let remote: String
        do {
            remote = try remoteHead()
        } catch GitHubReviewError.cannotRead {
            if let pending { return .uncertain(pending) }
            throw GitHubReviewError.cannotRead
        }
        try local.validate(preview, commit: pending)
        func confirmed(_ commit: String) -> PullUpdateResult {
            local.recordPush(preview, commit: commit)
            return .pushed(commit)
        }
        if let pending, remote == pending { return confirmed(pending) }
        guard remote == preview.head else { throw PullUpdateError.updateChanged }
        let sha: String
        if let pending {
            sha = pending
        } else {
            do {
                sha = try local.commit(preview, message: summary)
            } catch let failure as PullUpdateGit.Incomplete {
                return .indexFailure(failure.commit)
            }
        }

        // If the local commit succeeded, nothing below may roll it back or make another commit.
        do {
            if pending == nil {
                let latest = try remoteHead()
                if latest == sha { return confirmed(sha) }
                guard latest == preview.head else { return .committed(sha) }
            }
            try local.validate(preview, commit: sha)
            guard try origin() == preview.repository else { return .committed(sha) }
        } catch { return .committed(sha) }
        // A dropped connection can race a successful ref update. Check both the PR and the branch.
        let sent = (try? push(preview, sha)) != nil
        guard let actual = try? remoteHead() else { return .uncertain(sha) }
        if actual == sha { return confirmed(sha) }
        return !sent && actual == preview.head ? .committed(sha) : .uncertain(sha)
    }
}
