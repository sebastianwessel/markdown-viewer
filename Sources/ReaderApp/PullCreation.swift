import Foundation

struct PullCreationDetails: Sendable, Equatable {
    let branch: String
    let title: String
    let body: String

    static func validBranch(_ name: String) -> Bool {
        guard name.utf8.count <= 200, name.uppercased() != "HEAD", !name.contains(".."),
            !name.lowercased().hasPrefix("refs/"), !(name.count == 40 && name.allSatisfy(\.isHexDigit)),
            !name.hasPrefix("-"), !name.hasSuffix("."),
            name.range(of: #"\A[a-zA-Z0-9_./-]+\z"#, options: .regularExpression) != nil
        else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".") && !$0.lowercased().hasSuffix(".lock")
        }
    }

    /// A pushed branch already exists and can have a name that this app
    /// would not suggest for a new one. Both paths use the same text limits.
    static func contentIssue(title: String, body: String) -> PullUpdateError? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .missingTitle }
        if !PullUpdatePreview.isValidSummary(title) { return .invalidTitle }
        if body.utf8.count > 65_536 { return .descriptionTooLong }
        if body.utf8.contains(0) { return .invalidDescription }
        return nil
    }

    var issue: PullUpdateError? {
        Self.validBranch(branch) ? Self.contentIssue(title: title, body: body) : .invalidBranch
    }
}

/// One sheet owns the client. Never reinterpret a retry as a request for a new commit or branch.
struct PullCreationAttempt {
    let details: PullCreationDetails
    let commit: String
    let summary: String
    var pushed = false
}

extension GitHubReviewClient {
    func prepareCreation(file: URL?, saved: Data? = nil) throws -> PullUpdatePreview {
        let local = PullUpdateGit(root: root)
        let active = try file.map { try local.path(of: $0) } ?? ""
        let checkout = try checkout()
        let base = try local.branch()
        try local.checkBranchSupport()
        guard GitInspection.isCommitID(checkout.head),
            try remoteRevision(repository: checkout.repository, branch: base) == checkout.head
        else { throw PullUpdateError.baseNotPushed }
        let author = try commitAuthor()
        let files: [PullUpdateFile]
        do {
            files = try local.reviewFiles(
                at: checkout.head, pending: nil, active: active, saved: saved,
                newPaths: PullUpdateGit.untrackedMarkdown(in: root))
        } catch PullUpdateError.changeRequired {
            throw PullUpdateError.noProposedFiles
        }
        let initial = files.firstIndex { $0.path.utf8.elementsEqual(active.utf8) }
        let name = "docs/changes-" + UUID().uuidString.prefix(8).lowercased()
        let preview = PullUpdatePreview(
            root: root, files: files, selection: initial.map { IndexSet(integer: $0) } ?? [],
            repository: checkout.repository, number: nil, branch: name,
            head: checkout.head, login: author.login, email: author.email, pendingCommit: nil, pendingMessage: nil,
            base: .init(ref: base, sha: checkout.head, repo: .init(name: checkout.repository)))
        try local.validateCheckout(preview, commit: nil)
        return preview
    }

    /// The matching-refs endpoint returns an empty list for a free name. A failed
    /// request never counts as evidence that the branch is free.
    private func creationHead(_ draft: PullUpdatePreview) throws -> String? {
        let account = try commitAuthor()
        guard try origin() == draft.repository, account.login == draft.login, account.email == draft.email,
            try remoteRevision(repository: draft.repository, branch: draft.base.ref) == draft.head
        else { throw PullUpdateError.creationChanged }
        // Include conflicting parent branches, e.g. "docs" blocks "docs/setup".
        let prefix = draft.branch.prefix { $0 != "/" }
        let refs: [GitReference] = try read("repos/\(draft.repository)/git/matching-refs/heads/\(prefix)")
        guard refs.allSatisfy({ $0.isBranch && $0.ref.hasPrefix("refs/heads/" + prefix) }),
            Set(refs.map { Data($0.ref.utf8) }).count == refs.count
        else { throw PullUpdateError.creationChanged }
        let full = "refs/heads/" + draft.branch
        if refs.contains(where: { $0.ref.hasPrefix(full + "/") || full.hasPrefix($0.ref + "/") }) {
            throw PullUpdateError.branchExists
        }
        return refs.first(where: { $0.matches(branch: draft.branch) })?.object.sha
    }

