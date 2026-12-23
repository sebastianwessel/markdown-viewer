import ReaderRendering
import SwiftUI

func discussionString(_ key: String) -> String {
    localized(key, table: "PullDecisionReport")
}

/// Keep GitHub's discussion order and every intermediate clarification. An
/// unavailable first comment must never turn a reply into a new question.
private struct ReportDiscussions {
    let feedback: PullRequestComments?
    var open = [PullRequestComment]()
    var resolved = [PullRequestComment]()
    var replies = [Int: [PullRequestComment]]()
    var counts = [String: Int]()
    var status: String

    init(_ list: PullRequestComments? = nil, failed: Bool = false) {
        feedback = list
        guard let list else {
            status = pullRequestString(failed ? "commentsUnavailable" : "loadingComments")
            return
        }
        status =
            list.openCount.map { String(format: pullRequestString("threadCount"), list.items.count, $0) }
            ?? String(format: pullRequestString("commentCount"), list.items.count)
        let groups = Dictionary(grouping: list.items) { $0.inReplyTo ?? $0.id }
        var seen = Set<Int>()
        for item in list.items {
            let id = item.inReplyTo ?? item.id
            guard seen.insert(id).inserted, let messages = groups[id] else { continue }
            let root = messages.first { $0.id == id } ?? item
            replies[root.id] = messages.filter { $0.id != root.id }
            if list.thread(for: root)?.isResolved == true {
                resolved.append(root)
            } else {
                open.append(root)
                counts[root.path, default: 0] += 1
            }
        }
    }
}

/// A reply does not resolve a thread. Only GitHub can confirm a resolution.
@MainActor
final class PullReviewReport: ObservableObject {
    let pull: GitHubReviewClient.Pull
    let input: SummaryInput
    private let session: PullReplySession
    private(set) var drafts = PullRequestReplyDrafts()
    @Published var refreshing = false
    @Published var resolving = false
    var busy: Bool { sending || resolving || refreshing }
    @Published private var discussions = ReportDiscussions()
    @Published var sending = false
    @Published var notice: String?
    @Published var dark = false

    var feedback: PullRequestComments? { discussions.feedback }
    var acceptsChanges: Bool { feedback?.pull.state == "open" && feedback?.login != nil }
    var conversations: [PullRequestComment] { discussions.open }
    var resolved: [PullRequestComment] { discussions.resolved }
    var counts: [String: Int] { discussions.counts }
    var status: String { discussions.status }
    var latestReplies: [Int: PullRequestComment] {
        conversations.reduce(into: [:]) { $0[$1.id] = discussions.replies[$1.id]?.last }
    }

    init(pull: GitHubReviewClient.Pull, input: SummaryInput, session: PullReplySession? = nil) {
        self.session = session ?? PullReplySession()
        self.pull = pull
        self.input = input
    }

    func update(_ list: PullRequestComments?, failed: Bool) {
        refreshing = false
        guard let list, list.pull.matches(pull), list.target.number == pull.number,
            pull.belongs(to: list.target.repository)
        else {
            discussions = ReportDiscussions(failed: failed || list != nil)
            return
        }
        drafts = session.drafts(for: list)
        discussions = ReportDiscussions(list)
    }

    func replies(to root: PullRequestComment) -> [PullRequestComment] {
        discussions.replies[root.id] ?? []
    }

    func canUse(_ reply: PullRequestComment) -> Bool {
        guard !busy, acceptsChanges, let root = reply.inReplyTo,
            !reply.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let group = discussions.replies[root]
        else { return false }
        return group.contains {
            $0.id == reply.id && $0.path.utf8.elementsEqual(reply.path.utf8)
                && $0.user?.login == reply.user?.login && $0.body.utf8.elementsEqual(reply.body.utf8)
        }
    }
}

struct PullReviewReportView: InspectorAppearance {
    @ObservedObject var report: PullReviewReport
    @ObservedObject var summary: ReviewSummaryModel
    let openFile: (URL) -> Void
    let comments: () -> Void
    let inspect: (PullRequestComment) -> Void
    let analyze: (() -> Void)?
    var reply: ((PullRequestComment, String) -> Void)? = nil
    var reviewDecision: ((PullRequestComment) -> Void)? = nil
    var refresh: (() -> Void)? = nil
    var changeResolution: ((PullRequestComment) -> Void)? = nil
    let close: () -> Void

