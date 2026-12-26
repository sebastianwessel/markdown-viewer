import Foundation

/// A read-only view of the cached discussion. Absent GraphQL metadata means
/// unknown, never resolved. Permission checks for mutations stay in GitHubReviewClient.
struct AssistantFeedback: Encodable {
    struct Discussion: Encodable {
        let root: Int
        let id: String?
        let resolved: Bool?
        let comments: [Comment]
    }

    struct Comment: Encodable {
        let id: Int
        let author: String?
        let path: String
        let side: String?
        let start: Int?
        let line: Int?
        let revision: String?
        let outdated: Bool?
        let body: String
    }

    let pull: Int
    let repository: String
    let base: String
    let head: String
    let discussions: [Discussion]

    init?(_ list: PullRequestComments, including selection: [PullRequestComment]? = nil) {
        guard list.pull.belongs(to: list.target.repository), list.pull.number == list.target.number else { return nil }
        pull = list.pull.number
        repository = list.target.repository
        base = list.pull.base.sha
        head = list.pull.head.sha
        let groups = Dictionary(grouping: list.items) { $0.inReplyTo ?? $0.id }
        let selected = selection.map { Set($0.map { $0.inReplyTo ?? $0.id }) }
        var seen = Set<Int>()
        discussions = list.items.compactMap { item in
            let root = item.inReplyTo ?? item.id
            guard selected?.contains(root) != false, seen.insert(root).inserted, let entries = groups[root] else {
                return nil
            }
            let thread = list.threads[root]
            guard thread?.isResolved != true else { return nil }
            let comments = entries.map {
                Comment(
                    id: $0.id, author: $0.user?.login, path: $0.path, side: $0.side, start: $0.startLine,
                    line: $0.line, revision: $0.commit,
                    outdated: $0.line == nil && $0.originalLine != nil
                        ? true : $0.commit.map { $0 != list.pull.head.sha },
                    body: $0.body)
            }
            return Discussion(root: root, id: thread?.id, resolved: thread?.isResolved, comments: comments)
        }
        guard !discussions.isEmpty else { return nil }
        if let selection, Set(selection.map(\.id)) != Set(discussions.flatMap { $0.comments.map(\.id) }) {
            return nil
        }
    }

    var source: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
