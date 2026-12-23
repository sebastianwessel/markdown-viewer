import Foundation
import ReaderRendering
import SwiftUI

struct PullRequestComment: Decodable, Identifiable {
    struct Author: Decodable { let login: String }
    enum CodingKeys: String, CodingKey {
        case id, path, body, line, side, user
        case commit = "commit_id"
        case startLine = "start_line"
        case startSide = "start_side"
        case originalLine = "original_line"
        case kind = "subject_type"
        case inReplyTo = "in_reply_to_id"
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
    let startSide: String?
    let kind: String?
    let inReplyTo: Int?

    func destination(for target: PullRequestTarget) -> URL? {
        guard id > 0, let url = target.conversation else { return nil }
        return URL(string: url.absoluteString + "#discussion_r\(id)")
    }

    struct Anchor: Equatable {
        let path: String
        let line: Int
        let previous: Bool
        var startLine: Int? = nil
    }

    func anchor(in list: PullRequestComments) -> Anchor? {
        guard list.canCompare else { return nil }
        return location(on: list.pull)
    }

    /// Before fetching, the location can offer checkout but never open the editor.
    func location(on pull: GitHubReviewClient.Pull) -> Anchor? {
        guard commit == pull.head.sha,
            let line, line > 0, startLine == nil || (startLine! > 0 && startLine! <= line && startSide == side),
            side == "LEFT" || side == "RIGHT", kind == nil || kind == "line",
            !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil,
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
            }), ReaderView.markdownExtensions.contains((path as NSString).pathExtension.lowercased())
        else { return nil }
        return Anchor(path: path, line: line, previous: side == "LEFT", startLine: startLine)
    }
}

struct PullRequestComments {
    let target: PullRequestTarget
    let pull: GitHubReviewClient.Pull
    let canCompare: Bool
    let isCheckedOut: Bool
    let items: [PullRequestComment]
    let login: String?
    private(set) var threads: [Int: PullRequestThread] = [:]
    private(set) var openCount: Int?

    func thread(for item: PullRequestComment) -> PullRequestThread? {
        threads[item.inReplyTo ?? item.id]
    }

    mutating func setThreads(_ values: [Int: PullRequestThread]) {
        threads = values
        // Toolbar validation runs frequently. Count each discussion once at refresh time.
        let roots = Set(items.map { $0.inReplyTo ?? $0.id })
        openCount =
            !roots.isEmpty && roots.allSatisfy { values[$0] != nil }
            ? roots.count { values[$0]?.isResolved == false } : nil
    }

    func discussion(_ id: Int) -> [PullRequestComment] {
        items.filter { ($0.inReplyTo ?? $0.id) == id }
    }

    var canCheckOut: Bool { !isCheckedOut && pull.supportsCheckout(in: target.repository) }

    func help(canEdit: Bool) -> String {
        guard !items.isEmpty else { return pullRequestString("empty") }
        if login == nil && pull.state == "open" { return discussionString("account") }
        guard canCompare else { return pullRequestString(canEdit && canCheckOut ? "checkoutHelp" : "browserOnly") }
        guard canEdit, items.contains(where: { $0.anchor(in: self)?.previous == false }) else {
            return pullRequestString("replyHelp")
        }
        return pullRequestString(isCheckedOut ? "editHelp" : canCheckOut ? "checkoutHelp" : "replyHelp")
    }

    func matching(_ filter: String, openOnly: Bool = false) -> [PullRequestComment] {
        let items = openOnly ? self.items.filter { thread(for: $0)?.isResolved != true } : self.items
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
        let isCheckedOut = canCompare && isOnBranch(of: pull)
        let login = try? signedInLogin()
        var seen = Set<Int>()
        let unique = comments.filter { $0.id > 0 && seen.insert($0.id).inserted }
        // Keep a reply next to its root even when other discussions arrived between them.
        let replies = Dictionary(grouping: unique.filter { $0.inReplyTo != nil }, by: { $0.inReplyTo ?? $0.id })
        let roots = Set(unique.filter { $0.inReplyTo == nil }.map(\.id))
        var grouped: [PullRequestComment] = []
        for item in unique where item.inReplyTo.map(roots.contains) != true {
            grouped.append(item)
            if let children = replies[item.id], item.inReplyTo == nil { grouped.append(contentsOf: children) }
        }
        return PullRequestComments(
            target: target, pull: pull, canCompare: canCompare, isCheckedOut: isCheckedOut,
            items: grouped,
            login: login)
    }

