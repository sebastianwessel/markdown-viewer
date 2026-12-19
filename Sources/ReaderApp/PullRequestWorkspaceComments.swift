import Foundation
import ReaderRendering
import SwiftUI

struct PullRequestComment: Decodable, Identifiable {
    struct Author: Decodable { let login: String }
    enum CodingKeys: String, CodingKey {
        case id, path, body, line, side, user
        case commit = "commit_id"
        case startLine = "start_line"
        case originalLine = "original_line"
        case kind = "subject_type"
    }
    let id: Int
    let path: String
    let body: String
    let user: Author?
    let line: Int?
    let originalLine: Int?
    let side: String?
    let commit: String?
    let startLine: Int?
    let kind: String?

    func destination(for target: PullRequestTarget) -> URL? {
        guard id > 0, let url = target.conversation else { return nil }
        return URL(string: url.absoluteString + "#discussion_r\(id)")
    }

    struct Anchor {
        let path: String
        let line: Int
        let previous: Bool
    }

    func anchor(in list: PullRequestComments) -> Anchor? {
        guard list.matchesCheckout, list.pull.state == "open", commit == list.pull.head.sha,
            let line, line > 0, startLine == nil || startLine == line,
            side == "LEFT" || side == "RIGHT", kind == nil || kind == "line",
            !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil,
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
            }), ReaderView.markdownExtensions.contains((path as NSString).pathExtension.lowercased())
        else { return nil }
        return Anchor(path: path, line: line, previous: side == "LEFT")
    }
}

struct PullRequestComments {
    let target: PullRequestTarget
    let pull: GitHubReviewClient.Pull
    let matchesCheckout: Bool
    let items: [PullRequestComment]

    func matching(_ filter: String) -> [PullRequestComment] {
        guard !filter.isEmpty else { return items }
        return items.filter {
            $0.path.localizedCaseInsensitiveContains(filter) || $0.body.localizedCaseInsensitiveContains(filter)
                || ($0.user?.login.localizedCaseInsensitiveContains(filter) ?? false)
        }
    }
}

extension GitHubReviewClient {
    func inlineComments(_ target: PullRequestTarget) throws -> PullRequestComments {
        let checkout = try checkout()
        guard checkout.repository == target.repository else { throw GitHubReviewError.stale }
        let endpoint = "repos/\(checkout.repository)/pulls/\(target.number)"
        let pull: Pull = try read(endpoint)
        guard pull.number == target.number else { throw GitHubReviewError.stale }
        let comments: [PullRequestComment] = try pages(endpoint + "/comments")
        var seen = Set<Int>()
        return PullRequestComments(
            target: target, pull: pull, matchesCheckout: pull.head.sha == checkout.head,
            items: comments.filter { $0.id > 0 && seen.insert($0.id).inserted })
    }
}

struct PullRequestCommentList: View {
    let comments: PullRequestComments
    let canReveal: Bool
    let open: (URL) -> Void
    let reveal: (PullRequestComment.Anchor) -> Void
    @State private var filter = ""

    var body: some View {
        VStack {
            TextField(workspaceString("filter"), text: $filter)
            let items = comments.matching(filter)
            if items.isEmpty {
                Spacer()
                Text(workspaceString("noMatches")).foregroundStyle(.secondary)
                Spacer()
            } else {
                List(items) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(item.path).lineLimit(1).truncationMode(.middle)
                            if let line = item.line, item.commit == comments.pull.head.sha,
                                item.side == "LEFT" || item.side == "RIGHT"
                            {
                                Text("\(gitHubReviewString(item.side == "LEFT" ? "Previous" : "Current")) · \(line)")
                            } else if let line = item.originalLine ?? item.line {
                                Text("\(workspaceString("original")) · \(line)")
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: item.body).lineLimit(3).textSelection(.enabled)
                        HStack {
                            Text("@" + (item.user?.login ?? "GitHub")).font(.caption.bold()).lineLimit(1)
                            Spacer()
                            if canReveal, let anchor = item.anchor(in: comments) {
                                Button(workspaceString("reveal")) { reveal(anchor) }
                            }
                            if let url = item.destination(for: comments.target) {
                                Button(workspaceString("thread")) { open(url) }
                            }
                        }.buttonStyle(.borderless)
                    }.padding(.vertical, 6)
                }.listStyle(.inset)
            }
        }
    }
}
