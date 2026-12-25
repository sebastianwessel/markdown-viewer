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

    func matches(_ search: String) -> Bool {
        path.localizedStandardContains(search) || body.localizedStandardContains(search)
            || user.map { ("@" + $0.login).localizedStandardContains(search) } == true
    }

    func destination(for target: PullRequestTarget) -> URL? {
        guard id > 0, let url = target.conversation else { return nil }
        return URL(string: url.absoluteString + "#discussion_r\(id)")
    }

    struct Anchor: Equatable {
        let path: String
        let line: Int
        let previous: Bool
        var startLine: Int? = nil

        var caption: String {
            let lines = reviewLineNumbers(from: startLine, to: line)
            return gitHubReviewString(previous ? "Previous" : "Current") + " · " + lines
        }
    }

    func caption(on pull: GitHubReviewClient.Pull) -> String? {
        if let position = diffPosition(on: pull) { return position.caption }
        guard let number = originalLine ?? line, number > 0 else { return nil }
        return pullRequestString("original") + " · \(number)"
    }

    // GitHub tracks positions for all file types. A current position alone
    // doesn't authorize navigating to the corresponding file.
    private func diffPosition(on pull: GitHubReviewClient.Pull) -> Anchor? {
        guard commit == pull.head.sha, let line, line > 0,
            side == "LEFT" || side == "RIGHT", kind == nil || kind == "line"
        else { return nil }
        if let startLine, startLine <= 0 || startLine > line || startSide != side { return nil }
        return Anchor(path: path, line: line, previous: side == "LEFT", startLine: startLine)
    }

    func anchor(in list: PullRequestComments) -> Anchor? {
        guard list.canCompare else { return nil }
        return location(on: list.pull)
    }

    /// Before fetching, the location can offer checkout but never open the editor.
    func location(on pull: GitHubReviewClient.Pull) -> Anchor? {
        guard let position = diffPosition(on: pull),
            !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil,
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
            }), ReaderView.markdownExtensions.contains((path as NSString).pathExtension.lowercased())
        else { return nil }
        return position
    }
}

struct PullRequestComments {
    let target: PullRequestTarget
    let pull: GitHubReviewClient.Pull
    let canCompare: Bool
    let isCheckedOut: Bool
    let items: [PullRequestComment]
    let login: String?
    var conversation: PullConversation? = nil
    private(set) var threads: [Int: PullRequestThread] = [:]
    private(set) var openCount: Int?

    func matchesDestination(_ expected: GitHubReviewClient.Pull) -> Bool {
        pull.matches(expected) && target.number == expected.number && expected.belongs(to: target.repository)
    }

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

    var canPrepareLocalEdit: Bool {
        guard let login, !login.isEmpty, login.lowercased() == pull.user?.login.lowercased() else { return false }
        return canCheckOut || ReviewDestination.forPull(pull, feedback: self).pull != nil
    }

    var hasMessages: Bool { !items.isEmpty || conversation?.messages.isEmpty == false }

    func hasEditablePassage(_ item: PullRequestComment) -> Bool {
        thread(for: item)?.isResolved != true && item.location(on: pull)?.previous == false
    }

    /// A partial list and missing discussion states share a single recovery action.
    var refreshWarning: String? {
        let missingStatus = openCount == nil && login != nil && pull.state == "open" && !items.isEmpty
        if conversation?.partial == true {
            return missingStatus ? pullRequestString("partialThreads") : gitHubReviewString("incomplete")
        }
        return missingStatus ? pullRequestString("unknownThreads") : nil
    }

    func help(canEdit: Bool) -> String {
        guard !items.isEmpty else {
            return hasMessages ? gitHubReviewString("conversation") : pullRequestString("empty")
        }
        if login == nil && pull.state == "open" { return discussionString("account") }
        let editable = canEdit && items.contains(where: hasEditablePassage)
        guard canCompare else { return pullRequestString(editable && canCheckOut ? "checkoutHelp" : "browserOnly") }
        guard editable else { return pullRequestString("replyHelp") }
        return pullRequestString(isCheckedOut ? "editHelp" : canCheckOut ? "checkoutHelp" : "replyHelp")
    }

