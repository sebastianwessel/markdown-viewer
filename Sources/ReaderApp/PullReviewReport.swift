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
        let count = list.items.count + (list.conversation?.messages.count ?? 0)
        status =
            list.openCount.map { String(format: pullRequestString("threadCount"), count, $0) }
            ?? String(format: pullRequestString("commentCount"), count)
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

/// Browsing shares the account and revision boundary of a reply draft.
/// Only Comments applies the filter. The overview always shows every thread.
struct PullDiscussionState: Equatable {
    var filter = ""
    var conversation = false
    var composing = false
    var resolved = false
    var expanded = Set<Int>()
}

/// A reply does not resolve a thread. Only GitHub can confirm a resolution.
@MainActor
final class PullReviewReport: ObservableObject {
    let pull: GitHubReviewClient.Pull
    let input: SummaryInput
    #if !APP_STORE
        var merge: MergeReview?
    #endif
    // A single trip back from a decision reveals the prepared reply. It
    // must not reopen on scrolling, re-rendering or an account change.
    enum DraftTarget: Hashable {
        case conversation
        case thread(Int)
    }
    var preparedDraft: DraftTarget?

    func takePreparedReply(_ root: PullRequestComment) -> Bool {
        guard preparedDraft == .thread(root.id), acceptsChanges, !busy,
            conversations.contains(where: { $0.id == root.id }), drafts.text[root.id] != nil
        else { return false }
        preparedDraft = nil
        return true
    }

    private let session: PullReplySession
    private(set) var drafts = PullRequestReplyDrafts()
    var browsing: PullDiscussionState {
        get { drafts.browsing }
        set {
            objectWillChange.send()
            drafts.browsing = newValue
        }
    }
    @Published var refreshing = false
    @Published var resolving = false
    var busy: Bool { sending || resolving || refreshing }
    @Published private var discussions = ReportDiscussions()
    @Published var sending = false
    @Published var notice: String?
    @Published var dark = false
    @Published private(set) var valueChanges = [String: [String]]()

    var feedback: PullRequestComments? { discussions.feedback }
    var earlierDrafts: [EarlierReplyDraft] {
        guard let feedback else { return [] }
        return session.earlierDrafts(for: feedback)
    }
    var acceptsChanges: Bool { feedback?.pull.state == "open" && feedback?.login?.isEmpty == false }
    var canProposeEdits: Bool {
        guard let feedback, feedback.matchesDestination(pull), feedback.canPrepareLocalEdit else { return false }
        return pull.user == nil || pull.user?.login.lowercased() == feedback.login?.lowercased()
    }

