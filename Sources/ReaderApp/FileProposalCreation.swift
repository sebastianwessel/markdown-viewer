import Foundation

extension GitHubReviewClient {
    struct ProposalCreationFailure: Error {
        /// The branch may exist after an interrupted request. Never retry automatically.
        let branch: String?
        let underlying: Error
    }

    private struct ProposalCommit: Decodable {
        struct Tree: Decodable { let sha: String }
        let tree: Tree
    }
    private struct ProposalObject: Decodable { let sha: String }

    /// Creates only the reviewed file, without changing the local checkout.
    /// A failed or interrupted mutation must be inspected on GitHub before retrying.
    func createFileProposal(_ proposal: FileProposal, branch: String, login: String) throws -> URL {
        struct Blob: Encodable {
            let content: String
            let encoding = "base64"
        }
        struct Tree: Encodable {
            struct Entry: Encodable {
                let path: String
                let mode = "100644"
                let type = "blob"
                let sha: String
            }
            enum CodingKeys: String, CodingKey {
                case baseTree = "base_tree"
                case tree
            }
            let baseTree: String
            let tree: [Entry]
        }
        struct Commit: Encodable {
            let message: String
            let tree: String
            let parents: [String]
        }
        struct Ref: Encodable {
            let ref: String
            let sha: String
        }
        func valid(_ sha: String) -> Bool {
            sha.count == 40 && sha.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        func send<T: Encodable, R: Decodable>(_ payload: T, _ path: String) throws -> R {
            let data = try post(JSONEncoder().encode(payload), to: path)
            return try JSONDecoder().decode(R.self, from: data)
        }
        let repository = try origin()
        guard repository == proposal.repository, try signedInLogin() == login else {
            throw FileProposal.Failure.changed
        }
        let local = proposal.baseCommit
        let prefix = "repos/\(repository)"
        guard valid(local), try remoteRevision(repository: repository, branch: proposal.branch) == local
        else { throw FileProposal.Failure.changed }
        let commit: ProposalCommit = try read(prefix + "/git/commits/" + local)
        guard valid(commit.tree.sha) else { throw FileProposal.Failure.unavailable }
        guard branch.hasPrefix("markdown-viewer/"), (try? git(["check-ref-format", "refs/heads/" + branch])) != nil
        else {
            throw FileProposal.Failure.invalid
        }
        var refMayExist = false
        do {
            let blob: ProposalObject = try send(
                Blob(content: Data(proposal.markdown.utf8).base64EncodedString()), prefix + "/git/blobs")
            guard valid(blob.sha) else { throw FileProposal.Failure.unavailable }
            let tree: ProposalObject = try send(
                Tree(baseTree: commit.tree.sha, tree: [.init(path: proposal.path, sha: blob.sha)]),
                prefix + "/git/trees")
            guard valid(tree.sha) else { throw FileProposal.Failure.unavailable }
            let created: ProposalObject = try send(
                Commit(message: "Add " + proposal.path, tree: tree.sha, parents: [local]), prefix + "/git/commits")
            guard valid(created.sha) else { throw FileProposal.Failure.unavailable }
            guard try remoteRevision(repository: repository, branch: proposal.branch) == local,
                try origin() == repository, try signedInLogin() == login
            else { throw FileProposal.Failure.changed }
            refMayExist = true
            let published: GitReference = try send(
                Ref(ref: "refs/heads/" + branch, sha: created.sha), prefix + "/git/refs")
            guard published.matches(branch: branch), published.object.sha == created.sha else {
                throw GitHubReviewError.uncertain
            }
            let draft = PushedPullRequest(
                repository: repository, base: proposal.branch, head: branch,
                baseSHA: local, headSHA: created.sha, login: login)
            return try publishPullRequest(draft, title: "Add " + proposal.path)
        } catch {
            throw ProposalCreationFailure(branch: refMayExist ? branch : nil, underlying: error)
        }
    }
}