    func matching(_ filter: String, openOnly: Bool = false) -> [PullRequestComment] {
        let items = openOnly ? self.items.filter { thread(for: $0)?.isResolved != true } : self.items
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        // A hit on a reply needs its question and later corrections, just as
        // it does in the full PR report. Keep GitHub's original thread order.
        let matchingThreads = Set(items.lazy.filter { $0.matches(query) }.map { $0.inReplyTo ?? $0.id })
        return items.filter { matchingThreads.contains($0.inReplyTo ?? $0.id) }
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
    @Published var suggestedUpdates: [Int: String] = [:]
    private var locations = [Int: String]()
    func beginReply(to comment: PullRequestComment) {
        let id = comment.inReplyTo ?? comment.id
        let line = comment.line ?? comment.originalLine
        locations[id] = comment.path + (line.map { ":\($0)" } ?? "")
        guard text[id] == nil, let suggested = suggestedUpdates.removeValue(forKey: id) else { return }
        text[id] = suggested
    }

    @Published var general = ""
    var hasDraft: Bool { !text.isEmpty || !general.isEmpty }
    var browsing = PullDiscussionState()
    private var uncertainGeneral: (text: String, previous: Set<String>)?

    func awaitingGeneralConfirmation(_ text: String, in list: PullRequestComments) {
        uncertainGeneral = (text, Set(list.conversation?.messages.map(\.id) ?? []))
    }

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
        if let pending = uncertainGeneral, let conversation = list.conversation, !conversation.partial,
            conversation.messages.contains(where: {
                $0.kind == .comment && $0.login == login && !pending.previous.contains($0.id)
                    && $0.body.utf8.elementsEqual(pending.text.utf8)
            })
        {
            if general.utf8.elementsEqual(pending.text.utf8) { general = "" }
            uncertainGeneral = nil
        }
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

    fileprivate func snapshots(head: String, base: String) -> [EarlierReplyDraft] {
        var result = text.keys.sorted().compactMap { root -> EarlierReplyDraft? in
            guard let body = text[root], !body.isEmpty else { return nil }
            return EarlierReplyDraft(
                head: head, base: base, location: locations[root] ?? "#\(root)", body: body,
                unconfirmed: uncertain[root]?.body == body)
        }
        if !general.isEmpty {
            result.append(
                EarlierReplyDraft(
                    head: head, base: base, location: gitHubReviewString("conversation"), body: general,
                    unconfirmed: uncertainGeneral?.text == general))
        }
        return result
    }
}

/// Plain values only. The previous composer and its delivery actions stay on the original revision.
struct EarlierReplyDraft {
    let head: String
    let base: String
    let location: String
    let body: String
    let unconfirmed: Bool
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

        func matches(_ list: PullRequestComments) -> Bool {
            repository == list.target.repository.lowercased() && number == list.target.number
                && login == list.login?.lowercased() && list.pull.belongs(to: repository) && list.pull.number == number
        }
    }
    private var sessions = [Key: PullRequestReplyDrafts]()
    private var revisions = [Key]()
    private var sources = [Key: [Int: PullRequestComment]]()
    private var published = [Key: [Int: PullRequestComment]]()

    /// An actual edit entry point links the work to a discussion. Never infer
    /// that every comment mentioning a document was addressed by its update.
    func addressing(_ item: PullRequestComment, in pull: GitHubReviewClient.Pull) {
        guard let repository = pull.base.repo?.name, let author = pull.user?.login, !author.isEmpty else { return }
        let key = Key(
            repository: repository.lowercased(), number: pull.number, login: author.lowercased(),
            head: pull.head.sha, base: pull.base.sha)
        sources[key, default: [:]][item.inReplyTo ?? item.id] = item
    }

    func didPublish(_ preview: PullUpdatePreview, head: String) {
        guard let number = preview.number, GitInspection.isCommitID(head) else { return }
        let key = Key(
            repository: preview.repository.lowercased(), number: number, login: preview.login.lowercased(),
            head: preview.head, base: preview.base.sha)
        guard let items = sources.removeValue(forKey: key) else { return }
        let included = Set(preview.fullyIncludedPaths.map { Data($0.utf8) })
        let latest = Key(repository: key.repository, number: number, login: key.login, head: head, base: key.base)
        published[latest] = items.filter { included.contains(Data($0.value.path.utf8)) }
    }

