import Foundation
import ReaderRendering
import SwiftUI

/// General conversation and review summaries have independent server IDs. Neither
/// is a diff thread and neither can be resolved as one.
struct PullConversation: Equatable, Sendable {
    enum Kind: String, Sendable, Encodable { case comment, review }

    struct Message: Identifiable, Equatable, Sendable, Encodable {
        let kind: Kind
        let number: Int
        let login: String?
        let body: String
        let timestamp: String
        var id: String { "\(kind.rawValue)-\(number)" }

        func destination(in target: PullRequestTarget) -> URL? {
            guard number > 0, let url = target.conversation else { return nil }
            let fragment = kind == .comment ? "issuecomment-" : "pullrequestreview-"
            return URL(string: url.absoluteString + "#" + fragment + String(number))
        }
    }

    struct Entry: Decodable {
        enum CodingKeys: String, CodingKey {
            case id, user, state, body
            case createdAt = "created_at"
            case submittedAt = "submitted_at"
        }

        let id: Int
        let user: PullRequestComment.Author?
        let state: String?
        let body: String?
        let createdAt: String?
        let submittedAt: String?
    }

    let messages: [Message]
    let partial: Bool

    static func context(for selected: [Message], in list: PullRequestComments) -> String? {
        guard let conversation = list.conversation, !selected.isEmpty,
            list.pull.belongs(to: list.target.repository), list.pull.number == list.target.number
        else { return nil }
        let ids = Set(selected.map(\.id))
        let messages = conversation.messages.filter { ids.contains($0.id) }
        guard messages == selected else { return nil }
        struct Context: Encodable {
            let repository: String
            let pull: Int
            let base, head: String
            let partial: Bool
            let messages: [Message]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let context = Context(
            repository: list.target.repository, pull: list.target.number, base: list.pull.base.sha,
            head: list.pull.head.sha, partial: conversation.partial || messages.count != conversation.messages.count,
            messages: messages)
        return (try? encoder.encode(context)).flatMap { String(data: $0, encoding: .utf8) }
    }

    func matching(_ search: String) -> [Message] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return messages }
        return messages.filter {
            $0.body.localizedStandardContains(query)
                || $0.login.map { ("@" + $0).localizedStandardContains(query) } == true
        }
    }
    init(comments: [Entry]?, reviews: [Entry]?) {
        partial = comments == nil || reviews == nil
        var ordered: [Message] = []
        var seen = Set<String>()
        func collect(_ rows: [Entry], kind: Kind) {
            for entry in rows where entry.id > 0 {
                guard let body = entry.body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                if kind == .review && (entry.state?.uppercased() == "PENDING" || entry.submittedAt == nil) { continue }
                let message = Message(
                    kind: kind, number: entry.id, login: entry.user?.login, body: body,
                    timestamp: entry.submittedAt ?? entry.createdAt ?? "")
                if seen.insert(message.id).inserted { ordered.append(message) }
            }
        }
        collect(comments ?? [], kind: .comment)
        collect(reviews ?? [], kind: .review)
        messages = ordered.sorted { $0.timestamp < $1.timestamp }
    }
}

extension GitHubReviewClient {
    private func conversation(_ target: PullRequestTarget) throws -> PullConversation {
        let base = "repos/\(target.repository)"
        let comments: [PullConversation.Entry]? = try? pages("\(base)/issues/\(target.number)/comments")
        try Task.checkCancellation()
        let reviews: [PullConversation.Entry]? = try? pages("\(base)/pulls/\(target.number)/reviews")
        try Task.checkCancellation()
        return PullConversation(comments: comments, reviews: reviews)
    }

    func allFeedback(_ target: PullRequestTarget) throws -> PullRequestComments {
        var list = try feedback(target)
        list.conversation = try conversation(target)
        return list
    }

    func postConversation(_ text: String, in list: PullRequestComments) throws {
        guard let expected = list.conversation, !expected.partial, let login = list.login,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            list.pull.state == "open", try origin() == list.target.repository,
            try conversation(list.target) == expected, try signedInLogin() == login
        else { throw GitHubReviewError.stale }
        let current = try pullRequest(list.target)
        guard current.state == "open", current.matches(list.pull), try origin() == list.target.repository
        else { throw GitHubReviewError.stale }
        let body = try JSONSerialization.data(withJSONObject: ["body": text])
        try Task.checkCancellation()
        do {
            let bytes = try post(body, to: "repos/\(list.target.repository)/issues/\(list.target.number)/comments")
            let sent = try JSONDecoder().decode(PullConversation.Entry.self, from: bytes)
            guard sent.id > 0, sent.user?.login == login, sent.body?.utf8.elementsEqual(text.utf8) == true else {
                throw GitHubReviewError.uncertain
            }
        } catch GitHubReviewError.rejected { throw GitHubReviewError.rejected } catch {
            throw GitHubReviewError.uncertain
        }
    }
}