    func postReply(_ body: String, to item: PullRequestComment, in list: PullRequestComments) throws {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            body.utf8.count <= 65_536, item.id > 0
        else { throw GitHubReviewError.rejected }
        struct Account: Decodable { let login: String }
        let threadID = item.inReplyTo ?? item.id
        guard let discussion = PullDiscussion(list, root: threadID) else { throw GitHubReviewError.stale }
        let current = try list.threads[threadID] == nil ? inlineComments(list.target) : feedback(list.target)
        guard discussion.matches(current),
            current.items.contains(where: {
                $0.id == item.id && $0.path.utf8.elementsEqual(item.path.utf8)
                    && $0.body.utf8.elementsEqual(item.body.utf8) && $0.inReplyTo == item.inReplyTo
            })
        else { throw GitHubReviewError.stale }
        guard let login = current.login, login == list.login, try signedInLogin() == login
        else { throw GitHubReviewError.stale }
        let input = try JSONSerialization.data(withJSONObject: ["body": body])
        try Task.checkCancellation()
        let output: Data
        do {
            output = try post(
                input, to: "repos/\(list.target.repository)/pulls/\(list.target.number)/comments/\(threadID)/replies")
        } catch {
            if [GitHubReviewError.rejected, .missingCLI].contains(error as? GitHubReviewError) { throw error }
            throw GitHubReviewError.uncertain
        }
        struct Reply: Decodable {
            let id: Int
            let body: String
            let user: Account
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: output), reply.id > 0,
            reply.body == body, reply.user.login == login
        else { throw GitHubReviewError.uncertain }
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
                PassiveCommentText(bodyText: comment.body).frame(width: 350, height: 160).padding()
            }
    }
}

@MainActor
final class PullRequestReplyDrafts: ObservableObject {
    @Published var text: [Int: String] = [:]

    private struct Unconfirmed {
        let body: String
        let previous: Set<Int>
    }
    private var uncertain = [Int: Unconfirmed]()

    func awaitingConfirmation(_ body: String, to item: PullRequestComment, in list: PullRequestComments) {
        let root = item.inReplyTo ?? item.id
        uncertain[root] = Unconfirmed(body: body, previous: Set(list.discussion(root).map(\.id)))
    }

    func reconcile(_ list: PullRequestComments) {
        guard let login = list.login else { return }
        for (root, pending) in uncertain {
            if let posted = list.items.first(where: {
                $0.inReplyTo == root && !pending.previous.contains($0.id)
                    && $0.user?.login == login && $0.body.utf8.elementsEqual(pending.body.utf8)
            }) {
                sent(pending.body, to: posted)
            }
        }
    }

    func sent(_ body: String, to item: PullRequestComment) {
        let root = item.inReplyTo ?? item.id
        uncertain[root] = nil
        if let draft = text[root], draft.utf8.elementsEqual(body.utf8) { text[root] = nil }
    }
}

/// One in-memory draft per GitHub discussion in this window. A newly signed-in
/// account or a different comparison must never inherit someone else's text.
@MainActor
final class PullReplySession {
    private struct Key: Hashable {
        let repository: String
        let number: Int
        let login: String
        let head: String
        let base: String
    }
    private var sessions = [Key: PullRequestReplyDrafts]()

    // A window can present its overview and a Comments sheet for the same PR.
    // Reserve delivery before starting the task, even if the initiating view closes.
    private(set) var writing = false

    func beginWrite() -> Bool {
        guard !writing else { return false }
        writing = true
        return true
    }

    func endWrite() { writing = false }

    func drafts(for list: PullRequestComments) -> PullRequestReplyDrafts {
        guard let login = list.login, !login.isEmpty, list.pull.belongs(to: list.target.repository),
            list.pull.number == list.target.number
        else { return PullRequestReplyDrafts() }
        let key = Key(
            repository: list.target.repository.lowercased(), number: list.target.number, login: login,
            head: list.pull.head.sha, base: list.pull.base.sha)
        if let drafts = sessions[key] {
            drafts.reconcile(list)
            return drafts
        }
        let drafts = PullRequestReplyDrafts()
        sessions[key] = drafts
        return drafts
    }
}

