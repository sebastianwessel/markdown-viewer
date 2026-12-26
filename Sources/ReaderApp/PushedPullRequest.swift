import Foundation

struct PushedPullRequest {
    let repository: String
    let base: String
    let head: String
    let baseSHA: String
    let headSHA: String
    let login: String
}

extension GitHubReviewClient {
    struct GitReference: Decodable {
        struct Object: Decodable {
            let sha: String
            let type: String
        }
        let ref: String
        let object: Object

        var isBranch: Bool {
            ref.hasPrefix("refs/heads/") && object.type == "commit" && GitInspection.isCommitID(object.sha)
                && !object.sha.allSatisfy({ $0 == "0" })
        }

        func matches(branch: String) -> Bool {
            isBranch && ref.utf8.elementsEqual(("refs/heads/" + branch).utf8)
        }
    }

    /// Two branches can point to the same commit. Check the returned byte
    /// spelling before using a ref to authorize a checkout, push or retry.
    func remoteRevision(repository: String, branch: String) throws -> String {
        guard let path = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { throw PullRequestWorkspaceError.invalid }
        let ref: GitReference = try read("repos/\(repository)/git/ref/heads/\(path)")
        guard ref.matches(branch: branch) else { throw GitHubReviewError.stale }
        return ref.object.sha
    }

    func publishPullRequest(_ draft: PushedPullRequest, title: String, body: String? = nil) throws -> URL {
        struct Input: Encodable {
            let title: String
            let body: String?
            let head: String
            let base: String
        }
        let input = Input(title: title, body: body, head: draft.head, base: draft.base)
        let response = try post(JSONEncoder().encode(input), to: "repos/\(draft.repository)/pulls")
        guard let pull = try? JSONDecoder().decode(Pull.self, from: response),
            pull.belongs(to: draft.repository), pull.state == "open",
            pull.head.repo?.name.lowercased() == draft.repository.lowercased(),
            pull.head.sha == draft.headSHA, pull.base.sha == draft.baseSHA,
            pull.head.ref.utf8.elementsEqual(draft.head.utf8), pull.base.ref.utf8.elementsEqual(draft.base.utf8),
            let url = URL(string: "https://github.com/\(draft.repository)/pull/\(pull.number)")
        else { throw GitHubReviewError.uncertain }
        return url
    }

    func preparePushedPullRequest() throws -> PushedPullRequest {
        let checkout = try checkout()
        let prefix = "refs/heads/"
        let remotePrefix = "refs/remotes/origin/"
        let ref = try git(["symbolic-ref", "-q", "HEAD"])
        let baseRef = try git(["symbolic-ref", "-q", remotePrefix + "HEAD"])
        guard ref.hasPrefix(prefix), baseRef.hasPrefix(remotePrefix) else { throw PullRequestWorkspaceError.detached }
        let head = String(ref.dropFirst(prefix.count))
        let base = String(baseRef.dropFirst(remotePrefix.count))
        guard head != base, (try? git(["check-ref-format", ref])) != nil,
            (try? git(["check-ref-format", baseRef])) != nil
        else { throw PullRequestWorkspaceError.invalid }
        let localBase = try git(["rev-parse", "--verify", baseRef + "^{commit}"])
        guard checkout.head != localBase,
            try remoteRevision(repository: checkout.repository, branch: head) == checkout.head,
            try remoteRevision(repository: checkout.repository, branch: base) == localBase
        else { throw GitHubReviewError.stale }
        let login = try signedInLogin()
        return PushedPullRequest(
            repository: checkout.repository, base: base, head: head,
            baseSHA: localBase, headSHA: checkout.head, login: login)
    }

    func createPushedPullRequest(_ draft: PushedPullRequest, title: String, body: String) throws -> URL {
        if let issue = PullCreationDetails.contentIssue(title: title, body: body) { throw issue }
        let current = try preparePushedPullRequest()
        guard current.repository == draft.repository, current.base.utf8.elementsEqual(draft.base.utf8),
            current.head.utf8.elementsEqual(draft.head.utf8),
            current.baseSHA == draft.baseSHA, current.headSHA == draft.headSHA, current.login == draft.login
        else { throw GitHubReviewError.stale }
        return try publishPullRequest(draft, title: title, body: body)
    }
}