struct PullConversationMessage: View {
    let message: PullConversation.Message
    let target: PullRequestTarget
    var ask: (([PullConversation.Message]) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            HStack {
                Text(verbatim: message.login.map { "@" + $0 } ?? discussionString("unknown"))
                    .fontWeight(.semibold)
                if message.kind == .review { Text(gitHubReviewString("Review summary")) }
                Spacer()
                if let url = message.destination(in: target) {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                            .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).reviewHover()
                        .accessibilityLabel(gitHubReviewString("Open on GitHub"))
                        .help(gitHubReviewString("Open on GitHub"))
                }
            }.font(.callout).foregroundStyle(.secondary)
            Text(verbatim: message.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let ask {
                Button(gitHubReviewString("askThread"), systemImage: "sparkles") { ask([message]) }
                    .buttonStyle(.link)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A shortcut can run before the input method has published its last edit.
/// Read only the mounted field and match it to this destination's draft.
@MainActor
final class PullMessageField {
    weak var editor: MarkdownComposerView?

    func confirmed(_ draft: @autoclosure () -> String) -> String? {
        guard let editor, editor.window != nil, editor.isEnabled else { return nil }
        editor.commitComposition()
        guard !editor.isComposing, editor.string.utf8.elementsEqual(draft().utf8),
            !editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return editor.string
    }
}

/// The SwiftUI counterpart of `ReviewSheetLayout.footer`. Extras lead, then
/// Cancel (Escape) and the confirming action (Command-Return) trail.
struct ReviewEditorFooter<Leading: View>: View {
    let title: String
    var enabled = true
    /// Turn off in a shared window while the editor does not have focus.
    var shortcuts = true
    let cancel: () -> Void
    let confirm: () -> Void
    @ViewBuilder var leading: Leading

    var body: some View {
        HStack(spacing: ReaderChrome.gap) {
            leading
            Spacer(minLength: 0)
            Button(reviewString("Cancel"), action: cancel)
                .keyboardShortcut(shortcuts ? KeyboardShortcut.cancelAction : nil)
            Button(title) {
                // Holding the keys must not carry a preview on to sending it.
                if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
                confirm()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(shortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .disabled(!enabled)
        }
    }
}

struct PullConversationView: View {
    @ObservedObject var report: PullReviewReport
    @ObservedObject var drafts: PullRequestReplyDrafts
    let list: PullRequestComments
    let messages: [PullConversation.Message]
    let ask: (([PullConversation.Message]) -> Void)?
    let refresh: () -> Void
    private var composing: Bool {
        get { report.browsing.composing }
        nonmutating set { report.browsing.composing = newValue }
    }
    @State private var preview: String?
    @State private var focused = false
    @State private var field = PullMessageField()

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            if let ask, messages.count > 1 {
                Button(gitHubReviewString("askAll"), systemImage: "sparkles") { ask(messages) }
            }
            ForEach(messages) { message in
                PullConversationMessage(message: message, target: list.target, ask: ask)
                Divider()
            }
            if let login = list.login, report.acceptsChanges, list.conversation?.partial == false {
                if composing {
                    Text(verbatim: String(format: pullRequestString("replyAs"), login) + " · #\(list.pull.number)")
                        .font(.callout).foregroundStyle(.secondary)
                    if let preview {
                        Text(verbatim: preview).textSelection(.enabled)
                    } else {
                        MarkdownComposer(
                            text: $drafts.general, label: gitHubReviewString("teamMessage"), focused: $focused,
                            placeholder: gitHubReviewString("teamMessage"), onMount: { field.editor = $0 }
                        )
                        .id(ObjectIdentifier(drafts))
                        .frame(height: 180)
                        .onAppear { focused = true }
                        .onDisappear { focused = false }
                    }
                    ReviewEditorFooter(
                        title: preview == nil
                            ? gitHubReviewString("Review preview") : pullRequestString("sendReply"),
                        enabled: !drafts.general.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        shortcuts: focused || preview != nil,
                        cancel: {
                            preview = nil
                            composing = false
                        }, confirm: confirm
                    ) {
                        if preview != nil { Button(gitHubReviewString("editCopies")) { preview = nil } }
                    }
                } else {
                    Button(drafts.general.isEmpty ? gitHubReviewString("teamMessage") : discussionString("resume")) {
                        preview = nil
                        composing = true
                    }
                }
            }
        }
        .onChange(of: ObjectIdentifier(drafts)) { preview = nil }
        .onChange(of: list.conversation) { preview = nil }
        .disabled(report.busy).reviewCard(selected: false)
    }

    private func confirm() {
        guard let approved = preview else {
            preview = field.confirmed(drafts.general)
            return
        }
        preview = nil
        guard report.drafts === drafts, drafts.general.utf8.elementsEqual(approved.utf8) else { return }
        composing = false
        report.sendConversation(in: list, refresh: refresh)
    }
}
