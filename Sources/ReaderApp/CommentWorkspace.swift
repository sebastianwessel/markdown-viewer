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

    func reload(root: URL?, document: URL?, grant: ProjectFolderIdentity?) {
        state.reload(root: root, document: document, grant: grant)
    }

    func setPullView(_ view: NSView, for pull: GitHubReviewClient.Pull) {
        state.discussion = .init(pull: pull, view: view)
    }

    func showDiscussion(_ enabled: Bool) { state.showingPull = enabled }

    func detachDiscussion() { state.discussion = nil }

    func showException(_ blocked: [CommentItem], in requested: [CommentItem]? = nil, reason: String) {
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
        if !isHiddenOrHasHiddenAncestor { state.refresh() }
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
    var matchingQuestions: [TeamQuestion] {
        TeamQuestions.matching(query, in: questions).filter { ($0.resolved && !$0.needsCheck) == done }
    }

    @Published var blocked = Set<CommentItem.ID>()
    @Published var message: String?
    @Published var done = false {
        didSet { if done != oldValue { checked.removeAll() } }
    }
    @Published var query = "" {
        didSet { if query != oldValue { checked.removeAll() } }
    }
    @Published var checked = Set<CommentItem.ID>() {
        didSet {
            if oldValue != checked && !blocked.isEmpty {
                blocked.removeAll()
                message = nil
            }
        }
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
            preferLocalFor = nil
        }
        scope = next
        self.document = document
        refresh()
    }

    func refresh(notice: String? = nil) {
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
        blocked.removeAll()
        message = notice
        loading = true
        let next = Task.detached(priority: .userInitiated) { [scope] in try scope.load() }
        task = next
        Task { [weak self] in
            let result = await next.result
            guard let self, !next.isCancelled else { return }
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
                    items = loaded
                }
            default:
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

private struct CommentCollectionView: InspectorAppearance {
    @ObservedObject var state: CommentWorkspaceState
    @State private var hoveredRow: CommentItem.ID?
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
                Text(state.questions.isEmpty ? assistantString("On This Mac") : collectionString("comments")).font(
                    .headline)
                if let open = state.actions.openPull {
                    let title = PullRequestWorkspace.Action.comments.title
                    ViewThatFits(in: .horizontal) {
                        Button(title, action: open).fixedSize()
                        Button(title, systemImage: "bubble.left.and.bubble.right", action: open)
                            .labelStyle(.iconOnly).help(title)
                    }
                }
            }
            Spacer(minLength: 0)
            if !state.showingPull {
                if state.hasItems {
                    Picker(collectionString("status"), selection: $state.done) {
                        Text(collectionString("open")).tag(false)
                        Text(sidebarString("Done")).tag(true)
                    }
                    .labelsHidden().fixedSize()
                }
                if state.loading || state.checkingFolder {
                    ProgressView().controlSize(.small)
                } else {
                    Button(pullRequestString("refresh"), systemImage: "arrow.clockwise") { state.refresh() }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help(pullRequestString("refresh"))
                }
            }
        }
        .padding(ReaderChrome.inset)
    }

    @ViewBuilder private var local: some View {
        let sections =
            state.byTopic ? CommentCollection.topicSections(state.visible) : CommentCollection.sections(state.visible)
        let visible = sections.flatMap(\.items)
        let active = hoveredRow ?? focusedRow ?? visible.first?.id
        if let message = state.message {
            Text(verbatim: message).foregroundStyle(.secondary).padding(.horizontal)
            let available = visible.filter { state.checked.contains($0.id) && !state.blocked.contains($0.id) }
            if !available.isEmpty, !state.blocked.isDisjoint(with: state.checked), let ask = workspace?.onAssistant {
                Button(flowString("remaining", available.count)) {
                    state.checked = Set(available.map(\.id))
                    state.blocked = []
                    state.message = nil
                    ask(available)
                }
            }
        }
        if state.hasItems {
            ViewThatFits(in: .horizontal) {
                HStack {
                    search
                    selection(visible)
                }
                VStack(alignment: .leading) {
                    search
                    selection(visible)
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
            } else if state.hasItems {
                ContentUnavailableView(collectionString("noMatch"), systemImage: "text.bubble")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(collectionString("empty"), systemImage: "bubble.left.and.text.bubble.right")
                } description: {
                    if state.document == nil {
                        Text(notesUIString("Open a document in Files to start commenting."))
                    } else {
                        Text(notesUIString("Select text and choose Comment or press ⇧⌘M."))
                    }
                } actions: {
                    if let back = workspace?.onBack { Button(collectionString("back"), action: back) }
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
                        row(item, linked: true, active: active == item.id, singleTopic: topic)
                    } else {
                        Section {
                            ForEach(group.items) { item in
                                row(item, linked: group.path == nil, active: active == item.id)
                            }
                        } header: {
                            if let topic = group.topic {
                                topicHeader(topic, items: group.items)
                            } else {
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
            TextField(commentTopicString("find"), text: $state.query)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140)
        }
    }

    private func topicHeader(_ topic: String, items: [CommentItem]) -> some View {
        let comments = items.filter { !$0.isReference && !$0.note.resolved }
        let ids = Set(comments.map(\.id))
        let selected = ids.isSubset(of: state.checked)
        let title = selected ? commentTopicString("deselect") : commentTopicString("select")
        let actions = commentTopicString("actions") + " · " + topic
        let accepted = items.contains { $0.note.acceptedSuggestion != nil }
        return HStack {
            if ids.count > 1 {
                let mixed = !state.checked.isDisjoint(with: ids) && !selected
                Button(
                    title, systemImage: selected ? "checkmark.square.fill" : (mixed ? "minus.square.fill" : "square")
                ) {
                    if selected { state.checked.subtract(ids) } else { state.checked.formUnion(ids) }
                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    .accessibilityLabel(title + " · " + topic).help(title)
            }
            Text(verbatim: topic).font(.headline).lineLimit(1).help(topic).accessibilityAddTraits(.isHeader)
            if items.count > 1 {
                Text(verbatim: String(items.count)).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: ReaderChrome.gap)
            if accepted {
                topicReview(topic, items: items, inline: true)
                    .controlSize(.small).fixedSize().buttonStyle(.bordered)
            }
            if let ask = workspace?.onAssistant, state.checked.isEmpty, comments.count > 1,
                comments.allSatisfy({ $0.note.source != nil })
            {
                let askButton = Button(assistantString("Ask Assistant"), systemImage: "sparkles") { ask(comments) }
                ViewThatFits(in: .horizontal) {
                    askButton.fixedSize()
                    askButton.labelStyle(.iconOnly).fixedSize()
                }
                .buttonStyle(.bordered).controlSize(.small)
                .accessibilityLabel(assistantString("Ask Assistant") + " · " + topic)
                .help(assistantString("Ask Assistant") + " · " + topic)
            }
            Menu {
                Button(commentTopicString("rename")) {
                    state.topicEdit = .init(items: items, rename: true)
                }
                if !accepted { topicReview(topic, items: items, inline: false) }
            } label: {
                CommentMenuLabel(title: actions)
            }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().help(actions)
        }
    }

    @ViewBuilder private func topicReview(_ topic: String, items: [CommentItem], inline: Bool) -> some View {
        if state.actions.create != nil || state.actions.update != nil {
            let saves = items.contains(where: { $0.url == state.actions.draftURL })
            let title = saves ? pullUpdateString("review") : commitTopicString("review")
            let label = inline && !saves ? workspaceString("Review") : title
            if let create = state.actions.create, let update = state.actions.update {
                Menu(label) {
                    Button(localized("new", table: "CommitTopics")) { create(topic, items) }
                    Button(localized("update", table: "CommitTopics")) { update(topic, items) }
                }
                .accessibilityLabel(title + " · " + topic).help(title)
            } else if let review = state.actions.create ?? state.actions.update {
                Button(label) { review(topic, items) }
                    .accessibilityLabel(title + " · " + topic).help(title)
            }
        }
    }

    @ViewBuilder private func selection(_ items: [CommentItem]) -> some View {
        let selectable = items.filter { !$0.isReference }
        let selected = selectable.filter { state.checked.contains($0.id) }
        if !selectable.isEmpty && !state.done {
            ViewThatFits(in: .horizontal) {
                groupActions(items: selectable, selected: selected).labelStyle(.titleOnly).fixedSize()
                groupActions(items: selectable, selected: selected).labelStyle(.iconOnly).fixedSize()
            }
        }
    }

    private func groupActions(items: [CommentItem], selected: [CommentItem]) -> some View {
        let allTitle = selected.count == items.count ? workspaceString("Deselect All") : workspaceString("Select All")
        return HStack {
            Button(allTitle, systemImage: selected.count == items.count ? "square" : "checkmark.square") {
                state.checked = selected.count == items.count ? [] : Set(items.map(\.id))
            }.help(allTitle)
            if !selected.isEmpty {
                Text(String(format: collectionString("selected"), selected.count))
                    .font(.callout).foregroundStyle(.secondary)
                Button(commentTopicString("assign"), systemImage: "tag") {
                    state.topicEdit = .init(items: selected)
                }.help(commentTopicString("assign"))
                if let ask = workspace?.onAssistant, selected.allSatisfy({ $0.note.source != nil }) {
                    Button(assistantString("Ask Assistant"), systemImage: "sparkles") {
                        ask(selected)
                    }.help(assistantString("Ask Assistant"))
                }
                if let review = state.actions.share {
                    let title = workspaceAction("share")
                    Button(title, systemImage: "bubble.left.and.bubble.right") { review(selected) }.help(title)
                }
            }
        }
    }

    private func row(_ item: CommentItem, linked: Bool, active: Bool, singleTopic: String? = nil) -> some View {
        let note = item.note
        let title = item.isReference ? collectionString("reference") : note.comment
        return HStack(alignment: .top, spacing: ReaderChrome.gap) {
            if !state.done && !item.isReference {
                Toggle(
                    title,
                    isOn: Binding(
                        get: { state.checked.contains(item.id) },
                        set: { if $0 { state.checked.insert(item.id) } else { state.checked.remove(item.id) } }
                    )
                ).toggleStyle(.checkbox).labelsHidden().frame(minHeight: ReaderChrome.actionSize)
            }
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                HStack {
                    if let show = workspace?.onShow {
                        Button {
                            show(item)
                        } label: {
                            Label(metadata(item, linked: linked), systemImage: "doc.text")
                                .font(.callout).lineLimit(1).truncationMode(.middle)
                                .frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
                        }.buttonStyle(.link).help(metadata(item, linked: linked))
                    } else {
                        Text(verbatim: metadata(item, linked: linked)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: ReaderChrome.gap)
                    if active && state.checked.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            actions(item).fixedSize()
                            actions(item).labelStyle(.iconOnly).fixedSize()
                        }
                        .controlSize(.small)
                    }
                    menu(item, singleTopic: singleTopic)
                }
                if state.blocked.contains(item.id) {
                    Label(flowString("check"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Text(verbatim: title).font(.body.weight(.medium)).textSelection(.enabled)
                if !note.anchor.quote.isEmpty {
                    Text(verbatim: note.anchor.quote).lineLimit(3).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let accepted = note.acceptedSuggestion, accepted.adjusted {
                    Label {
                        Text(verbatim: accepted.after).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "pencil")
                    }.accessibilityLabel(commentTopicString("adjusted") + " · " + accepted.after)
                }
                if let receipt = state.receipts[item.id] {
                    Link(destination: receipt.url) {
                        Label(receipt.title, systemImage: receipt.state == .sent ? "checkmark.circle" : "clock")
                    }.font(.callout)
                }
            }
        }
        .padding(.vertical, ReaderChrome.gap)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredRow = item.id } else if hoveredRow == item.id { hoveredRow = nil }
        }
        .focusable()
        .focused($focusedRow, equals: item.id)
        .onKeyPress(.return) {
            guard let show = workspace?.onShow else { return .ignored }
            show(item)
            return .handled
        }
        .accessibilityElement(children: .contain)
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
        let document = note.isDocument ? reviewString("Whole document") : source?.heading
        let revision = source?.commit.map { String($0.prefix(8)) }
        let subject = state.byTopic ? nil : note.topic
        let decision = note.acceptedSuggestion.map { commentTopicString($0.adjusted ? "adjusted" : "accepted") }
        let kind = note.intent == .note ? nil : note.intent.reviewTitle
        return [author, kind, linked || document == nil ? item.path : nil, subject, document, revision, decision]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func actions(_ item: CommentItem) -> some View {
        HStack(spacing: ReaderChrome.gap) {
            rowCommands(item)
        }.buttonStyle(.bordered)
    }

    @ViewBuilder private func rowCommands(_ item: CommentItem) -> some View {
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
        if item.isReference, let edit = workspace?.onEditComment {
            Button(reviewString("Add Comment"), systemImage: "bubble.left") { edit(item) }
                .help(reviewString("Add Comment"))
        } else if let ask = workspace?.onAssistant, state.checked.isEmpty, !item.note.resolved,
            item.note.evidenceID == nil,
            item.note.source != nil
        {
            Button(assistantString("Ask Assistant"), systemImage: "sparkles") {
                ask([item])
            }.tint(.accentColor).help(assistantString("Ask Assistant"))
        }
        if !item.note.resolved, !item.isReference, state.receipts[item.id] == nil, let review = state.actions.share {
            let title = workspaceAction("share")
            Button(title, systemImage: "bubble.left.and.bubble.right") { review([item]) }.help(title)
        }
    }

    private func menu(_ item: CommentItem, singleTopic: String?) -> some View {
        Menu {
            rowCommands(item)
            Divider()
            if let edit = state.actions.edit, item.note.source?.side != "previous" {
                Button(collectionString("edit")) { edit(item) }
            }
            if let edit = workspace?.onEditComment {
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
            .fixedSize().help(collectionString("more"))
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
