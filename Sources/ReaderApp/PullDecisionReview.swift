import ReaderRendering
import SwiftUI

func decisionString(_ key: String) -> String { localized(key, table: "PullDecision") }

/// A reply is evidence for a decision, not an instruction to edit or post.
struct PullDiscussion {
    let list: PullRequestComments
    let question: PullRequestComment

    init?(_ list: PullRequestComments, root: Int) {
        guard let question = list.items.first(where: { $0.id == root && $0.inReplyTo == nil }) else { return nil }
        self.question = question
        self.list = list
    }

    var replies: [PullRequestComment] { list.discussion(question.id).filter { $0.inReplyTo == question.id } }

    func matches(_ next: PullRequestComments) -> Bool {
        let id = question.id
        return next.target.repository == list.target.repository && next.target.number == list.target.number
            && next.pull.matches(list.pull) && next.pull.state == "open" && list.login != nil
            && next.login == list.login
            && next.threads[id] == list.threads[id]
            && next.discussion(id).elementsEqual(list.discussion(id)) { a, b in
                a.id == b.id && a.inReplyTo == b.inReplyTo && a.user?.login == b.user?.login
                    && a.body.utf8.elementsEqual(b.body.utf8) && a.path.utf8.elementsEqual(b.path.utf8)
                    && a.commit == b.commit && a.line == b.line && a.side == b.side
            }
    }

    func verify(_ client: GitHubReviewClient) async throws {
        guard list.canPrepareLocalEdit, try await client.origin() == list.target.repository else {
            throw GitHubReviewError.stale
        }
        let current = try await client.feedback(list.target)
        guard matches(current), ReviewDestination.forPull(list.pull, feedback: current).pull != nil
        else { throw GitHubReviewError.stale }
    }
}

@MainActor
final class PullDecisionReview: ObservableObject {
    enum Recovery { case retry, checkout }

    enum Activity {
        case files, checkingBranch, switchingBranch

        var title: String {
            switch self {
            case .files: relatedString("localProgress")
            case .checkingBranch: pullRequestString("checkingPRBranch")
            case .switchingBranch: pullRequestString("switchingPR")
            }
        }
    }

    typealias Check = @MainActor () async -> Bool
    let discussion: PullDiscussion
    let reply: PullRequestComment
    let root: URL
    let destination: String
    private let client: GitHubReviewClient
    private let snapshot: GitSnapshot
    private let relatedRoot: URL?
    private weak var writers: WritingSessions?
    private let current: () -> Bool
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
    private var work: Task<Void, Never>?
    private var approved: (String, AssistantProject, Check)?
    @Published var selected = Set<URL>()
    @Published var answers = Set<Int>()
    @Published private(set) var scope: PullDecisionScope?
    @Published private(set) var activity: Activity?
    var loading: Bool { activity != nil }
    var canCancel: Bool { activity != .switchingBranch && panel.attachedSheet == nil }
    @Published private(set) var recovery: Recovery?
    @Published private(set) var message: String?

    init(
        discussion: PullDiscussion, reply: PullRequestComment, root: URL, relatedRoot: URL?,
        snapshot: GitSnapshot, destination: String, writers: WritingSessions?, current: @escaping () -> Bool
    ) {
        self.discussion = discussion
        self.reply = reply
        self.root = root
        self.relatedRoot = relatedRoot
        self.snapshot = snapshot
        self.destination = destination
        self.writers = writers
        self.current = current
        client = GitHubReviewClient(root: root)
        answers = [reply.id]
    }

    func present(on host: NSWindow, completed: @escaping ((String, AssistantProject, Check)?) -> Void) {
        panel.title = decisionString("title")
        // The first render shows a progress line. Measuring it as the final
        // form can clip the buttons when the document list arrives.
        panel.contentView = NSHostingView(rootView: DecisionSheet(model: self))
        panel.contentMinSize = NSSize(width: 380, height: 340)
        panel.setContentSize(
            NSSize(
                width: min(610, max(panel.contentMinSize.width, host.frame.width - 30)),
                height: min(525, max(panel.contentMinSize.height, host.frame.height - 70))))
        host.beginSheet(panel) { [weak self] response in
            guard let self else { return }
            work?.cancel()
            panel.contentView = nil
            let result = response == .OK ? approved : nil
            DispatchQueue.main.async { completed(result) }
        }
        load()
    }

