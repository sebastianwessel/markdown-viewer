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
        guard list.canCompare, commit == list.pull.head.sha,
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
    let canCompare: Bool
    let isCheckedOut: Bool
    let items: [PullRequestComment]

    func help(canEdit: Bool) -> String {
        guard !items.isEmpty else { return pullRequestString("empty") }
        guard canCompare else { return pullRequestString("browserOnly") }
        guard canEdit, items.contains(where: { $0.anchor(in: self)?.previous == false }) else {
            return pullRequestString("replyHelp")
        }
        return pullRequestString(isCheckedOut ? "editHelp" : "checkoutHelp")
    }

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
        guard try origin() == target.repository else { throw GitHubReviewError.stale }
        let endpoint = "repos/\(target.repository)/pulls/\(target.number)"
        let pull = try pullRequest(target)
        let comments: [PullRequestComment] = try pages(endpoint + "/comments")
        let canCompare = pull.state == "open" && (try? requireRevisions(pull)) != nil
        let isCheckedOut = canCompare && (try? git(["rev-parse", "--verify", "HEAD^{commit}"])) == pull.head.sha
        var seen = Set<Int>()
        return PullRequestComments(
            target: target, pull: pull, canCompare: canCompare, isCheckedOut: isCheckedOut,
            items: comments.filter { $0.id > 0 && seen.insert($0.id).inserted })
    }
}

struct FullCommentButton<Label: View>: View {
    let comment: PullRequestComment
    @ViewBuilder let label: () -> Label
    @State private var expanded = false

    var body: some View {
        Button(action: { expanded.toggle() }, label: label)
            .help(pullRequestString("showComment"))
            .popover(isPresented: $expanded) {
                ScrollView {
                    Text(verbatim: comment.body).lineLimit(nil).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 350, height: 160).padding()
            }
    }
}

struct PullRequestCommentList: View {
    let comments: PullRequestComments
    let canReveal: Bool
    let open: (URL) -> Void
    let reveal: (PullRequestComment.Anchor) -> Void
    let edit: ((PullRequestComment) -> Void)?
    var filter: String

    var body: some View {
        VStack {
            let items = comments.matching(filter)
            if items.isEmpty {
                Spacer()
                Text(pullRequestString("noMatches")).foregroundStyle(.secondary)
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
                                Text("\(pullRequestString("original")) · \(line)")
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: item.body).lineLimit(filter.isEmpty ? 3 : nil).textSelection(.enabled)
                        HStack {
                            Text("@" + (item.user?.login ?? "GitHub")).bold()
                            Spacer(minLength: 0)
                            FullCommentButton(comment: item) { Text(pullRequestString("showComment")) }
                                .buttonStyle(.borderless)
                        }.font(.caption).lineLimit(1)
                        HStack(spacing: 14) {
                            if canReveal, let anchor = item.anchor(in: comments) {
                                Button(pullRequestString("reveal")) { reveal(anchor) }
                                if let edit, comments.isCheckedOut, !anchor.previous {
                                    Button(pullRequestString("editLocal")) { edit(item) }
                                }
                            }
                            Spacer(minLength: 0)
                            if let url = item.destination(for: comments.target) {
                                Button(pullRequestString("replyOnline")) { open(url) }
                            }
                        }.buttonStyle(.borderless).lineLimit(1)
                    }.padding(.vertical, 6)
                }.listStyle(.inset)
            }
        }
    }
}