struct PullRequestCommentList: View {
    let generation: UUID
    let drafts: PullRequestReplyDrafts
    let comments: PullRequestComments
    let canReveal: Bool
    let open: (URL) -> Void
    let reveal: (PullRequestComment.Anchor) -> Void
    let edit: ((PullRequestComment) -> Void)?
    let reply: (PullRequestComment, String) -> Void
    let changeResolution: (PullRequestComment) -> Void
    @State private var openOnly = false
    var enabled = true
    var canCheckOut = false
    var canReply = true
    var filter: String

    var body: some View {
        VStack(spacing: ReaderChrome.gap) {
            if let count = comments.openCount {
                Toggle(String(format: pullRequestString("openOnly"), count), isOn: $openOnly)
                    .toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading)
            }
            let items = comments.matching(filter, openOnly: openOnly && comments.openCount != nil)
            if items.isEmpty {
                Spacer()
                Text(pullRequestString("noMatches")).foregroundStyle(.secondary)
                Spacer()
            } else {
                List(items) { item in
                    VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                        identity(item)
                        CommentExcerpt(bodyText: item.body, searching: !filter.isEmpty)
                        actions(item)
                    }.padding(.vertical, ReaderChrome.gap)
                }.listStyle(.inset).id(generation)
            }
        }
        .disabled(!enabled)
    }

    private func identity(_ item: PullRequestComment) -> some View {
        HStack(spacing: ReaderChrome.gap) {
            if item.inReplyTo != nil {
                Image(systemName: "arrow.turn.down.right").accessibilityHidden(true)
            }
            Text("@" + (item.user?.login ?? "GitHub")).fontWeight(.semibold).foregroundStyle(.primary)
            Text(item.path).truncationMode(.middle).help(item.path)
            if let line = item.line, item.commit == comments.pull.head.sha, item.side == "LEFT" || item.side == "RIGHT"
            {
                let display = item.startLine.map { $0 < line ? "\($0)–\(line)" : "\(line)" } ?? "\(line)"
                Text("\(gitHubReviewString(item.side == "LEFT" ? "Previous" : "Current")) · \(display)").fixedSize()
            } else if let line = item.originalLine ?? item.line {
                Text("\(pullRequestString("original")) · \(line)").fixedSize()
            }
            Spacer(minLength: 0)
            if comments.thread(for: item)?.isResolved == true, item.inReplyTo == nil {
                Label(pullRequestString("resolved"), systemImage: "checkmark.circle").fixedSize()
            }
            FullCommentButton(comment: item) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.body)
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
            }.buttonStyle(.plain)
                .accessibilityLabel(pullRequestString("showComment")).help(pullRequestString("showComment"))
        }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
    }

    private func actions(_ item: PullRequestComment) -> some View {
        HStack(spacing: ReaderChrome.inset) {
            if canReveal, let anchor = item.anchor(in: comments) {
                Button(pullRequestString("reveal")) { reveal(anchor) }
            }
            if canReveal, let edit, item.location(on: comments.pull)?.previous == false {
                if comments.isCheckedOut {
                    Button(pullRequestString("editLocal")) { edit(item) }
                } else if canCheckOut && comments.canCheckOut {
                    Button(pullRequestString("switchAndEdit")) { edit(item) }
                }
            }
            Spacer(minLength: 0)
            if comments.pull.state == "open" {
                if let login = comments.login {
                    ReplyButton(comment: item, login: login, enabled: canReply, drafts: drafts, send: reply)
                        .disabled(!canReply).fixedSize()
                }
            }
            PullThreadActions(
                item: item, comments: comments, canReply: canReply, open: open, changeResolution: changeResolution)
        }.buttonStyle(.bordered).lineLimit(1)
    }
}

struct PullThreadActions: View {
    let item: PullRequestComment
    let comments: PullRequestComments
    let canReply: Bool
    let open: (URL) -> Void
    let changeResolution: ((PullRequestComment) -> Void)?

