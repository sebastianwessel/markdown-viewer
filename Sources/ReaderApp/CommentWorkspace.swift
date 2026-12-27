import AppKit
import ReaderRendering
import SwiftUI

private func collectionString(_ key: String) -> String {
    localized(key, table: "CommentCollection")
}

/// Mounted in the document area. The PR view keeps its own verified identity,
/// nested conversations and reply session. A filter never copies text between
/// the local collection and that session.
@MainActor
final class CommentWorkspace: NSView {
    enum FirstComment {
        case unavailable
        case selectPassage
        case compose(() -> Void)
    }

    /// Publish all grant-dependent actions together. A lost checkout or
    /// changed account cannot leave one button behind from the old review.
    struct Actions {
        var edit: ((CommentItem) -> Void)?
        var openPull: (() -> Void)?
        var share: (([CommentItem]) -> Void)?
        var create: ((String, [CommentItem]) -> Void)?
        var update: ((String, [CommentItem]) -> Void)?
        var draftURL: URL?
    }

    var actions: Actions {
        get { state.actions }
        set { state.actions = newValue }
    }
    var onQuestion: ((TeamQuestion) -> Void)?
    var onSuggestion: ((CommentItem) -> Void)?
    var loadQuestions: (() async throws -> [TeamQuestion])?
    var onShow: ((CommentItem) -> Void)?
    var onEditComment: ((CommentItem) -> Void)?
    var onExplore: ((CommentItem) -> Void)?
    var onAssistant: (([CommentItem]) -> Void)?
    var onChange: ((URL) -> Void)?
    var onBack: (() -> Void)?

    private let state = CommentWorkspaceState()
    var items: [CommentItem] { state.items }
    var questions: [TeamQuestion] { state.questions }
    var loadingQuestions: Bool { state.checkingFolder }
    var showingPull: Bool { state.showingPull }
    var commentOnSelection: (() -> Void)? { state.commentOnSelection }

    override init(frame: NSRect) {
        super.init(frame: frame)
        state.workspace = self
        let host = InspectorHost(rootView: CommentCollectionView(state: state))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func reload(
        root: URL?, document: URL?, grant: ProjectFolderIdentity?, firstComment: FirstComment = .unavailable
    ) {
        state.firstComment = firstComment
        state.reload(root: root, document: document, grant: grant)
    }

    func setPullView(_ view: NSView, for pull: GitHubReviewClient.Pull) {
        state.discussion = .init(pull: pull, view: view)
    }

    func showDiscussion(_ enabled: Bool) { state.showingPull = enabled }

    func detachDiscussion() { state.discussion = nil }

    func showException(_ blocked: [CommentItem], in requested: [CommentItem]? = nil, reason: String) {
        guard state.containsVisible(requested ?? blocked) else { return }
        if let requested { state.checked = Set(requested.map(\.id)) }
        state.blocked = Set(blocked.map(\.id))
        state.message = reason
    }

    func canAct(on items: [CommentItem]) -> Bool {
        state.containsVisible(items) && CommentCollection.isCurrent(items)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        let delivery = Notification.Name("GitHubReviewReceiptDidChange")
        center.removeObserver(self, name: delivery, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(refreshIfVisible), name: delivery, object: nil)
            center.addObserver(
                self, selector: #selector(refreshIfVisible),
                name: NSWindow.didBecomeKeyNotification, object: window)
        }
    }

    @objc private func refreshIfVisible() {
        if !isHiddenOrHasHiddenAncestor { state.refresh(automatically: true) }
    }
}

@MainActor
final class CommentWorkspaceState: ObservableObject {
    struct TopicEdit: Identifiable {
        let id = UUID()
        let items: [CommentItem]
        var rename = false
    }

    struct Discussion {
        let pull: GitHubReviewClient.Pull
        let view: NSView
    }