    var ownsCheckout: Bool { ReviewDestination.forPull(pull, feedback: feedback).pull != nil }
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
        guard let list, list.matchesDestination(pull) else {
            discussions = ReportDiscussions(failed: failed || list != nil)
            return
        }
        #if !APP_STORE
            merge?.checkAccount(list.login)
        #endif
        let current = session.drafts(for: list)
        if current !== drafts { preparedDraft = nil }
        drafts = current
        discussions = ReportDiscussions(list)
        drafts.browsing.expanded.formIntersection(discussions.replies.keys)
    }

    /// A change to a quantity is a fact about the two revisions and does not
    /// establish a conflict, intent or importance.
    func loadValueChanges(using git: GitInspection = GitInspection()) async {
        let snapshot = input.snapshot
        guard let base = snapshot.baseCommit, let head = snapshot.currentCommit else { return }
        let files = snapshot.changes.filter {
            $0.url != snapshot.change.url && ($0.status == .modified || $0.status == .renamed)
                && valueChanges[$0.path] == nil
        }
        for start in stride(from: 0, to: files.count, by: 64) {
            let batch = Array(files[start..<min(start + 64, files.count)])
            guard let values = try? await git.branchValueChanges(batch, base: base, head: head), !Task.isCancelled
            else { return }
            let results = batch.map { ($0.path, values[$0.path] ?? [summaryString("inspect")]) }
            valueChanges.merge(results) { $1 }
        }
    }

    func replies(to root: PullRequestComment) -> [PullRequestComment] {
        discussions.replies[root.id] ?? []
    }

    func matching(_ roots: [PullRequestComment], search: String) -> [PullRequestComment] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return roots }
        return roots.filter { root in
            root.matches(query) || replies(to: root).contains { $0.matches(query) }
        }
    }

    func canUse(_ reply: PullRequestComment) -> Bool {
        guard !busy, canProposeEdits, let root = reply.inReplyTo,
            !reply.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let group = discussions.replies[root]
        else { return false }
        return group.contains {
            $0.id == reply.id && $0.path.utf8.elementsEqual(reply.path.utf8)
                && $0.user?.login == reply.user?.login && $0.body.utf8.elementsEqual(reply.body.utf8)
        }
    }

    func sendConversation(in list: PullRequestComments, refresh: @escaping () -> Void) {
        let text = drafts.general
        guard !busy, acceptsChanges, let feedback, list.matchesDestination(feedback.pull),
            feedback.conversation?.partial == false,
            feedback.conversation == list.conversation, feedback.login == list.login,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, session.beginWrite()
        else { return }
        sending = true
        notice = nil
        let drafts = self.drafts
        Task {
            var reload = true
            do {
                let client = GitHubReviewClient(root: input.snapshot.change.root)
                try await client.postConversation(text, in: list)
                if drafts.general.utf8.elementsEqual(text.utf8) { drafts.general = "" }
                notice = pullRequestString("replySent")
            } catch {
                let reason = error as? GitHubReviewError ?? .cannotRead
                if reason == .uncertain { drafts.awaitingGeneralConfirmation(text, in: list) }
                notice = PullThreadUpdate.failure(error, reply: text) ?? reason.message
                if reason == .stale || reason == .uncertain { update(nil, failed: true) }
                reload = false
            }
            session.endWrite()
            sending = false
            if reload { refresh() }
        }
    }

    func canEdit(_ root: PullRequestComment) -> Bool {
        guard let list = feedback, ownsCheckout,
            root.inReplyTo == nil, list.thread(for: root)?.isResolved != true,
            root.anchor(in: list)?.previous == false
        else { return false }
        return true
    }

    func edit(_ root: PullRequestComment, open: @escaping (PullRequestEdit) -> Void) {
        guard !busy, canEdit(root), let list = feedback, let discussion = PullDiscussion(list, root: root.id)
        else { return }
        let client = GitHubReviewClient(root: input.snapshot.change.root)
        refreshing = true
        notice = nil
        Task {
            defer { refreshing = false }
            do {
                let (base, _) = try await client.comparePullRequest(list.target, listed: pull)
                let refreshed = try await client.feedback(list.target)
                guard discussion.matches(refreshed), ReviewDestination.forPull(pull, feedback: refreshed).pull != nil
                else { throw GitHubReviewError.stale }
                let target = try await client.localEdit(for: root, in: list, against: base)
                guard let feedback, discussion.matches(feedback), canEdit(root) else { throw GitHubReviewError.stale }
                open(target)
            } catch {
                notice = (error as? GitHubReviewError)?.message ?? pullRequestString("localMismatch")
            }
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
    var commentsOnly = false
    var askAssistant: (([PullRequestComment]) -> Void)? = nil
    var editComment: ((PullRequestEdit) -> Void)? = nil
    var askConversation: (([PullConversation.Message]) -> Void)? = nil
    var updatePull: (() -> Void)? = nil
    private var search: String {
        commentsOnly ? report.browsing.filter.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    func setDark(_ dark: Bool) {
        if report.dark != dark { report.dark = dark }
    }

    var body: some View {
        #if !APP_STORE
            if let merge = report.merge, !commentsOnly {
                MergeReportPane(review: merge, report: report) { overview }
                    .environment(\.colorScheme, report.dark ? .dark : .light)
            } else {
                overview
            }
        #else
            overview
        #endif
    }

    private var overview: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "#\(report.pull.number)  " + report.pull.title)
                    .font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let refresh {
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).reviewHover()
                    .help(pullRequestString("refresh")).accessibilityLabel(pullRequestString("refresh"))
                    .disabled(report.busy)
                }
            }
            .padding(ReaderChrome.inset)
            if report.busy {
                let key = report.sending ? "sendingReply" : report.resolving ? "changingThread" : "loadingComments"
                HStack {
                    ProgressView().controlSize(.small)
                    Text(pullRequestString(key))
                }.padding(.bottom, ReaderChrome.gap)
            } else if let notice = report.notice {
                Label {
                    Text(verbatim: notice).textSelection(.enabled)
                } icon: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ReaderChrome.inset).padding(.bottom, ReaderChrome.gap)
            }
            Divider()
            if commentsOnly {
                HStack {
                    Text(verbatim: report.status).font(.callout).foregroundStyle(.secondary)
                    if let list = report.feedback,
                        !list.items.isEmpty
                            || list.conversation?.messages.isEmpty == false || !report.browsing.filter.isEmpty
                    {
                        TextField(pullRequestString("filter"), text: $report.browsing.filter)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 140)
                            .id(ObjectIdentifier(report.drafts))
                    }
                }.padding(.horizontal, ReaderChrome.inset).padding(.top, ReaderChrome.gap)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ReaderChrome.inset) {
                        if !commentsOnly {
                            #if !APP_STORE
                                if let merge = report.merge {
                                    MergeReportRow(review: merge).disabled(report.busy)
                                }
                            #endif
                            reviewAction
                            Text(verbatim: report.status).font(.callout).foregroundStyle(.secondary)
                        }
                        EarlierReplyDrafts(entries: report.earlierDrafts).id(ObjectIdentifier(report.drafts))
                        conversation.id(PullReviewReport.DraftTarget.conversation)
                        if let list = report.feedback, list.login == nil, !list.items.isEmpty, list.pull.state == "open"
                        {
                            Text(discussionString("account")).font(.callout).foregroundStyle(.secondary)
                        }
                        let open = report.matching(report.conversations, search: search)
                        let closed = report.matching(report.resolved, search: search)
                        if let list = report.feedback, !search.isEmpty, open.isEmpty, closed.isEmpty,
                            list.conversation?.matching(search).isEmpty != false
                        {
                            ContentUnavailableView(pullRequestString("noMatches"), systemImage: "magnifyingglass")
                        }
                        if let askAssistant, open.count > 1 {
                            Button(gitHubReviewString("askOpen"), systemImage: "sparkles") {
                                askAssistant(open.flatMap { [$0] + report.replies(to: $0) })
                            }.disabled(report.busy)
                        }
                        ForEach(open) { root in
                            discussion(root).id(PullReviewReport.DraftTarget.thread(root.id))
                        }
                        if !closed.isEmpty, !search.isEmpty {
                            Text(String(format: discussionString("resolved"), closed.count)).font(.headline)
                            ForEach(closed) { discussion($0) }
                        } else if !closed.isEmpty {
                            let offersReview =
                                reviewDecision != nil && report.canProposeEdits
                                && closed.contains { !report.replies(to: $0).isEmpty }
                            ReviewDisclosure(
                                title: String(format: discussionString("resolved"), closed.count),
                                isExpanded: $report.browsing.resolved,
                                detail: offersReview ? discussionString("resolvedHelp") : nil
                            ) {
                                LazyVStack(alignment: .leading, spacing: ReaderChrome.inset) {
                                    ForEach(closed) { discussion($0) }
                                }.padding(.top, ReaderChrome.gap)
                            }
                        }
                        if !commentsOnly { fileReview }
                    }.frame(maxWidth: 820, alignment: .leading).padding(ReaderChrome.inset)
                        .frame(maxWidth: .infinity)
                }.disabled(report.sending || report.resolving)
                    .onAppear {
                        guard !commentsOnly, let target = report.preparedDraft else { return }
                        proxy.scrollTo(target, anchor: .bottom)
                        if target == .conversation { report.preparedDraft = nil }
                    }
            }
        }
        .environment(\.colorScheme, report.dark ? .dark : .light)
        .onAppear { if !commentsOnly { summary.load() } }
        .task(id: ObjectIdentifier(report)) { if !commentsOnly { await report.loadValueChanges() } }
        .onExitCommand {
            if commentsOnly, !report.browsing.filter.isEmpty {
                report.browsing.filter = ""
            } else if !report.sending, !report.resolving {
                close()
            }
        }
    }

    private var reviewAction: some View {
        let updating = report.ownsCheckout && updatePull != nil
        let detail = workspaceAction(updating ? "update" : "collect")
        return Button {
            if updating {
                guard report.ownsCheckout, !report.busy else { return }
                updatePull?()
            } else {
                comments()
            }
        } label: {
            HStack(spacing: ReaderChrome.inset) {
                Image(systemName: updating ? "arrow.up.circle" : "bubble.left.and.bubble.right")
                    .font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(updating ? pullUpdateString("menu") : pullRequestString("commentsTab")).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
            }
            .padding(.vertical, ReaderChrome.gap).contentShape(Rectangle()).multilineTextAlignment(.leading)
        }.buttonStyle(.plain).reviewHover().disabled(report.busy)
    }

    @ViewBuilder private var conversation: some View {
        if let list = report.feedback, let general = list.conversation, let refresh {
            let messages = general.matching(search)
            let view = PullConversationView(
                report: report, drafts: report.drafts, list: list, messages: messages,
                ask: askConversation, refresh: refresh
            ).id(ObjectIdentifier(report.drafts))
            if let login = list.login, !login.isEmpty, !general.partial, messages.isEmpty, search.isEmpty {
                view
            } else if !messages.isEmpty {
                if list.items.isEmpty || !search.isEmpty {
                    view
                } else {
                    ReviewDisclosure(
                        title: gitHubReviewString("conversation") + " (\(messages.count))",
                        isExpanded: $report.browsing.conversation
                    ) { view }
                }
            }
            if general.partial {
                Text(gitHubReviewString("incomplete")).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var fileReview: some View {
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
    }

    private func discussion(_ root: PullRequestComment) -> some View {
        let answers = report.replies(to: root)
        return VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            if let anchor = root.location(on: report.pull) {
                let reveal = [pullRequestString("reveal"), root.path, anchor.caption].joined(separator: " · ")
                Button {
                    inspect(root)
                } label: {
                    HStack(spacing: ReaderChrome.gap) {
                        Label(root.path, systemImage: "doc.text").lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(verbatim: anchor.caption).fixedSize()
                    }.font(.callout).foregroundStyle(.tint)
                        .frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
                }
                .buttonStyle(.plain).reviewHover().help(reveal).accessibilityLabel(reveal)
            } else {
                HStack(spacing: ReaderChrome.gap) {
                    Text(verbatim: root.path).lineLimit(1).truncationMode(.middle).help(root.path)
                    if let caption = root.caption(on: report.pull) {
                        Spacer(minLength: 0)
                        Text(verbatim: caption).fixedSize()
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
            message(root)
            if answers.count > 1, !search.isEmpty {
                ForEach(answers.dropLast()) { answer in
                    response(answer, root: root, latest: false)
                }
            } else if answers.count > 1 {
                ReviewDisclosure(
                    title: String(format: discussionString("earlier"), answers.count - 1),
                    isExpanded: Binding(
                        get: { report.browsing.expanded.contains(root.id) },
                        set: {
                            if $0 {
                                report.browsing.expanded.insert(root.id)
                            } else {
                                report.browsing.expanded.remove(root.id)
                            }
                        }
                    )
                ) {
                    ForEach(answers.dropLast()) { answer in
                        response(answer, root: root, latest: false)
                    }
                }.font(.callout).padding(.leading, ReaderChrome.gap)
            }
            if let latest = answers.last { response(latest, root: root, latest: true) }
            ReviewCardFooter {
                if let editComment, report.canEdit(root) {
                    Button(pullRequestString("editLocal"), systemImage: "pencil") {
                        report.edit(root, open: editComment)
                    }
                }
                if let askAssistant, report.feedback?.thread(for: root)?.isResolved != true {
                    Button(gitHubReviewString("askThread"), systemImage: "sparkles") {
                        askAssistant([root] + answers)
                    }
                }
            } status: {
                if let reply, let login = report.feedback?.login, root.inReplyTo == nil, report.acceptsChanges {
                    ReplyButton(
                        comment: root, login: login, enabled: !report.busy,
                        drafts: report.drafts, send: reply,
                        openPreparedDraft: { !commentsOnly && report.takePreparedReply(root) }
                    ).id(ObjectIdentifier(report.drafts))
                        .accessibilityHint(pullRequestString("replyPrompt") + " · " + root.path)
                }
                if let feedback = report.feedback, root.inReplyTo == nil {
                    PullThreadActions(
                        item: root, comments: feedback, canReply: report.acceptsChanges,
                        open: { url in
                            // Without a window to explain a failure, still open the page.
                            if let window = NSApp.keyWindow {
                                _ = window.openGitHubPage(url)
                            } else {
                                NSWorkspace.shared.open(url)
                            }
                        }, changeResolution: changeResolution)
                }
            }.buttonStyle(.bordered).disabled(report.busy)
        }.reviewCard(selected: false)
    }

    private func response(_ answer: PullRequestComment, root: PullRequestComment, latest: Bool) -> some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            message(answer)
            if let reviewDecision, report.canProposeEdits, root.inReplyTo == nil,
                !answer.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                Button {
                    guard report.canUse(answer) else { return }
                    reviewDecision(answer)
                } label: {
                    Label(discussionString(latest ? "review" : "use"), systemImage: "doc.text.magnifyingglass")
                        .fixedSize(horizontal: false, vertical: true)
                }.buttonStyle(.bordered).disabled(report.busy)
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
            if let parts = PullRequestSuggestion.parts(in: item.body) {
                if !parts.prose.isEmpty {
                    Text(verbatim: parts.prose).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                Text(gitHubReviewString("Suggested change")).font(.callout.weight(.medium))
                ReviewPassage(
                    text: parts.replacement.isEmpty ? pullRequestString("deleteLines") : parts.replacement, added: true)
            } else {
                Text(verbatim: item.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

}

private struct PullFileRow: View {
    let file: GitChange
    let report: PullReviewReport
    let open: (URL) -> Void

    var body: some View {
        let snapshot = report.input.snapshot
        let changes = report.valueChanges[file.path] ?? []
        Button {
            open(file.url)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                if let marker = FileMarker(file.status, folder: false) {
                    Image(systemName: marker.symbol)
                        .foregroundStyle(Color(nsColor: marker.color))
                        .frame(width: 16).help(marker.description)
                        .accessibilityLabel(marker.description)
                } else {
                    Image(systemName: "doc.text").frame(width: 16).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: file.url.lastPathComponent).fontWeight(.medium)
                        .foregroundStyle(file.url == snapshot.change.url ? Color.accentColor : Color.primary)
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
            }
            .frame(minHeight: ReaderChrome.actionSize)
            .contentShape(Rectangle()).multilineTextAlignment(.leading)
        }.buttonStyle(.plain).reviewHover()
            .accessibilityAddTraits(file.url == snapshot.change.url ? .isSelected : [])
    }
}