    var body: some View {
        let url = item.destination(for: comments.target)
        if comments.pull.state == "open", comments.login != nil, let changeResolution, item.inReplyTo == nil,
            let thread = comments.thread(for: item), thread.canChange
        {
            Menu {
                if let url {
                    Button(pullRequestString("thread"), systemImage: "arrow.up.right.square") { open(url) }
                    Divider()
                }
                Button(
                    pullRequestString(thread.isResolved ? "reopen" : "resolve"),
                    systemImage: thread.isResolved ? "arrow.uturn.backward" : "checkmark.circle"
                ) { changeResolution(item) }.disabled(!canReply)
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.medium))
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(overviewString("actions") + " · " + item.path)
                .help(overviewString("actions"))
        } else if let url {
            Button {
                open(url)
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
            }.buttonStyle(.plain)
                .accessibilityLabel(pullRequestString("thread")).help(pullRequestString("thread"))
        }

    }
}

/// Keep the full source searchable. For ordinary browsing render only the
/// visible excerpt and label replacements separately from the reviewer's prose.
private struct CommentExcerpt: View {
    let bodyText: String
    let searching: Bool

    var body: some View {
        if searching {
            Text(verbatim: bodyText).textSelection(.enabled)
        } else {
            let parts = PullRequestSuggestion.parts(in: bodyText)
            let prose = String((parts?.prose ?? bodyText).prefix(1024))
            if !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rendered = AssistantMarkdown.render(NSAttributedString(string: prose))
                Text(AttributedString(rendered)).lineLimit(3).textSelection(.enabled)
            }
            if let suggestion = parts?.replacement {
                Label(gitHubReviewString("Suggested change"), systemImage: "pencil.line")
                    .font(.caption).foregroundStyle(.secondary)
                Text(verbatim: suggestion.isEmpty ? pullRequestString("deleteLines") : String(suggestion.prefix(512)))
                    .font(.system(.callout, design: .monospaced)).lineLimit(2).textSelection(.enabled)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }
}

struct ReplyButton: View {
    let comment: PullRequestComment
    let login: String
    let enabled: Bool
    @ObservedObject var drafts: PullRequestReplyDrafts
    let send: (PullRequestComment, String) -> Void
    @State private var showing = false
    @State private var preview = false
    @FocusState private var composing: Bool
    private var bodyText: Binding<String> {
        let key = comment.inReplyTo ?? comment.id
        return Binding(get: { drafts.text[key] ?? "" }, set: { drafts.text[key] = $0.isEmpty ? nil : $0 })
    }
    var body: some View {
        Button(bodyText.wrappedValue.isEmpty ? pullRequestString("reply") : discussionString("resume")) {
            preview = false
            showing = true
        }
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: ReaderChrome.inset) {
                Text(pullRequestString("replyPrompt")).font(.headline)
                Text(String(format: pullRequestString("replyAs"), login)).foregroundStyle(.secondary)
                Picker(pullRequestString("replyPrompt"), selection: $preview) {
                    Text("Markdown").tag(false)
                    Text(gitHubReviewString("formatted")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Group {
                    if preview {
                        PassiveCommentText(bodyText: bodyText.wrappedValue)
                    } else {
                        TextEditor(text: bodyText)
                            .overlay(alignment: .topLeading) {
                                if bodyText.wrappedValue.isEmpty {
                                    Text(pullRequestString("reply"))
                                        .foregroundStyle(.secondary)
                                        .padding(.leading, 5)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                            .focused($composing)
                            .onAppear { composing = enabled }
                            .accessibilityLabel(pullRequestString("replyPrompt"))
                            .disabled(!enabled)
                    }
                }.padding(8)
                    .frame(width: 360, height: 156)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor))
                            .allowsHitTesting(false)
                    }
                HStack(spacing: ReaderChrome.gap) {
                    Spacer()
                    Button(pullRequestString("cancelReply")) { showing = false }
                        .keyboardShortcut(.cancelAction)
                    Button(pullRequestString("sendReply")) {
                        let text = bodyText.wrappedValue
                        showing = false
                        send(comment, text)
                    }.keyboardShortcut(.return, modifiers: .command).disabled(
                        !enabled || bodyText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || bodyText.wrappedValue.utf8.count > 65_536)
                }
            }.padding(16).buttonStyle(.automatic)
        }
    }
}

private struct PassiveCommentText: NSViewRepresentable {
    let bodyText: String
    func makeNSView(context: Context) -> NSScrollView {
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.importsGraphics = false
        view.isAutomaticLinkDetectionEnabled = false
        let scroll = view.makeDraftScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let raw = NSAttributedString(
            string: bodyText, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.textColor])
        view.textStorage?.setAttributedString(AssistantMarkdown.render(raw))
    }
}