    weak var workspace: CommentWorkspace?
    @Published var dark = false
    @Published var items: [CommentItem] = []
    @Published var actions = CommentWorkspace.Actions()
    @Published var discussion: Discussion?
    @Published private var preferLocalFor: GitHubReviewClient.Pull?
    var showingPull: Bool {
        get {
            guard let discussion else { return false }
            return preferLocalFor?.matches(discussion.pull) != true
        }
        set { preferLocalFor = newValue ? nil : discussion?.pull }
    }
    @Published var questions = [TeamQuestion]()
    @Published var questionError = false
    @Published var checkingFolder = false
    @Published var receipts = [CommentItem.ID: GitHubReviewReceipt]()
    @Published var loading = false
    private var questionTask: Task<Void, Never>?
    var hasItems: Bool { !items.isEmpty || !questions.isEmpty }
    var firstComment = CommentWorkspace.FirstComment.unavailable
    private var canStartComment: Bool {
        document != nil && !showingPull && !hasItems && !done && query.isEmpty
            && !loading && !checkingFolder && message == nil && !questionError && scope.current
    }
    var commentOnSelection: (() -> Void)? {
        guard case .compose(let compose) = firstComment, canStartComment else { return nil }
        return { [weak self] in
            guard self?.canStartComment == true else { return }
            compose()
        }
    }
    var hasCompletedItems: Bool {
        items.contains { $0.note.resolved } || questions.contains { $0.resolved && !$0.needsCheck }
    }
    var matchingQuestions: [TeamQuestion] {
        TeamQuestions.matching(query, in: questions).filter { ($0.resolved && !$0.needsCheck) == done }
    }

    @Published var blocked = Set<CommentItem.ID>()
    @Published var message: String?
    @Published var done = false {
        didSet { if done != oldValue { clearSelection() } }
    }
    @Published var query = "" {
        didSet { if query != oldValue { clearSelection() } }
    }
    @Published var checked = Set<CommentItem.ID>() {
        didSet { if oldValue != checked { clearException() } }
    }
    @Published var byTopic = true
    @Published var topicEdit: TopicEdit?
    private var scope = CommentCollection.Scope.file(nil)
    private(set) var document: URL?
    private var task: Task<[CommentItem], Error>?

    deinit {
        task?.cancel()
        questionTask?.cancel()
    }

    private func clearSelection() {
        checked.removeAll()
        // A single deferred suggestion can fail without a checked row.
        clearException()
    }

    private func clearException() {
        guard !blocked.isEmpty else { return }
        blocked.removeAll()
        message = nil
    }

    func reload(root: URL?, document: URL?, grant: ProjectFolderIdentity?) {
        let next = root.map { CommentCollection.Scope.folder($0, grant) } ?? .file(document)
        if scope != next {
            questions = []
            receipts = [:]
            items = []
            done = false
            query = ""
            checked = []
            byTopic = true
            topicEdit = nil
            discussion = nil
            preferLocalFor = nil
        }
        scope = next
        self.document = document
        refresh()
    }

