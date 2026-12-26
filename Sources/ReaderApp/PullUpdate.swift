import Foundation
import ReaderRendering

struct PullUpdateFile: Sendable {
    let path: String
    let original: String?
    let current: String
}

struct PullUpdatePreview: Sendable {
    let root: URL
    private(set) var files: [PullUpdateFile]
    var selection: IndexSet
    let repository: String
    let number: Int?
    var branch: String
    let head: String
    let login: String
    let email: String
    let pendingCommit: String?
    let pendingMessage: String?
    let base: GitHubReviewClient.Pull.Branch
    var unsavedTabs = 0
    var topics: [PullUpdateTopic] = []

    var selectedFiles: [PullUpdateFile] {
        guard selection.last.map({ $0 < files.count }) != false else { return [] }
        return selection.map { files[$0] }
    }

    var message: String {
        if let first = topics.first { return first.message }
        if let pendingMessage { return pendingMessage }
        if selection.count == 1, let file = selectedFiles.first {
            return String(
                format: pullRequestString(file.original == nil ? "addMessage" : "updateMessage"),
                (file.path as NSString).lastPathComponent)
        }
        return pullRequestString(number == nil ? "newFilesMessage" : "updateMultiple")
    }

    func filteringFiles(_ include: (PullUpdateFile) -> Bool) throws -> Self {
        var result = self
        result.files = []
        result.selection = []
        for (index, file) in files.enumerated() where include(file) {
            if selection.contains(index) { result.selection.insert(result.files.count) }
            result.files.append(file)
        }
        guard !result.files.isEmpty, pendingCommit == nil || result.files.count == files.count else {
            throw PullUpdateError.unsavedDraft
        }
        return result
    }

    /// Keep a handoff from approved drafts exact even if a different tab is active.
    mutating func selectOnly(_ urls: Set<URL>) throws {
        let paths = Set(urls.map { Data($0.standardizedFileURL.path.utf8) })
        let matching = IndexSet(
            files.indices.filter {
                paths.contains(Data(root.appendingPathComponent(files[$0].path).path.utf8))
            })
        guard !matching.isEmpty, matching.count == paths.count, pendingCommit == nil || matching == selection
        else { throw PullUpdateError.updateChanged }
        selection = matching
    }

    static func isValidSummary(_ summary: String) -> Bool {
        !summary.isEmpty && summary.count <= 256 && summary.rangeOfCharacter(from: .controlCharacters) == nil
            && !summary.contains(where: \.isNewline)
    }
}

enum PullUpdateResult: Equatable, Sendable {
    case created(String, URL)
    case branchPushed(String)
    case pushed(String)
    case committed(String)
    case uncertain(String)
    case indexFailure(String)
}

enum PullUpdateError: String, LocalizedError {
    case authorRequired, checkoutRequired, changeRequired, stagedFile, unsafeCheckout, commitFailed, updateChanged,
        ambiguousPull,
        invalidSummary, unsavedDraft, selectFiles, updateTooLarge, branchSupport, branchExists, invalidBranch,
        baseNotPushed, creationChanged, noProposedFiles, reviewPendingCommits
    case missingTitle, invalidTitle, descriptionTooLong, invalidDescription
    var errorDescription: String? { self == .authorRequired ? handoffString(rawValue) : pullRequestString(rawValue) }
}

extension GitHubReviewClient.Pull {
    func withHead(_ sha: String) -> Self {
        Self(
            number: number, title: title, state: state,
            head: Branch(ref: head.ref, sha: sha, repo: head.repo), base: base, user: user)
    }
}

extension GitHubReviewClient {
    struct CommitAuthor: Decodable {
        let login: String
        let id: Int
        var email: String { "\(id)+\(login)@users.noreply.github.com" }
    }