    private func offerUpdates(in list: PullRequestComments, key: Key, drafts: PullRequestReplyDrafts) {
        guard let items = published[key], list.login?.lowercased() == list.pull.user?.login.lowercased(),
            list.pull.state == "open"
        else { return }
        for (root, original) in items {
            guard list.threads[root]?.isResolved == false, drafts.text[root] == nil,
                list.discussion(root).contains(where: {
                    $0.id == original.id && $0.user?.login == original.user?.login
                        && $0.path.utf8.elementsEqual(original.path.utf8)
                        && $0.body.utf8.elementsEqual(original.body.utf8)
                })
            else { continue }
            drafts.suggestedUpdates[root] = String(format: handoffString("updateText"), String(key.head.prefix(12)))
        }
        published[key] = nil
    }

    // A window can present its overview and a Comments sheet for the same PR.
    // Reserve delivery before starting the task, even if the initiating view closes.
    private(set) var writing = false

    func beginWrite() -> Bool {
        guard !writing else { return false }
        writing = true
        return true
    }

    func endWrite() { writing = false }

    func hasPrivateDrafts(for list: PullRequestComments) -> Bool {
        sessions.contains { $0.key.matches(list) && $0.value.hasDraft }
    }

    func earlierDrafts(for list: PullRequestComments) -> [EarlierReplyDraft] {
        revisions.reversed().compactMap { key -> [EarlierReplyDraft]? in
            guard key.matches(list), key.head != list.pull.head.sha || key.base != list.pull.base.sha
            else { return nil }
            return sessions[key]?.snapshots(head: key.head, base: key.base)
        }.flatMap { $0 }
    }

    func drafts(for list: PullRequestComments) -> PullRequestReplyDrafts {
        guard let login = list.login, !login.isEmpty, list.pull.belongs(to: list.target.repository),
            list.pull.number == list.target.number
        else { return PullRequestReplyDrafts() }
        let key = Key(
            repository: list.target.repository.lowercased(), number: list.target.number, login: login.lowercased(),
            head: list.pull.head.sha, base: list.pull.base.sha)
        if sessions[key] == nil { revisions.append(key) }
        let drafts = sessions[key, default: PullRequestReplyDrafts()]
        sessions[key] = drafts
        // A refresh after the branch moves may also confirm an earlier delivery.
        for (revision, saved) in sessions where revision.matches(list) { saved.reconcile(list) }
        if !drafts.suggestedUpdates.isEmpty {
            drafts.suggestedUpdates = drafts.suggestedUpdates.filter { list.threads[$0.key]?.isResolved == false }
        }
        offerUpdates(in: list, key: key, drafts: drafts)
        return drafts
    }
}

struct EarlierReplyDrafts: View {
    let entries: [EarlierReplyDraft]

    var body: some View {
        if !entries.isEmpty {
            DisclosureGroup(handoffString("earlierDrafts")) {
                ForEach(entries.indices, id: \.self) { index in
                    let entry = entries[index]
                    VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                        Text(verbatim: entry.location).font(.headline)
                        Text(verbatim: "\(entry.base.prefix(12)) → \(entry.head.prefix(12))")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(verbatim: entry.body).fixedSize(horizontal: false, vertical: true)
                        if entry.unconfirmed {
                            Text(decisionString("uncertain")).font(.callout).foregroundStyle(.secondary)
                        }
                    }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(
                        .vertical, ReaderChrome.gap)
                }
            }
        }
    }
}

struct PullRequestCommentList: View {
    let generation: UUID
    let drafts: PullRequestReplyDrafts
    let earlierDrafts: [EarlierReplyDraft]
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
    var canRespond = true
    var filter: String