    func setDark(_ dark: Bool) {
        if report.dark != dark { report.dark = dark }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "#\(report.pull.number)  " + report.pull.title)
                    .font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let refresh {
                    Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help(pullRequestString("refresh")).accessibilityLabel(pullRequestString("refresh"))
                        .disabled(report.busy)
                }
                Button(sidebarString("Done"), action: close).keyboardShortcut(.cancelAction)
                    .disabled(report.sending || report.resolving)
            }
            .padding(ReaderChrome.inset)
            if report.busy {
                let key = report.sending ? "sendingReply" : report.resolving ? "changingThread" : "loadingComments"
                HStack {
                    ProgressView().controlSize(.small)
                    Text(pullRequestString(key))
                }.padding(.bottom, ReaderChrome.gap)
            } else if let notice = report.notice {
                Text(verbatim: notice).font(.callout).textSelection(.enabled).padding(
                    [.horizontal, .bottom], ReaderChrome.gap)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ReaderChrome.inset) {
                    HStack {
                        Button(
                            pullRequestString("commentsTab"), systemImage: "bubble.left.and.bubble.right",
                            action: comments
                        ).disabled(report.sending)
                        Text(verbatim: report.status).font(.callout).foregroundStyle(.secondary)
                    }
                    if let list = report.feedback, list.login == nil, !list.items.isEmpty, list.pull.state == "open" {
                        Text(discussionString("account")).font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(report.conversations) { discussion($0) }
                    if !report.resolved.isEmpty {
                        DisclosureGroup {
                            LazyVStack(alignment: .leading, spacing: ReaderChrome.inset) {
                                ForEach(report.resolved) { discussion($0) }
                            }.padding(.top, ReaderChrome.gap)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: discussionString("resolved"), report.resolved.count))
                                    .font(.headline)
                                if reviewDecision != nil, report.acceptsChanges,
                                    report.resolved.contains(where: { !report.replies(to: $0).isEmpty })
                                {
                                    Text(discussionString("resolvedHelp")).font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    if !report.input.snapshot.changes.isEmpty {
                        Divider()
                        Text(verbatim: String(format: summaryString("prFiles"), report.pull.number))
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(report.input.snapshot.changes, id: \.path) { file in
                            PullFileRow(file: file, report: report, open: openFile)
                        }
                    }
                    Divider()
                    Text(
                        verbatim: assistantString("Current file") + " · "
                            + report.input.snapshot.change.url.lastPathComponent
                    )
                    .help(report.input.snapshot.change.path)
                    .font(.headline).accessibilityAddTraits(.isHeader)
                    if let analyze {
                        Button(summaryString("summarize"), systemImage: "sparkles", action: analyze)
                            .disabled(!summary.available)
                    }
                    if let items = summary.brief?.items {
                        ForEach(items.indices, id: \.self) { i in
                            let item = items[i]
                            Button {
                                close()
                                summary.show(i, comment: false, snapshot: report.input.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: item.section).font(.callout).foregroundStyle(.secondary)
                                    if item.transition != nil {
                                        Text(verbatim: item.changeTitle).fontWeight(.medium)
                                    } else {
                                        if let before = item.before { ReviewPassage(text: before, added: false) }
                                        if let current = item.current { ReviewPassage(text: current, added: true) }
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).help(summaryString("show")).reviewHover()
                        }
                    }
                }.frame(maxWidth: 820, alignment: .leading).padding(ReaderChrome.inset)
                    .frame(maxWidth: .infinity)
            }.disabled(report.sending || report.resolving)
        }
        .environment(\.colorScheme, report.dark ? .dark : .light)
        .onAppear { summary.load() }
    }

    private func discussion(_ root: PullRequestComment) -> some View {
        let answers = report.replies(to: root)
        return VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
                if root.location(on: report.pull) != nil {
                    Button {
                        inspect(root)
                    } label: {
                        Label(root.path, systemImage: "doc.text")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.link)
                    .help(pullRequestString("reveal") + " · " + root.path)
                    .accessibilityLabel(pullRequestString("reveal") + " · " + root.path)
                } else {
                    Text(verbatim: root.path).lineLimit(1).truncationMode(.middle).help(root.path)
                }
                Spacer(minLength: 0)
                if let reply, let login = report.feedback?.login, root.inReplyTo == nil, report.acceptsChanges {
                    ReplyButton(
                        comment: root, login: login, enabled: !report.busy,
                        drafts: report.drafts, send: reply
                    ).id(ObjectIdentifier(report.drafts)).disabled(report.busy).fixedSize()
                        .accessibilityHint(pullRequestString("replyPrompt") + " · " + root.path)
                }
                if let feedback = report.feedback, root.inReplyTo == nil {
                    PullThreadActions(
                        item: root, comments: feedback, canReply: !report.busy,
                        open: { _ = NSWorkspace.shared.open($0) }, changeResolution: changeResolution)
                }
            }.font(.callout).foregroundStyle(.secondary)
            message(root)
            if answers.count > 1 {
                DisclosureGroup(String(format: discussionString("earlier"), answers.count - 1)) {
                    ForEach(answers.dropLast()) { answer in
                        response(answer, root: root, latest: false)
                    }
                }.font(.callout).padding(.leading, ReaderChrome.gap)
            }
            if let latest = answers.last { response(latest, root: root, latest: true) }
        }.reviewCard(selected: false)
    }

    private func response(_ answer: PullRequestComment, root: PullRequestComment, latest: Bool) -> some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            message(answer)
            if let reviewDecision, report.acceptsChanges, root.inReplyTo == nil,
                !answer.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                Button {
                    guard report.canUse(answer) else { return }
                    reviewDecision(answer)
                } label: {
                    Label(discussionString(latest ? "review" : "use"), systemImage: "doc.text.magnifyingglass")
                        .fixedSize(horizontal: false, vertical: true)
                }.buttonStyle(.link).disabled(report.busy)
                    .accessibilityHint(author(answer) + " · " + root.path)
            }
        }
        .padding(.leading, ReaderChrome.inset)
        .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }
    }

    private func author(_ item: PullRequestComment) -> String {
        item.user.map { "@" + $0.login } ?? discussionString("unknown")
    }

    private func message(_ item: PullRequestComment) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: author(item)).font(.callout.weight(.semibold))
            Text(verbatim: item.body)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

}

