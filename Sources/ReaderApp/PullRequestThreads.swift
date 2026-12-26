import Foundation

/// REST replies point to a root comment. Only GitHub's review thread has resolution state.
struct PullRequestThread: Decodable, Equatable {
    struct Comments: Decodable, Equatable {
        struct Root: Decodable, Equatable { let databaseId: Int? }
        let nodes: [Root]
    }
    let comments: Comments
    let id: String
    let isResolved: Bool
    let viewerCanResolve: Bool
    let viewerCanUnresolve: Bool
    var canChange: Bool { isResolved ? viewerCanUnresolve : viewerCanResolve }
}

extension GitHubReviewClient {
    private struct ThreadPage: Decodable {
        struct Viewer: Decodable { let login: String }
        struct Repository: Decodable {
            let nameWithOwner: String
            let pullRequest: Request
        }
        struct Request: Decodable {
            let number: Int
            let baseRefOid: String
            let headRefOid: String
            let reviewThreads: Connection
        }
        struct Connection: Decodable {
            struct PageInfo: Decodable {
                let hasNextPage: Bool
                let endCursor: String?
            }
            let nodes: [PullRequestThread]
            let pageInfo: PageInfo
        }
        let viewer: Viewer
        let repository: Repository
    }

    private struct GraphResult<Value: Decodable>: Decodable {
        struct Problem: Decodable {}
        let data: Value?
        let errors: [Problem]?
    }

    private func graph<Value: Decodable>(_ query: String, variables: [String: Any]) throws -> Value {
        let input = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let data = try post(input, to: "graphql")
        let result = try JSONDecoder().decode(GraphResult<Value>.self, from: data)
        guard result.errors?.isEmpty != false, let value = result.data else { throw GitHubReviewError.cannotRead }
        return value
    }

    /// Missing thread permissions or an unavailable GraphQL endpoint must not hide REST comments.
    func feedback(_ target: PullRequestTarget) throws -> PullRequestComments {
        var list = try inlineComments(target)
        if !list.items.isEmpty, let login = list.login {
            do {
                list.setThreads(try reviewThreads(for: list, login: login))
            } catch GitHubReviewError.stale {
                // A verified account or revision mismatch invalidates the
                // discussion. Missing thread metadata alone is recoverable.
                throw GitHubReviewError.stale
            } catch {
                list.setThreads([:])
            }
        }
        try Task.checkCancellation()
        return list
    }

    private func reviewThreads(for list: PullRequestComments, login: String) throws -> [Int: PullRequestThread] {
        let query = """
            query($owner:String!, $name:String!, $number:Int!, $cursor:String) {
              viewer { login }
              repository(owner:$owner, name:$name) {
                nameWithOwner
                pullRequest(number:$number) {
                  number headRefOid baseRefOid
                  reviewThreads(first:100, after:$cursor) {
                    nodes { id isResolved viewerCanResolve viewerCanUnresolve comments(first:1) { nodes { databaseId } } }
                    pageInfo { hasNextPage endCursor }
                  }
                }
              }
            }
            """
        let parts = list.target.repository.components(separatedBy: "/")
        guard parts.count == 2 else { throw GitHubReviewError.stale }
        var variables: [String: Any] = ["owner": parts[0], "name": parts[1], "number": list.target.number]
        var threads: [Int: PullRequestThread] = [:]
        var cursors = Set<String>()
        for _ in 0..<100 {
            let page: ThreadPage = try graph(query, variables: variables)
            let pull = page.repository.pullRequest
            guard page.viewer.login == login, list.pull.belongs(to: page.repository.nameWithOwner),
                pull.number == list.pull.number, pull.headRefOid == list.pull.head.sha,
                pull.baseRefOid == list.pull.base.sha
            else { throw GitHubReviewError.stale }
            let connection = pull.reviewThreads
            for node in connection.nodes {
                guard let id = node.comments.nodes.first?.databaseId, id > 0 else { continue }
                guard threads[id] == nil, !node.id.isEmpty else { throw GitHubReviewError.stale }
                threads[id] = node
            }
            guard connection.pageInfo.hasNextPage else { return threads }
            guard let cursor = connection.pageInfo.endCursor, cursors.insert(cursor).inserted else {
                throw GitHubReviewError.cannotRead
            }
            variables["cursor"] = cursor
        }
        throw GitHubReviewError.tooLarge
    }

    func changeResolution(of item: PullRequestComment, in list: PullRequestComments) throws {
        guard item.inReplyTo == nil, let thread = list.threads[item.id], thread.canChange,
            let login = list.login
        else { throw GitHubReviewError.stale }
        let current = try feedback(list.target)
        guard let discussion = PullDiscussion(list, root: item.id), discussion.matches(current),
            current.items.contains(where: {
                $0.id == item.id && $0.inReplyTo == nil && $0.body.utf8.elementsEqual(item.body.utf8)
                    && $0.path.utf8.elementsEqual(item.path.utf8)
                    && $0.startLine == item.startLine && $0.startSide == item.startSide
            }), try origin() == list.target.repository
        else { throw GitHubReviewError.stale }
        let action = thread.isResolved ? "unresolveReviewThread" : "resolveReviewThread"
        let query = """
            mutation($id:ID!) {
              result: \(action)(input:{threadId:$id}) { thread { id isResolved } }
            }
            """
        struct Change: Decodable {
            struct Result: Decodable {
                struct Thread: Decodable {
                    let id: String
                    let isResolved: Bool
                }
                let thread: Thread
            }
            let result: Result
        }
        guard try signedInLogin() == login else { throw GitHubReviewError.stale }
        try Task.checkCancellation()
        do {
            let change: Change = try graph(query, variables: ["id": thread.id])
            guard change.result.thread.id == thread.id, change.result.thread.isResolved != thread.isResolved
            else { throw GitHubReviewError.uncertain }
        } catch GitHubReviewError.rejected { throw GitHubReviewError.rejected } catch {
            throw GitHubReviewError.uncertain
        }
    }
}

/// Sending a reply and resolving are separate actions. Failure to reload
/// after a confirmed write must never invite another copy of that write.
struct PullThreadUpdate {
    let feedback: PullRequestComments?
    let message: String

    static func failure(_ error: Error, reply: String?) -> String? {
        switch error as? GitHubReviewError {
        case .uncertain: return pullRequestString(reply == nil ? "threadUncertain" : "replyUncertain")
        case .rejected: return pullRequestString(reply == nil ? "threadRejected" : "replyRejected")
        default: return nil
        }
    }
}

extension GitHubReviewClient {
    func updateDiscussion(_ item: PullRequestComment, in list: PullRequestComments, reply: String?) throws
        -> PullThreadUpdate
    {
        if let reply {
            try postReply(reply, to: item, in: list)
        } else {
            try changeResolution(of: item, in: list)
        }
        let refreshed = try? (list.conversation == nil ? feedback(list.target) : allFeedback(list.target))
        let latest = refreshed.flatMap { $0.pull.matches(list.pull) && $0.login == list.login ? $0 : nil }
        if reply != nil {
            return PullThreadUpdate(
                feedback: latest, message: pullRequestString(latest == nil ? "replySentRefresh" : "replySent"))
        }
        let resolved = list.thread(for: item)?.isResolved == false
        let confirmed = latest?.thread(for: item)?.isResolved == resolved
        return PullThreadUpdate(
            feedback: confirmed ? latest : nil,
            message: pullRequestString(confirmed ? (resolved ? "threadResolved" : "threadReopened") : "threadRefresh"))
    }
}