    var body: some View {
        VStack(spacing: ReaderChrome.gap) {
            if let count = comments.openCount {
                if count > 0 || openOnly {
                    Toggle(String(format: pullRequestString("openOnly"), count), isOn: $openOnly)
                        .toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            let onlyThreads = openOnly && comments.openCount != nil
            let items = comments.matching(filter, openOnly: onlyThreads)
            let messages = onlyThreads ? [] : comments.conversation?.matching(filter) ?? []
            if items.isEmpty && messages.isEmpty && earlierDrafts.isEmpty {
                Spacer()
                Text(pullRequestString("noMatches")).foregroundStyle(.secondary)
                Spacer()
            } else {
                List {
                    EarlierReplyDrafts(entries: earlierDrafts)
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                            identity(item)
                            CommentExcerpt(bodyText: item.body, searching: !filter.isEmpty)
                            actions(item)
                        }
                        .padding(.vertical, ReaderChrome.gap)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    }
                    if !messages.isEmpty {
                        Section(gitHubReviewString("conversation")) {
                            ForEach(messages) { message in
                                PullConversationMessage(message: message, target: comments.target)
                                    .padding(.vertical, ReaderChrome.gap)
                            }
                        }
                    }
                }.listStyle(.inset).id(generation)
            }
        }
        .disabled(!enabled)
    }

    private func identity(_ item: PullRequestComment) -> some View {
        let author = HStack(spacing: ReaderChrome.gap) {
            if item.inReplyTo != nil {
                Image(systemName: "arrow.turn.down.right")
                    .flipsForRightToLeftLayoutDirection(true).accessibilityHidden(true)
            }
            Text(verbatim: "@" + (item.user?.login ?? "GitHub")).fontWeight(.semibold).foregroundStyle(.primary)
            if comments.thread(for: item)?.isResolved == true, item.inReplyTo == nil {
                Label(pullRequestString("resolved"), systemImage: "checkmark.circle").fixedSize()
            }
        }
        let location = HStack(spacing: ReaderChrome.gap) {
            Text(verbatim: item.path).truncationMode(.middle).help(item.path)
            if let caption = item.caption(on: comments.pull) {
                Text(verbatim: caption).fixedSize()
            }
        }
        return HStack(spacing: ReaderChrome.gap) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ReaderChrome.gap) {
                    author
                    location
                }.fixedSize()
                VStack(alignment: .leading) {
                    author
                    location
                }
            }
            Spacer(minLength: 0)
            FullCommentButton(comment: item) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.body)
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).reviewHover()
                .accessibilityLabel(pullRequestString("showComment")).help(pullRequestString("showComment"))
        }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
    }

    private func actions(_ item: PullRequestComment) -> some View {
        ReviewCardFooter {
            if canReveal, let anchor = item.anchor(in: comments) {
                Button(pullRequestString("reveal")) { reveal(anchor) }
            }
            if canRespond, canReveal, let edit, comments.hasEditablePassage(item) {
                if comments.isCheckedOut {
                    Button(pullRequestString("editLocal")) { edit(item) }
                } else if canCheckOut && comments.canCheckOut {
                    Button(pullRequestString("switchAndEdit")) { edit(item) }
                }
            }
        } status: {
            if canRespond, comments.pull.state == "open", let login = comments.login {
                ReplyButton(comment: item, login: login, enabled: canRespond, drafts: drafts, send: reply)
            }
            PullThreadActions(
                item: item, comments: comments, canReply: canRespond, open: open, changeResolution: changeResolution)
        }.buttonStyle(.bordered)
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
        if canReply, comments.pull.state == "open", comments.login != nil, let changeResolution, item.inReplyTo == nil,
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
                ) { changeResolution(item) }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.medium))
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .reviewHover()
                .accessibilityLabel(overviewString("actions") + " · " + item.path)
                .help(overviewString("actions"))
        } else if let url {
            Button {
                open(url)
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).reviewHover()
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
        let hasUpdate = drafts.suggestedUpdates[comment.inReplyTo ?? comment.id] != nil
        let title = hasUpdate ? handoffString("replyUpdate") : pullRequestString("reply")
        Button(bodyText.wrappedValue.isEmpty ? title : discussionString("resume")) {
            drafts.beginReply(to: comment)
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