/// Read visible rows lazily. A change to a quantity is a fact about the two
/// revisions and does not establish a conflict, intent or importance.
private struct PullFileRow: View {
    let file: GitChange
    let report: PullReviewReport
    let open: (URL) -> Void
    @State private var changes = [String]()

    var body: some View {
        let snapshot = report.input.snapshot
        Button {
            open(file.url)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: file.url == snapshot.change.url ? "doc.text.fill" : "doc.text")
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: file.url.lastPathComponent).fontWeight(.medium)
                        .lineLimit(2).truncationMode(.middle).help(file.path)
                    if file.path.contains("/") {
                        Text(verbatim: (file.path as NSString).deletingLastPathComponent)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(file.path)
                    }
                    ForEach(changes.indices, id: \.self) { i in
                        Text(verbatim: changes[i]).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if let count = report.counts[file.path] {
                    Label(String(count), systemImage: "bubble.left").foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
            }.contentShape(Rectangle()).multilineTextAlignment(.leading)
        }.buttonStyle(.plain).reviewHover()
            .task {
                guard file.url != snapshot.change.url, file.status == .modified || file.status == .renamed,
                    let base = snapshot.baseCommit, let head = snapshot.currentCommit
                else { return }
                do {
                    let values = try await GitInspection().branchValueChanges(file, base: base, head: head)
                    if !Task.isCancelled { changes = values }
                } catch {
                    if !Task.isCancelled { changes = [summaryString("inspect")] }
                }
            }
    }
}