    /// An automatic refresh keeps an explained exception while its comments are unchanged.
    func refresh(notice: String? = nil, automatically: Bool = false) {
        task?.cancel()
        questionTask?.cancel()
        checkingFolder = false
        questionError = false
        if let load = workspace?.loadQuestions, case .folder = scope {
            checkingFolder = true
            questionTask = Task { [weak self] in
                let result = try? await load()
                guard let self, !Task.isCancelled else { return }
                self.checkingFolder = false
                self.questionError = result == nil || !self.scope.current
                self.questions = self.questionError ? [] : result ?? []
            }
        } else {
            questions = []
        }
        if !automatically || blocked.isEmpty {
            blocked.removeAll()
            message = notice
        }
        loading = true
        let next = Task.detached(priority: .userInitiated) { [scope] in try scope.load() }
        task = next
        Task { [weak self] in
            let result = await next.result
            // The read may have finished before a newer scope took over
            // while this callback was still waiting for the main actor.
            guard let self, task == next else { return }
            defer { loading = false }
            task = nil
            switch result {
            case .success(let loaded) where scope.current:
                if case .folder(let root, _) = scope {
                    receipts = Dictionary(
                        uniqueKeysWithValues: loaded.compactMap { item in
                            GitHubReviewReceipt.latest(for: item, root: root).map { (item.id, $0) }
                        })
                }
                if loaded != items {
                    let before = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.note) })
                    checked.formIntersection(loaded.compactMap { before[$0.id] == $0.note ? $0.id : nil })
                    let unchanged = Set(loaded.filter { before[$0.id] == $0.note }.map(\.id))
                    if !blocked.isSubset(of: unchanged) { clearException() }
                    items = loaded
                }
            default:
                blocked.removeAll()
                items = []
                checked.removeAll()
                topicEdit = nil
                message = collectionString("unavailable")
            }
        }
    }

    func containsVisible(_ selection: [CommentItem]) -> Bool {
        guard !showingPull, scope.current, !selection.isEmpty else { return false }
        let current = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        return selection.allSatisfy { current[$0.id] == $0 }
    }

    func canDiscuss(_ selection: [CommentItem]) -> Bool {
        !selection.isEmpty
            && selection.allSatisfy {
                !$0.isReference && !$0.note.resolved && $0.note.source != nil && !blocked.contains($0.id)
            }
    }

    @discardableResult
    func setChecked(_ value: Bool, for selection: [CommentItem]) -> Bool {
        guard !done, !selection.contains(where: \.isReference), containsVisible(selection) else { return false }
        let ids = selection.map(\.id)
        if value { checked.formUnion(ids) } else { checked.subtract(ids) }
        return true
    }

    var visible: [CommentItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            item.note.resolved == done
                && (term.isEmpty
                    || [item.note.comment, item.note.anchor.quote, item.path, item.topic].contains {
                        $0.localizedStandardContains(term)
                    })
        }
    }

    func organize(_ edit: TopicEdit, topic: String?) {
        guard topicEdit?.id == edit.id else { return }
        topicEdit = nil
        guard containsVisible(edit.items) else {
            refresh(notice: commentTopicString("failed"))
            return
        }
        var notice: String?
        do {
            try CommentCollection.setTopic(topic, for: edit.items)
        } catch {
            notice = commentTopicString("failed")
        }
        for url in Set(edit.items.map(\.url)) { workspace?.onChange?(url) }
        refresh(notice: notice)
    }

    func toggle(_ item: CommentItem) {
        guard containsVisible([item]) else { return refresh(notice: collectionString("updateFailed")) }
        do {
            try CommentCollection.toggleResolution(item)
            workspace?.onChange?(item.url)
            refresh()
        } catch {
            refresh(notice: collectionString("updateFailed"))
        }
    }
}

/// The row last pointed at or focused. Only the row actions observe it, so
/// moving the pointer does not evaluate the whole list again.
@MainActor
private final class ActiveCommentRow: ObservableObject {
    @Published var id: CommentItem.ID?
}

private struct ActiveCommentActions<Content: View>: View {
    @ObservedObject var row: ActiveCommentRow
    let id: CommentItem.ID
    /// Set for the first row, which stands in when the active one is filtered out.
    let visible: Set<CommentItem.ID>?
    @ViewBuilder let content: Content

    var body: some View {
        if row.id == id || visible.map({ rows in row.id.map { !rows.contains($0) } ?? true }) == true { content }
    }
}

private struct CommentCollectionView: InspectorAppearance {
    @ObservedObject var state: CommentWorkspaceState
    @State private var activeRow = ActiveCommentRow()
    @FocusState private var focusedRow: CommentItem.ID?
    private var workspace: CommentWorkspace? { state.workspace }

    func setDark(_ dark: Bool) {
        if state.dark != dark { state.dark = dark }
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.hasItems || state.checkingFolder || state.questionError || state.message != nil || state.loading
                || state.discussion != nil
                || state.actions.openPull != nil
            {
                header
            }
            if let discussion = state.discussion, state.showingPull {
                MountedDiscussion(view: discussion.view).id(ObjectIdentifier(discussion.view))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                local
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $state.topicEdit) { edit in
            CommentTopicEditor(edit: edit, choices: state.items.map(\.topic)) { topic in
                state.organize(edit, topic: topic)
            }
        }
        .environment(\.colorScheme, state.dark ? .dark : .light)
        // Keep actions mounted when Tab moves from the row to one of its buttons.
        .onChange(of: focusedRow) { _, id in if let id { activeRow.id = id } }
        .onExitCommand {
            guard !state.showingPull, state.topicEdit == nil else { return }
            if !state.query.isEmpty { state.query = "" } else { workspace?.onBack?() }
        }
    }