    func close() {
        guard canCancel else { return }
        work?.cancel()
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    func load() {
        perform(.files) { try await self.checkFiles() }
    }

    /// Retry always starts with a read-only check. Only this explicitly
    /// named action may present the branch confirmation.
    func openReviewedVersion() {
        guard recovery == .checkout, let writers else { return }
        perform(.checkingBranch) {
            let result = try await PullBranchAction(client: self.client, writers: writers).run(
                target: self.discussion.list.target, expected: self.discussion.list.pull, panel: self.panel,
                willSwitch: { _ in self.activity = .switchingBranch })
            guard result != nil else {
                self.message = decisionString("checkoutInfo")
                return
            }
            self.activity = .files
            try await self.checkFiles()
        }
    }

    private func checkFiles() async throws {
        let next = try await PullDecisionScope.load(
            root: root, pull: discussion.list.pull, snapshot: snapshot, reply: reply, question: discussion.question,
            relatedRoot: relatedRoot)
        try Task.checkCancellation()
        guard current() else { throw GitHubReviewError.stale }
        selected = selected.isEmpty ? next.suggested : selected.intersection(next.files)
        if let primary = next.files.first { selected.insert(primary) }
        scope = next
        recovery = nil
    }

    /// Retry rereads the same pinned revision. If GitHub has moved on, only
    /// reopening the review can provide a fresh revision.
    static func recovery(for error: Error, canCheckout: Bool) -> (action: Recovery?, message: String) {
        switch error {
        case PullUpdateError.checkoutRequired:
            (canCheckout ? .checkout : .retry, decisionString("checkoutInfo"))
        case PullRequestWorkspaceError.checkoutWriter:
            (.retry, pullRequestString("checkoutWriter"))
        case let error as PullCheckoutError:
            (error == .checkoutChanged ? nil : .retry, error.localizedDescription)
        case let error as GitHubReviewError where error != .stale:
            (.retry, error.message)
        default:
            (nil, decisionString("stale"))
        }
    }

    private func invalidateReview() {
        scope = nil
        recovery = nil
        message = decisionString("stale")
    }

    private func perform(_ phase: Activity, _ action: @escaping () async throws -> Void) {
        guard !loading else { return }
        guard current() else { return invalidateReview() }
        activity = phase
        message = nil
        work = Task {
            defer {
                activity = nil
                work = nil
            }
            do {
                try Task.checkCancellation()
                try await action()
            } catch {
                guard !Task.isCancelled else { return }
                scope = nil
                guard current() else { return invalidateReview() }
                let canCheckout =
                    writers != nil && discussion.list.pull.supportsCheckout(in: discussion.list.target.repository)
                let guidance = Self.recovery(for: error, canCheckout: canCheckout)
                recovery = guidance.action
                message = guidance.message
            }
        }
    }

    func suggest() {
        guard let scope, scope.canSelect(selected), answers.contains(reply.id) else { return }
        let files = selected
        let selectedAnswers = answers
        let text = discussion.replies.filter { selectedAnswers.contains($0.id) }.map(\.body).joined(separator: "\n\n")
        let available = { [weak writers] in
            files.allSatisfy { writers?.isReserved($0) == false && writers?.existing(for: $0) == nil }
        }
        let check: Check = { [discussion, client, current] in
            do {
                guard current(), available() else { return false }
                try await discussion.verify(client)
                _ = try await scope.project(selecting: files)
                return !Task.isCancelled && current() && available()
            } catch { return false }
        }
        perform(.files) {
            guard available() else {
                self.message = decisionString("editor")
                return
            }
            let project = try await scope.project(selecting: files)
            guard !Task.isCancelled, self.current(), available(), self.selected == files,
                self.answers == selectedAnswers
            else { throw GitHubReviewError.stale }
            self.approved = (text, project, check)
            self.panel.sheetParent?.endSheet(self.panel, returnCode: .OK)
        }
    }
}

private struct DecisionSheet: View {
    @ObservedObject var model: PullDecisionReview
    @State private var filter = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    passage("question", model.discussion.question)
                    passage("decision", model.reply)
                    let others = model.discussion.replies.filter { $0.id != model.reply.id }
                    if !others.isEmpty {
                        DisclosureGroup(section("additional", included: model.answers.count - 1, total: others.count)) {
                            ForEach(others) { item in
                                Toggle(isOn: membership(item.id, in: $model.answers)) {
                                    VStack(alignment: .leading) {
                                        if let login = item.user?.login {
                                            Text(verbatim: "@" + login).foregroundStyle(.secondary)
                                        }
                                        Text(verbatim: item.body)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if let scope = model.scope {
                        Divider()
                        HStack(alignment: .firstTextBaseline) {
                            Text(decisionString("documents")).font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Text(verbatim: proposalReviewString("selected", model.selected.count))
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        rows(
                            scope.files.filter { !scope.related.contains($0) || model.selected.contains($0) }, in: scope
                        )
                        if !scope.related.isEmpty {
                            DisclosureGroup {
                                TextField(relatedString("filter"), text: $filter)
                                    .textFieldStyle(.roundedBorder)
                                let matches = scope.files.filter { file in
                                    scope.related.contains(file) && !model.selected.contains(file)
                                        && (filter.isEmpty
                                            || file.pathComponents.dropFirst(model.root.pathComponents.count).joined(
                                                separator: "/"
                                            ).localizedStandardContains(filter))
                                }
                                if matches.isEmpty { Text(discussionString("empty")).foregroundStyle(.secondary) }
                                rows(matches, in: scope)
                            } label: {
                                Text(
                                    verbatim: section(
                                        "moreFiles", included: scope.related.intersection(model.selected).count,
                                        total: scope.related.count))
                            }
                        }
                        if scope.outdated { ReviewWarning(message: decisionString("outdated")) }
                        if scope.partial { ReviewWarning(message: decisionString("partial")) }
                        if !scope.canSelect(model.selected) { ReviewWarning(message: decisionString("limit")) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3).disabled(model.loading)
            }
            if let message = model.message {
                ReviewWarning(message: message)
            }
            if model.scope != nil {
                Text(String(format: decisionString("consent"), model.destination))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let activity = model.activity { ReviewActivityLine(activity.title) }
            HStack {
                Spacer()
                let finished = !model.loading && model.scope == nil && model.recovery == nil && model.message != nil
                Button(finished ? sidebarString("Done") : decisionString("cancel")) { model.close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(!model.canCancel)
                if let scope = model.scope {
                    Button(decisionString("suggest")) { model.suggest() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command).disabled(
                            model.loading || !scope.canSelect(model.selected))
                } else if !model.loading, let recovery = model.recovery {
                    if recovery == .checkout {
                        Button(decisionString("checkout")) { model.openReviewedVersion() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button(decisionString("retry")) { model.load() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }.padding(20).frame(minWidth: 380, minHeight: 340)
    }

    private func section(_ key: String, included: Int, total: Int) -> String {
        let detail = included > 0 ? proposalReviewString("selected", included) : String(total)
        return decisionString(key) + " · " + detail
    }

    private func passage(_ key: String, _ comment: PullRequestComment) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(decisionString(key)).font(.headline)
                if let login = comment.user?.login { Text(verbatim: "@" + login).foregroundStyle(.secondary) }
            }.accessibilityElement(children: .combine)
            Text(verbatim: comment.body).textSelection(.enabled)
        }
    }

    private func rows(_ urls: [URL], in scope: PullDecisionScope) -> some View {
        ForEach(urls, id: \.self) { url in
            let primary = url == scope.files.first
            let folder = url.deletingLastPathComponent().pathComponents.dropFirst(model.root.pathComponents.count)
                .joined(separator: "/")
            let kind = primary ? "discussed" : scope.related.contains(url) ? "related" : "changed"
            let label = VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: url.lastPathComponent).fontWeight(.medium)
                Text(verbatim: decisionString(kind) + (folder.isEmpty ? "" : " · " + folder))
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if primary {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                        .accessibilityLabel(proposalReviewString("selected", 1))
                    label
                } else {
                    Toggle(isOn: membership(url, in: $model.selected)) { label }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func membership<T: Hashable>(_ value: T, in set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(value) },
            set: { enabled in
                if enabled { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
            })
    }
}
