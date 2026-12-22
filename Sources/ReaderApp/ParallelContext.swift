#if !APP_STORE
    import Foundation

    func parallelString(_ key: String) -> String { localized(key, table: "Parallel") }

    struct ParallelContext: Sendable {
        typealias Pull = GitHubReviewClient.Pull
        typealias Failure = ParallelComparison.Failure

        struct Peer: Identifiable, Sendable {
            let branch: GitComparisonBranch
            var pull: Pull?
            var id: String { branch.ref }
            var label: String { pull.map { "#\($0.number)  \($0.title)" } ?? branch.name }
        }

        let root: URL
        let target: GitComparisonBranch
        let source: GitComparisonBranch
        let head: String
        let tip: String
        let base: String
        let pull: Pull?
        let branches: [Peer]

        init?(options: GitComparisonOptions, baseline: GitComparisonBaseline, snapshot: GitSnapshot, pull: Pull?) {
            guard let head = snapshot.currentCommit, let tip = snapshot.targetCommit, let base = snapshot.baseCommit,
                tip != head, options.root == snapshot.change.root
            else { return nil }
            var refs = options.branches
            let current = options.source.map { GitComparisonBranch(ref: "refs/heads/" + $0, name: $0, isRemote: false) }
            if let current { refs.append(current) }
            switch baseline {
            case .workingTree: return nil
            case .branch(let ref):
                guard let item = refs.first(where: { $0.ref == ref }), let current else { return nil }
                source = current
                target = item
            case .pair(let from, let to):
                source = from
                target = to
            }
            let sourceRef = source.ref
            let targetRef = target.ref
            if let pull {
                guard pull.state == "open", pull.head.sha == head, pull.base.sha == tip,
                    sourceRef == "refs/pull/\(pull.number)/head"
                else { return nil }
                branches = []
            } else {
                guard source.pinnedCommit == nil, target.pinnedCommit == nil else { return nil }
                branches = refs.filter { $0.ref != sourceRef && $0.ref != targetRef }.map { Peer(branch: $0) }
                guard !branches.isEmpty else { return nil }
            }
            self.root = options.root
            self.head = head
            self.tip = tip
            self.base = base
            self.pull = pull
        }

        /// The GitHub list is read only after the user explicitly asks for open PRs.
        /// No PR content is fetched. Both heads must already exist on this Mac.
        func peers(using client: GitHubReviewClient) async throws -> ([Peer], String) {
            guard let pull else { throw Failure.stale }
            let session = try await client.discover(preferred: pull)
            let list = try await client.openPulls(in: session.repository)
            let peers = list.filter { $0.number != pull.number }.map {
                Peer(
                    branch: .init(
                        ref: "refs/pull/\($0.number)/head", name: $0.head.ref, isRemote: true,
                        pinnedCommit: $0.head.sha), pull: $0)
            }
            return (peers, session.login)
        }

        func verify(_ peer: Peer, expected: String? = nil, login: String?, client: GitHubReviewClient) async throws
            -> String
        {
            let b: String
            if let pull {
                guard let other = peer.pull, pull.number != other.number, let login,
                    let repository = pull.base.repo?.name, other.belongs(to: repository)
                else { throw Failure.stale }
                if other.base.matches(pull.head) || pull.base.matches(other.head) { throw Failure.stacked }
                guard pull.base.matches(other.base) else { throw Failure.target }
                for item in [pull, other] {
                    guard try await client.discover(preferred: item).login == login else { throw Failure.stale }
                }
                b = other.head.sha
            } else {
                let inspection = ParallelGit(root: root)
                guard branches.contains(where: { $0.branch == peer.branch }), peer.pull == nil,
                    try inspection.tip(target.ref) == tip, try inspection.tip(source.ref) == head
                else { throw Failure.stale }
                b = try inspection.tip(peer.id)
            }
            if let expected, b != expected { throw Failure.stale }
            return b
        }

        func compare(_ peer: Peer, login: String?, client: GitHubReviewClient) async throws -> ParallelComparison {
            let b = try await verify(peer, login: login, client: client)
            let result = try ParallelGit(root: root).compare(target: tip, a: head, b: b)
            guard result.baseA == base else { throw Failure.stale }
            _ = try await verify(peer, expected: b, login: login, client: client)
            return result
        }
    }
#endif