    private var header: some View {
        HStack(spacing: ReaderChrome.gap) {
            if let discussion = state.discussion {
                Picker(collectionString("comments"), selection: $state.showingPull) {
                    Text(assistantString("On This Mac")).tag(false)
                    Text(verbatim: "#\(discussion.pull.number)").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .id(ObjectIdentifier(discussion.view))
            } else {
                Text(state.questions.isEmpty ? assistantString("On This Mac") : collectionString("comments"))
                    .font(.headline).layoutPriority(1).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: ReaderChrome.inset)
            if !state.showingPull {
                if state.discussion == nil, let open = state.actions.openPull {
                    let title = PullRequestWorkspace.Action.comments.title
                    ViewThatFits(in: .horizontal) {
                        Button(title, action: open).fixedSize()
                        Button(title, systemImage: "bubble.left.and.bubble.right", action: open)
                            .labelStyle(.iconOnly).help(title)
                    }
                }
                if state.hasItems && (state.done || state.hasCompletedItems) {
                    let status = Picker(collectionString("status"), selection: $state.done) {
                        Text(collectionString("open")).tag(false)
                        Text(sidebarString("Done")).tag(true)
                    }
                    .labelsHidden()
                    ViewThatFits(in: .horizontal) {
                        status.pickerStyle(.segmented).fixedSize()
                        status.pickerStyle(.menu).fixedSize()
                    }
                }
                if state.loading || state.checkingFolder {
                    ProgressView().controlSize(.small)
                        .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                        .accessibilityLabel(collectionString("comments"))
                } else {
                    ReviewIconButton(title: pullRequestString("refresh"), symbol: "arrow.clockwise") {
                        state.refresh()
                    }.foregroundStyle(.secondary)
                }
            }
        }
        .padding(ReaderChrome.inset)
    }

    @ViewBuilder private var local: some View {
        let sections =
            state.byTopic ? CommentCollection.topicSections(state.visible) : CommentCollection.sections(state.visible)
        let visible = sections.flatMap(\.items)
        let ids = Set(visible.map(\.id))
        let first = visible.first?.id
        if let message = state.message {
            let available = visible.filter { state.checked.contains($0.id) && !state.blocked.contains($0.id) }
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                ReviewWarning(message: message)
                if state.canDiscuss(available), !state.blocked.isDisjoint(with: state.checked),
                    let ask = workspace?.onAssistant
                {
                    Button(flowString("remaining", available.count), systemImage: "sparkles") {
                        state.checked = Set(available.map(\.id))
                        ask(available)
                    }
                }
            }.padding(.horizontal, ReaderChrome.inset).padding(.bottom, ReaderChrome.gap)
        }
        if state.hasItems {
            // A single topic already has a checkbox that selects every comment.
            let hasTopicSelector = sections.count == 1 && sections.first?.topic != nil
            ViewThatFits(in: .horizontal) {
                HStack {
                    search
                    selection(visible, offerSelectAll: !hasTopicSelector)
                }
                VStack(alignment: .leading) {
                    search
                    selection(visible, offerSelectAll: !hasTopicSelector)
                }
            }
            .padding(.horizontal, ReaderChrome.inset).padding(.bottom, ReaderChrome.gap)
        }
        if state.questionError {
            Label(flowString("unavailable"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary).padding(.horizontal)
        }
        let questions = state.matchingQuestions
        if visible.isEmpty && questions.isEmpty {
            if state.loading || state.checkingFolder || state.message != nil || state.questionError {
                Spacer()
            } else if state.hasItems || !state.query.isEmpty || state.done {
                ContentUnavailableView {
                    Label(collectionString("noMatch"), systemImage: "text.bubble")
                } actions: {
                    if !state.query.isEmpty || !state.hasItems {
                        Button(localized("Show All")) {
                            state.query = ""
                            if !state.hasItems { state.done = false }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(collectionString("empty"), systemImage: "bubble.left.and.text.bubble.right")
                } description: {
                    if state.document == nil {
                        Text(notesUIString("Open a document in Files to start commenting."))
                    } else if case .selectPassage = state.firstComment {
                        Text(notesUIString("Select text and choose Comment or press ⇧⌘M."))
                    }
                } actions: {
                    if let comment = workspace?.commentOnSelection {
                        Button(collectionString("commentSelection"), action: comment)
                            .keyboardShortcut("m", modifiers: [.command, .shift])
                    } else if let back = workspace?.onBack {
                        Button(collectionString("back"), action: back)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            List {
                if !questions.isEmpty, let open = workspace?.onQuestion {
                    Section(maintenanceString("folderQuestions")) {
                        ForEach(questions) { question in TeamQuestionRow(item: question) { open(question) } }
                    }
                }
                if !questions.isEmpty && !sections.isEmpty {
                    Text(flowString("private")).font(.headline).foregroundStyle(.secondary).accessibilityAddTraits(
                        .isHeader)
                }
                ForEach(sections) { group in
                    if let topic = group.topic, group.items.count == 1, let item = group.items.first,
                        item.note.topic == nil && item.note.acceptedSuggestion == nil
                    {
                        // A single question already supplies its own subject.
                        row(item, linked: true, visible: first == item.id ? ids : nil, singleTopic: topic)
                    } else {
                        let rows = ForEach(group.items) { item in
                            row(item, linked: group.path == nil, visible: first == item.id ? ids : nil)
                        }
                        if let topic = group.topic {
                            // macOS pins section headers at a single line. Use a
                            // self-sizing row so a second line of actions fits.
                            topicHeader(topic, items: group.items)
                                .padding(.vertical, ReaderChrome.gap)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            rows
                        } else {
                            Section {
                                rows
                            } header: {
                                Text(verbatim: group.path ?? workspaceString("Linked requests"))
                                    .lineLimit(1).truncationMode(.middle).help(group.path ?? "")
                            }
                        }
                    }
                }
            }.listStyle(.plain)
        }
    }

    private var search: some View {
        HStack {
            if !state.items.isEmpty {
                Picker(commentTopicString("group"), selection: $state.byTopic) {
                    Text(commentTopicString("byTopic")).tag(true)
                    Text(commentTopicString("byFile")).tag(false)
                }.labelsHidden().fixedSize()
            }
            TextField(commentTopicString("find"), text: $state.query, prompt: Text(localized("Find…")))
                .help(commentTopicString("find"))
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140)
        }
    }

    private func topicHeader(_ topic: String, items: [CommentItem]) -> some View {
        let comments = items.filter { !$0.isReference && !$0.note.resolved }
        let selected = comments.filter { state.checked.contains($0.id) }.count
        let actions = commentTopicString("actions") + " · " + topic
        let offerReview =
            state.checked.isEmpty && (state.actions.create != nil || state.actions.update != nil)
            && items.contains { $0.note.acceptedSuggestion != nil }
        let ask =
            state.checked.isEmpty && comments.count > 1 && state.canDiscuss(comments) ? workspace?.onAssistant : nil
        let heading = HStack(spacing: ReaderChrome.gap) {
            if comments.count > 1 {
                let title = commentTopicString(selected == comments.count ? "deselect" : "select") + " · " + topic
                // One binding per distinct value gives the native checkbox
                // its mixed state without updating the collection per row.
                let choices = Set(comments.map { state.checked.contains($0.id) }).map { checked in
                    Binding(get: { checked }, set: { state.setChecked($0, for: comments) })
                }
                Toggle(sources: choices, isOn: \.self) { Text(verbatim: title) }
                    .toggleStyle(.checkbox).labelsHidden().help(title)
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
            }
            Text(verbatim: topic).font(.headline).help(topic).accessibilityAddTraits(.isHeader)
            if selected > 0 {
                Text(verbatim: String(format: localized("changes.position"), selected, comments.count))
                    .foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    .accessibilityLabel(String(format: pullUpdateString("selected"), selected, comments.count))
            } else if items.count > 1 {
                Text(verbatim: String(items.count)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
        }
        let commands = Group {
            if offerReview { topicReview(topic, items: items, inline: true) }
            if let ask {
                let label = commentTopicString("ask")
                Button(label, systemImage: "sparkles") { ask(comments) }
                    .accessibilityLabel(label + " · " + topic)
                    .help(label + " · " + topic)
            }
        }.buttonStyle(.bordered)
        let commandRow = HStack(spacing: ReaderChrome.gap) { commands }.fixedSize()
        let more = Menu {
            Button(commentTopicString("rename")) {
                state.topicEdit = .init(items: items, rename: true)
            }
            if !offerReview { topicReview(topic, items: items, inline: false) }
        } label: {
            CommentMenuLabel(title: actions)
        }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().reviewHover().help(actions)
            .accessibilityLabel(actions)
        return ViewThatFits(in: .horizontal) {
            HStack {
                heading.fixedSize()
                Spacer(minLength: ReaderChrome.inset)
                if offerReview || ask != nil { commandRow }
                more
            }
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                HStack {
                    heading.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    more
                }
                if offerReview || ask != nil {
                    // A symbol alone cannot distinguish asking about the whole
                    // topic from asking about an individual comment below.
                    ViewThatFits(in: .horizontal) {
                        commandRow
                        commandRow.labelStyle(.titleOnly)
                        VStack(alignment: .leading, spacing: ReaderChrome.gap) { commands }
                    }
                }
            }
        }
    }

    @ViewBuilder private func topicReview(_ topic: String, items: [CommentItem], inline: Bool) -> some View {
        if state.actions.create != nil || state.actions.update != nil {
            let draft = items.first(where: { $0.url == state.actions.draftURL })
            let title = draft != nil ? pullUpdateString("review") : commitTopicString("review")
            let label = inline && draft == nil ? workspaceString("Review") : title
            let hint = draft.map { String(format: workspaceAction("saveFirst"), $0.path) }
            if let create = state.actions.create, let update = state.actions.update {
                Menu(label) {
                    Button(draft == nil ? commitTopicString("new") : workspaceAction("saveCreate")) {
                        create(topic, items)
                    }
                    Button(draft == nil ? commitTopicString("update") : workspaceAction("saveUpdate")) {
                        update(topic, items)
                    }
                }
                .accessibilityLabel(title + " · " + topic).accessibilityHint(hint ?? "").help(hint ?? title)
            } else if let review = state.actions.create ?? state.actions.update {
                Button(label) { review(topic, items) }
                    .accessibilityLabel(title + " · " + topic).accessibilityHint(hint ?? "").help(hint ?? title)
            }
        }
    }

    @ViewBuilder private func selection(_ items: [CommentItem], offerSelectAll: Bool) -> some View {
        let selectable = items.filter { !$0.isReference }
        let selected = selectable.filter { state.checked.contains($0.id) }
        let showAll = offerSelectAll && selectable.count > 1
        if (showAll || !selected.isEmpty) && !state.done {
            let controls = groupActions(items: selectable, selected: selected, showAll: showAll)
            ViewThatFits(in: .horizontal) {
                controls.labelStyle(.titleOnly).fixedSize()
                controls.labelStyle(.iconOnly).fixedSize()
            }
        }
    }

    private func groupActions(items: [CommentItem], selected: [CommentItem], showAll: Bool) -> some View {
        let allTitle = selected.count == items.count ? workspaceString("Deselect All") : workspaceString("Select All")
        return HStack {
            if showAll {
                Button(allTitle, systemImage: selected.count == items.count ? "square" : "checkmark.square") {
                    state.setChecked(selected.count != items.count, for: items)
                }.help(allTitle)
            }
            if !selected.isEmpty {
                Text(String(format: collectionString("selected"), selected.count))
                    .font(.callout).foregroundStyle(.secondary)
                Button(commentTopicString("assign"), systemImage: "tag") {
                    state.topicEdit = .init(items: selected)
                }.help(commentTopicString("assign"))
                if let ask = workspace?.onAssistant, state.canDiscuss(selected) {
                    Button(assistantString("Ask Assistant"), systemImage: "sparkles") {
                        ask(selected)
                    }.help(assistantString("Ask Assistant"))
                }
                if let review = state.actions.share {
                    let title = workspaceAction("share")
                    Button(title, systemImage: "square.and.pencil") { review(selected) }.help(title)
                }
            }
        }
    }

    private func row(
        _ item: CommentItem, linked: Bool, visible: Set<CommentItem.ID>?, singleTopic: String? = nil
    ) -> some View {
        let note = item.note
        let title = item.isReference ? collectionString("reference") : note.comment
        return HStack(alignment: .top, spacing: ReaderChrome.gap) {
            if !state.done && !item.isReference {
                Toggle(
                    title,
                    isOn: Binding(
                        get: { state.checked.contains(item.id) },
                        set: { state.setChecked($0, for: [item]) }
                    )
                ).toggleStyle(.checkbox).labelsHidden()
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
            }
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                Text(verbatim: title).font(.body.weight(.medium)).textSelection(.enabled)
                    .frame(minHeight: ReaderChrome.actionSize, alignment: .leading)
                if state.blocked.contains(item.id) {
                    ReviewWarning(message: flowString("check"))
                }
                source(item, linked: linked)
                if !note.anchor.quote.isEmpty {
                    Text(verbatim: note.anchor.quote).lineLimit(3).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let accepted = note.acceptedSuggestion, accepted.adjusted {
                    Label {
                        Text(verbatim: accepted.after).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "text.quote").foregroundStyle(Color.secondary)
                    }.accessibilityLabel(commentTopicString("adjusted") + " · " + accepted.after)
                }
                if let receipt = state.receipts[item.id] {
                    Link(destination: receipt.url) {
                        Label(receipt.title, systemImage: receipt.state == .sent ? "checkmark.circle" : "clock")
                    }.font(.callout)
                }
                HStack(spacing: ReaderChrome.gap) {
                    if state.checked.isEmpty {
                        ActiveCommentActions(row: activeRow, id: item.id, visible: visible) {
                            ViewThatFits(in: .horizontal) {
                                actions(item).fixedSize()
                                actions(item, compact: true).fixedSize()
                                actions(item).labelStyle(.iconOnly).fixedSize()
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    menu(item, singleTopic: singleTopic)
                }
            }
        }
        .padding(.vertical, ReaderChrome.gap)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .contentShape(Rectangle())
        .onHover { if $0, activeRow.id != item.id { activeRow.id = item.id } }
        .focusable()
        .focused($focusedRow, equals: item.id)
        .onKeyPress(.space, phases: .down) { key in
            guard focusedRow == item.id, key.modifiers.isEmpty else { return .ignored }
            return state.setChecked(!state.checked.contains(item.id), for: [item]) ? .handled : .ignored
        }
        .onKeyPress(.return, phases: .down) { key in
            guard focusedRow == item.id, key.modifiers.isEmpty, let show = workspace?.onShow else { return .ignored }
            show(item)
            return .handled
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func source(_ item: CommentItem, linked: Bool) -> some View {
        let context = metadata(item, linked: linked)
        let label = Text(verbatim: context).font(.callout).foregroundStyle(.secondary)
            .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
        if let show = workspace?.onShow {
            let action = notesUIString("Show in Document")
            Button {
                show(item)
            } label: {
                HStack(spacing: ReaderChrome.gap) {
                    Image(systemName: "doc.text").foregroundStyle(.tint)
                    label
                    Image(systemName: "arrow.up.forward").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).reviewHover()
            .help(action + " · " + context).accessibilityLabel(action + " · " + context)
        } else {
            label.help(context)
        }
    }

    private func metadata(_ item: CommentItem, linked: Bool) -> String {
        let note = item.note
        let author: String?
        switch note.author {
        case .local: author = assistantString("You")
        case .assistant: author = assistantString("Assistant")
        case .imported: author = collectionString("imported")
        case nil: author = nil
        }
        let source = note.source
        let heading = source?.heading
        // Explicit topics always have a section header. Unnamed singletons
        // rely on the source line for their heading.
        let repeated = state.byTopic && note.topic != nil && note.topic == heading
        let document = note.isDocument ? reviewString("Whole document") : (repeated ? nil : heading)
        let revision = source?.commit.map { String($0.prefix(8)) }
        let subject = state.byTopic ? nil : note.topic
        let decision = note.acceptedSuggestion.map { commentTopicString($0.adjusted ? "adjusted" : "accepted") }
        let kind = note.intent == .note ? nil : note.intent.reviewTitle
        return [author, kind, linked || document == nil ? item.path : nil, subject, document, revision, decision]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func actions(_ item: CommentItem, compact: Bool = false) -> some View {
        HStack(spacing: ReaderChrome.gap) {
            rowCommands(item, compact: compact)
        }.buttonStyle(.bordered)
    }

    @ViewBuilder private func rowCommands(_ item: CommentItem, compact: Bool = false) -> some View {
        if item.note.evidenceID != nil, !item.note.resolved, item.note.acceptedSuggestion == nil,
            let review = workspace?.onSuggestion
        {
            Button(flowString("review"), systemImage: "doc.text.magnifyingglass") { review(item) }
                .tint(.accentColor).help(flowString("review"))
        } else if let explore = workspace?.onExplore, !item.note.isDocument && state.checked.isEmpty {
            Button(passageString("related"), systemImage: "safari") {
                explore(item)
            }.help(passageString("related"))
        }
        if compact {
            secondaryCommands(item).labelStyle(.iconOnly)
        } else {
            secondaryCommands(item)
        }
    }

    @ViewBuilder private func secondaryCommands(_ item: CommentItem) -> some View {
        if item.isReference, let edit = workspace?.onEditComment {
            Button(reviewString("Add Comment"), systemImage: "bubble.left") { edit(item) }
                .help(reviewString("Add Comment"))
        } else if let ask = workspace?.onAssistant, state.checked.isEmpty, item.note.evidenceID == nil,
            state.canDiscuss([item])
        {
            Button(assistantString("Ask Assistant"), systemImage: "sparkles") {
                ask([item])
            }.tint(.accentColor).help(assistantString("Ask Assistant"))
        }
        if !item.note.resolved, !item.isReference, state.receipts[item.id] == nil, let review = state.actions.share {
            let title = workspaceAction("share")
            Button(title, systemImage: "square.and.pencil") { review([item]) }.help(title)
        }
    }

    private func menu(_ item: CommentItem, singleTopic: String?) -> some View {
        Menu {
            rowCommands(item)
            Divider()
            if let edit = state.actions.edit, item.note.source?.side != "previous" {
                Button(collectionString("edit")) { edit(item) }
            }
            if !item.isReference, let edit = workspace?.onEditComment {
                Button(reviewString("Edit Comment…")) {
                    edit(item)
                }
            }
            Button(commentTopicString("assign")) { state.topicEdit = .init(items: [item]) }
            if let singleTopic { topicReview(singleTopic, items: [item], inline: false) }
            Divider()
            Button(state.done ? reviewString("Reopen") : collectionString("finish")) { state.toggle(item) }
        } label: {
            CommentMenuLabel(title: collectionString("more"))
        }.menuIndicator(.hidden).menuStyle(.borderlessButton)
            .fixedSize().reviewHover().help(collectionString("more"))
            .accessibilityLabel(
                collectionString("more") + " · " + item.path + " · "
                    + (item.isReference ? item.note.anchor.quote : item.note.comment))
    }
}

private struct CommentMenuLabel: View {
    let title: String

    var body: some View {
        Label(title, systemImage: "ellipsis").labelStyle(.iconOnly).font(.body.weight(.medium))
            .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
            .contentShape(Rectangle())
    }
}

private struct CommentTopicEditor: View {
    let edit: CommentWorkspaceState.TopicEdit
    let choices: [String]
    let save: (String?) -> Void
    @State private var name: String
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(edit: CommentWorkspaceState.TopicEdit, choices: [String], save: @escaping (String?) -> Void) {
        self.edit = edit
        self.choices = Set(choices).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.save = save
        let names = Set(edit.items.map(\.topic))
        _name = State(initialValue: names.count == 1 ? names.first ?? "" : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.inset) {
            Text(commentTopicString(edit.rename ? "rename" : "assign")).font(.headline)
            Text(String(format: collectionString("selected"), edit.items.count))
                .foregroundStyle(.secondary)
            HStack {
                TextField(commentTopicString("name"), text: $name)
                    .textFieldStyle(.roundedBorder).focused($focused)
                Menu {
                    ForEach(choices, id: \.self) { choice in
                        Button(choice) { name = choice }
                    }
                } label: {
                    Label(commentTopicString("existing"), systemImage: "tag")
                }.labelStyle(.iconOnly).fixedSize().help(commentTopicString("existing"))
            }
            HStack {
                if edit.items.contains(where: { $0.note.topic != nil }) {
                    Button(commentTopicString("automatic")) { save(nil) }
                }
                Spacer()
                Button(reviewString("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(reviewString("Save")) { save(name) }
                    .keyboardShortcut(.defaultAction).disabled(CommentItem.topicName(name) == nil)
            }
        }
        .padding(20).frame(minWidth: 350)
        .onAppear { focused = true }
    }
}

private struct MountedDiscussion: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