    func commitAuthor() throws -> CommitAuthor {
        let account: CommitAuthor = try read("user")
        guard account.id > 0, account.login.range(of: #"\A[a-zA-Z0-9_-]+\z"#, options: .regularExpression) != nil
        else { throw GitHubReviewError.signIn }
        return account
    }

    private func isSource(_ pull: Pull, repository: String, branch: String) -> Bool {
        pull.supportsCheckout(in: repository) && pull.head.ref.utf8.elementsEqual(branch.utf8)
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
        guard pull.user?.login.lowercased() == author.login.lowercased() else {
            throw PullUpdateError.authorRequired
        }
        let pending = checkout.head == pull.head.sha ? nil : checkout.head
        let pendingMessage = try pending.map { try local.summary(of: $0) }
        let files = try local.reviewFiles(
            at: pull.head.sha, pending: pending, active: path, saved: saved,
            newPaths: pending == nil ? try PullUpdateGit.untrackedMarkdown(in: root) : nil)
        let selection: IndexSet
        if pending != nil {
            selection = IndexSet(files.indices)
        } else if let index = files.firstIndex(where: { $0.original != nil && $0.path.utf8.elementsEqual(path.utf8) }) {
            selection = [index]
        } else {
            selection = []
        }
        var preview = PullUpdatePreview(
            root: root, files: files, selection: selection, repository: checkout.repository, number: pull.number,
            branch: branch, head: pull.head.sha, login: author.login, email: author.email,
            pendingCommit: pending, pendingMessage: pendingMessage, base: pull.base)
        try local.validateCheckout(preview, commit: pending)
        if let pending {
            try preview.recoverTopics(local)
            do {
                try local.verifyCommit(pending, for: preview)
            } catch PullUpdateError.checkoutRequired {
                // A net diff alone cannot establish which changes were approved per commit.
                throw PullUpdateError.reviewPendingCommits
            }
        }
        return preview
    }

    /// The reviewed selection is the only input. Never infer a different destination on retry.
    func publishUpdate(
        _ preview: PullUpdatePreview, message: String, retry: String?,
        push: @Sendable (PullUpdatePreview, String) throws -> Void = { try PullUpdateGit.push($0, commit: $1) }
    ) async throws -> PullUpdateResult {
        let local = PullUpdateGit(root: root)
        guard !preview.selectedFiles.isEmpty else { throw PullUpdateError.selectFiles }
        let pending = retry ?? preview.pendingCommit
        let summary = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PullUpdatePreview.isValidSummary(summary),
            preview.topics.first.map({ $0.message.utf8.elementsEqual(summary.utf8) }) != false
        else { throw PullUpdateError.invalidSummary }
        guard root == preview.root, try origin() == preview.repository else { throw PullUpdateError.updateChanged }
        guard let number = preview.number else {
            throw PullUpdateError.updateChanged
        }
        let target = try PullRequestTarget(input: String(number), repository: preview.repository)
        func remoteRevisions(observing commit: String?) throws -> (pull: String, branch: String) {
            let author = try commitAuthor()
            let pull = try pullRequest(target)
            guard author.login == preview.login, author.email == preview.email,
                pull.user?.login.lowercased() == author.login.lowercased(),
                isSource(pull, repository: preview.repository, branch: preview.branch),
                preview.base.matches(pull.base), try origin() == preview.repository
            else { throw PullUpdateError.updateChanged }
            if let commit, pull.head.sha == commit { preview.rememberPush(commit) }
            let branch = try remoteRevision(repository: preview.repository, branch: preview.branch)
            if let commit, branch == commit { preview.rememberPush(commit) }
            return (pull.head.sha, branch)
        }
        let remote: (pull: String, branch: String)
        do {
            remote = try remoteRevisions(observing: pending)
        } catch let failure as GitHubReviewError {
            // The previous push may already have succeeded. A failed read is
            // never permission to send it again or create a second commit.
            if let pending,
                [.cannotRead, .offline, .rateLimited, .insufficientAccess, .notFound, .signIn, .missingCLI]
                    .contains(failure)
            {
                return .uncertain(pending)
            }
            throw failure
        }
        try local.validate(preview, commit: pending)
        let tracking = local.trackingTip(preview)
        func confirmed(_ commit: String) -> PullUpdateResult {
            preview.clearTopics(commit)
            if let tracking { local.recordPush(preview, commit: commit, replacing: tracking) }
            return .pushed(commit)
        }
        // A retry can see the same GitHub lag as the original push. Once
        // either endpoint has our commit, only read until both agree.
        if remote.pull != remote.branch {
            guard let pending, Set([remote.pull, remote.branch]) == Set([preview.head, pending]) else {
                throw PullUpdateError.updateChanged
            }
            return await confirmDelivery(pending, rejected: false)
        }
        if let pending, remote.pull == pending { return confirmed(pending) }
        guard remote.pull == preview.head else { throw PullUpdateError.updateChanged }
        if let pending, preview.pushAccepted(pending) {
            return await confirmDelivery(pending, rejected: false)
        }
        let sha: String
        if let pending {
            sha = pending
        } else {
            do {
                sha = try local.commit(preview, message: summary)
                preview.rememberTopics(sha)
            } catch let failure as PullUpdateGit.Incomplete {
                return .indexFailure(failure.commit)
            }
        }

        // If the local commit succeeded, nothing below may roll it back or make another commit.
        do {
            if pending == nil {
                let latest = try remoteRevisions(observing: sha)
                if latest.pull == sha && latest.branch == sha { return confirmed(sha) }
                if preview.pushAccepted(sha) { return await confirmDelivery(sha, rejected: false) }
                guard latest.pull == preview.head, latest.branch == preview.head else { return .committed(sha) }
            }
            try local.validate(preview, commit: sha)
            guard try origin() == preview.repository else { return .committed(sha) }
        } catch { return .committed(sha) }
        // A dropped connection can race a successful ref update. Check both the PR and the branch.
        let sent = (try? push(preview, sha)) != nil
        if sent { preview.rememberPush(sha) }
        return await confirmDelivery(sha, rejected: !sent)

        func confirmDelivery(_ sha: String, rejected: Bool) async -> PullUpdateResult {
            // GitHub may publish the branch tip before the PR catches up. Only
            // repeat reads while both endpoints still name the two reviewed commits.
            for delay in [0, 350, 900] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return .uncertain(sha) }
                }
                guard let actual = try? remoteRevisions(observing: sha) else { return .uncertain(sha) }
                if actual.pull == sha && actual.branch == sha { return confirmed(sha) }
                if rejected && actual.pull == preview.head && actual.branch == preview.head
                    && !preview.pushAccepted(sha)
                {
                    return .committed(sha)
                }
                guard [actual.pull, actual.branch].allSatisfy({ $0 == preview.head || $0 == sha })
                else { return .uncertain(sha) }
            }
            return .uncertain(sha)
        }
    }
}
