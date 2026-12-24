import ReaderRendering
import SwiftUI

/// A one-way copy. The private comment remains intact in ReviewStore, and is
/// never eligible for the ordinary folder export or automatic PR collection.
struct GitHubCommentBatch: Sendable {
    let items: [CommentItem]
    let messages: [UUID: String]

    func prepare(root: URL) throws -> [ReviewDraft] {
        let project = root.standardizedFileURL.resolvingSymlinksInPath()
        guard !items.isEmpty, Set(items.map { $0.note.id }).count == items.count,
            items.allSatisfy({ CheckpointFile.path(of: $0.url.standardizedFileURL, in: project) != nil }),
            CommentCollection.isCurrent(items)
        else { throw GitHubReviewError.stale }
        var originals: [URL: String] = [:]
        return try items.map { item in
            try Task.checkCancellation()
            let url = item.url.standardizedFileURL
            guard let path = CheckpointFile.path(of: url, in: project),
                url.path.utf8.elementsEqual(url.resolvingSymlinksInPath().path.utf8),
                ReaderView.isMarkdownFile(url), !item.note.resolved,
                let message = messages[item.note.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !message.isEmpty
            else { throw GitHubReviewError.stale }
            var note = item.note
            note.comment = message
            // Checkpoints track this as a request. The outgoing message is verbatim.
            if note.intent == .note { note.intent = .question }
            note.relatedID = nil
            note.topic = nil
            note.acceptedSuggestion = nil
            let source: String?
            if let anchor = note.source, let commit = anchor.commit {
                let original = anchor.path ?? path
                guard CheckpointFile.valid(original), GitInspection.isCommitID(commit) else {
                    throw GitHubReviewError.stale
                }
                source = try GitInspection().reviewText(path: original, commit: commit, root: project)
            } else {
                if originals[url] == nil {
                    originals[url] = try CheckpointFile.read(path, in: project, captureBookmark: false).text
                }
                source = originals[url]
            }
            if let anchor = note.source {
                guard let source, PassageAnchor.fingerprint(source) == anchor.digest else {
                    throw GitHubReviewError.stale
                }
            }
            return ReviewDraft(url: url, note: note, source: source)
        }
    }

    /// The user may omit unmatched comments in the final preview. Revalidate
    /// exactly the included copies, never the entire folder.
    func validate(_ drafts: [ReviewDraft], root: URL) throws {
        let ids = Set(drafts.map(\.id))
        guard !ids.isEmpty, ids.count == drafts.count else { throw GitHubReviewError.stale }
        let included = GitHubCommentBatch(items: items.filter { ids.contains($0.note.id) }, messages: messages)
        let fresh = try included.prepare(root: root)
        guard fresh.count == drafts.count else { throw GitHubReviewError.stale }
        let lookup = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
        for draft in drafts {
            guard let current = lookup[draft.id], current.url.path.utf8.elementsEqual(draft.url.path.utf8),
                current.note == draft.note, current.note.comment.utf8.elementsEqual(draft.note.comment.utf8)
            else { throw GitHubReviewError.stale }
        }
    }
}

extension GitHubReviewClient {
    /// A hand-picked comment can be addressed to any explicitly selected open
    /// PR in this repository. Ordinary discovery remains bound to the checkout.
    func commentDestinations(preferred: Pull?) throws -> Session {
        if let preferred { return try discover(preferred: preferred) }
        let repository = try origin()
        let login = try signedInLogin()
        let pulls = try openPulls(in: repository)
        guard !pulls.isEmpty else { throw GitHubReviewError.noPull }
        return Session(repository: repository, login: login, pulls: pulls, isPinned: true)
    }
}

@MainActor
final class GitHubCommentComposer: ObservableObject {
    let items: [CommentItem]
    @Published var messages: [UUID: String] = [:]
    private var destination: Int?
    private var saved: [Int: [UUID: String]] = [:]
    var batch: GitHubCommentBatch { GitHubCommentBatch(items: items, messages: messages) }

    init(items: [CommentItem]) {
        self.items = items
        messages = initialMessages
    }

    private var initialMessages: [UUID: String] {
        var result: [UUID: String] = [:]
        for item in items where ReviewDraft.shareable(item.note) {
            result[item.note.id] = item.note.comment
        }
        return result
    }

    func select(_ number: Int) {
        guard destination != number else { return }
        if let destination { saved[destination] = messages }
        messages = saved[number] ?? initialMessages
        destination = number
    }
}

struct GitHubOutgoingComments: View {
    @ObservedObject var composer: GitHubCommentComposer

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: ReaderChrome.inset) {
                ForEach(composer.items, id: \.note.id) { item in
                    let id = item.note.id
                    VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                        Text(verbatim: item.path).font(.headline).textSelection(.enabled)
                        if !item.note.comment.isEmpty {
                            Text(verbatim: item.note.comment).foregroundStyle(.secondary).textSelection(.enabled)
                            if composer.messages[id, default: ""].isEmpty {
                                Button(gitHubReviewString("copyText")) { composer.messages[id] = item.note.comment }
                                    .buttonStyle(.link)
                            }
                        } else {
                            Text(verbatim: item.note.anchor.quote).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        TextField(
                            gitHubReviewString("teamMessage"),
                            text: Binding(get: { composer.messages[id] ?? "" }, set: { composer.messages[id] = $0 }),
                            axis: .vertical
                        )
                        .textFieldStyle(.roundedBorder).lineLimit(2...8)
                        .accessibilityLabel(gitHubReviewString("teamMessage") + " · " + item.path)
                    }
                    Divider()
                }
            }.padding(.trailing, ReaderChrome.gap)
        }
    }
}