    /// Resolve a lost response by the exact repository, branch pair and both pinned commits.
    private func existingCreation(_ draft: PullUpdatePreview, commit: String) throws -> URL? {
        let owner = draft.repository.prefix { $0 != "/" }
        let pulls: [Pull] = try pages("repos/\(draft.repository)/pulls?state=all&head=\(owner):\(draft.branch)")
        let matches = pulls.filter {
            $0.belongs(to: draft.repository) && $0.head.repo?.name.lowercased() == draft.repository.lowercased()
                && $0.head.ref == draft.branch && ($0.state == "open" || $0.head.sha == commit)
        }
        guard !matches.isEmpty else { return nil }
        guard matches.count == 1, let pull = matches.first, pull.state == "open",
            pull.head.sha == commit, pull.base.matches(draft.base),
            let url = URL(string: "https://github.com/\(draft.repository)/pull/\(pull.number)")
        else { throw PullUpdateError.creationChanged }
        return url
    }

    func publishCreation(
        _ preview: PullUpdatePreview, message: String, details: PullCreationDetails, retry: String?,
        push: @Sendable (PullUpdatePreview, String) throws -> Void = { try PullUpdateGit.push($0, commit: $1) }
    ) throws -> PullUpdateResult {
        let local = PullUpdateGit(root: root)
        guard root == preview.root, preview.number == nil, preview.pendingCommit == nil,
            preview.base.sha == preview.head, preview.base.repo?.name == preview.repository,
            try origin() == preview.repository
        else { throw PullUpdateError.creationChanged }
        guard !preview.selectedFiles.isEmpty else { throw PullUpdateError.selectFiles }
        guard PullCreationDetails.validBranch(details.branch),
            details.branch.lowercased() != preview.base.ref.lowercased()
        else { throw PullUpdateError.invalidBranch }
        if let issue = details.issue { throw issue }
        let summary = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PullUpdatePreview.isValidSummary(summary) else { throw PullUpdateError.invalidSummary }
        var draft = preview
        draft.branch = details.branch
        let sha: String
        if let retry {
            guard creationAttempt?.commit == retry, creationAttempt?.details == details,
                creationAttempt?.summary == summary
            else { throw PullUpdateError.creationChanged }
            sha = retry
        } else {
            guard creationAttempt == nil else { throw PullUpdateError.creationChanged }
            try local.ensureBranchAvailable(draft.branch)
            guard try creationHead(draft) == nil else { throw PullUpdateError.branchExists }
            try local.validate(draft, commit: nil)
            do {
                sha = try local.commit(draft, message: summary)
            } catch let failure as PullUpdateGit.Incomplete {
                return .indexFailure(failure.commit)
            }
            creationAttempt = PullCreationAttempt(details: details, commit: sha, summary: summary)
        }

        // From here on, report progress even if the network disappears. The branch and
        // commit remain local and any retry must validate both before sending anything.
        do {
            try local.validate(draft, commit: sha)
            let remote = try creationHead(draft)
            if remote == nil {
                guard !draft.pushAccepted(sha) else { throw PullUpdateError.creationChanged }
                let sent = (try? push(draft, sha)) != nil
                if sent { draft.rememberPush(sha) }
                let actual = try creationHead(draft)
                guard actual == sha else { return !sent && actual == nil ? .committed(sha) : .uncertain(sha) }
            } else if remote != sha {
                throw PullUpdateError.creationChanged
            }
            draft.rememberPush(sha)
            creationAttempt?.pushed = true
            local.recordPush(draft, commit: sha)
            if retry != nil, let url = try existingCreation(draft, commit: sha) {
                return .created(sha, url)
            }
            let request = PushedPullRequest(
                repository: draft.repository, base: draft.base.ref,
                head: draft.branch, baseSHA: draft.head, headSHA: sha, login: draft.login)
            do {
                let url = try publishPullRequest(request, title: details.title, body: details.body)
                return .created(sha, url)
            } catch {
                guard try creationHead(draft) == sha, let url = try existingCreation(draft, commit: sha)
                else { return .branchPushed(sha) }
                return .created(sha, url)
            }
        } catch is PullUpdateError where retry != nil {
            throw PullUpdateError.creationChanged
        } catch {
            return creationAttempt?.pushed == true ? .branchPushed(sha) : .uncertain(sha)
        }
    }
}
