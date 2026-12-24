import AppKit
import CoreServices
import ReaderRendering
import SwiftUI

func knowledgeString(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: localized(key, table: "FolderReview"), arguments: arguments)
}

func maintenanceString(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: localized(key, table: "Maintenance"), arguments: arguments)
}

extension KnowledgeCoverage {
    var summary: String { summary(sampled: false) }

    func summary(sampled: Bool) -> String {
        var parts = [knowledgeString("checked", checked)]
        if earlierFiles > 0 { parts.append(maintenanceString("earlier", earlierFiles)) }
        if unavailable > 0 { parts.append(knowledgeString("unavailable", unavailable)) }
        if truncated > 0 { parts.append(knowledgeString("truncated", truncated)) }
        if limited { parts.append(knowledgeString("limited")) }
        if sampled { parts.append(knowledgeString("sampled")) }
        return parts.joined(separator: " · ")
    }
}

/// A replacement at the same path needs a new user grant.
struct ProjectFolderIdentity: Codable, Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    init?(_ url: URL) {
        guard let path = try? ReaderFileData.physicalPath(url) else { return nil }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

// Events are hints. Reconcile the bounded inventory even when the OS coalesces
// events. Never open a path supplied by a watcher.
private final class ProjectEvents {
    private final class Callback {
        let run: @MainActor @Sendable () -> Void
        init(_ run: @escaping @MainActor @Sendable () -> Void) { self.run = run }
    }
    private let stream: FSEventStreamRef

    init?(_ root: URL, changed: @escaping @MainActor @Sendable () -> Void) {
        let callback = Callback(changed)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(Unmanaged<Callback>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                if let info { Unmanaged<Callback>.fromOpaque(info).release() }
            }, copyDescription: nil)
        let created = withExtendedLifetime(callback) {
            FSEventStreamCreate(
                nil,
                { _, info, _, _, _, _ in
                    guard let info else { return }
                    let action = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue().run
                    Task { @MainActor in action() }
                }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        }
        guard let created else { return nil }
        FSEventStreamSetDispatchQueue(created, .main)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        stream = created
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

@MainActor
final class FolderReview: ObservableObject {
    let root: URL
    private weak var owner: ReaderWindow?
    @Published private(set) var snapshot: KnowledgeIndex?
    @Published private(set) var checking = false
    @Published private(set) var checked = 0
    @Published private(set) var checkingPassage = false
    private var visitTask: Task<Void, Never>?
    @Published private(set) var notice: String?
    @Published var query = "" {
        didSet {
            if oldValue != query, !query.isEmpty { selection = nil }
        }
    }
    @Published var filter: Filter = .all {
        didSet {
            guard oldValue != filter else { return }
            selection = nil
            position = nil
        }
    }
    @Published var selection: String?
    @Published private(set) var changed = Set<String>()
    private var recentEdits = Set<String>()
    private var worker: Task<Void, Never>?
    private var generation = UUID()
    private var visitID = UUID()
    private let identity: ProjectFolderIdentity?
    var authorized: Bool {
        identity != nil && owner?.knowledgeRoot == root && identity == ProjectFolderIdentity(root)
    }
    private func invalidate() {
        pause()
        snapshot = nil
        recentEdits.removeAll()
        changed.removeAll()
        selection = nil
        deferred.removeAll()
        notice = passageString("unavailable")
    }
    private var events: ProjectEvents?
    private var monitor: NSObjectProtocol?
    private var visible = false
    private var pending = false
    private var requestedQuestion: TeamQuestion?
    private var deferred = Set<String>()
    @Published var dark = false
    var position: String?
    var onClose: (() -> Void)?

    enum Filter: String, CaseIterable {
        case all, clarification, links, task, changedCopy, topic, changes, team
    }

    enum Group: String, CaseIterable {
        case ready, decisions, links, task, topic
    }

    @Published var expandedGroups: Set<Group> = [.ready, .decisions, .links]

    init(root: URL, owner: ReaderWindow) {
        self.root = root
        identity = ProjectFolderIdentity(root)
        self.owner = owner
    }

    var issues: [KnowledgeIndex.Issue] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered =
            snapshot?.issues.filter { item in
                if deferred.contains(item.fingerprint) { return false }
                switch filter {
                case .all: break
                case .team: return false
                case .clarification: guard item.kind == .clarification else { return false }
                case .links:
                    guard [.missingLink, .missingHeading, .ambiguous].contains(item.kind) else { return false }
                case .task: guard item.kind == .task else { return false }
                case .changedCopy: guard [.changedCopy, .repeated].contains(item.kind) else { return false }
                case .topic: guard item.kind == .topic else { return false }
                case .changes:
                    guard affected(item) else { return false }
                }
                return search.isEmpty || item.title.localizedStandardContains(search)
                    || correction(for: item)?.replacement.localizedStandardContains(search) == true
                    || ([item.source] + item.related).contains {
                        $0.quote.localizedStandardContains(search) || path($0).localizedStandardContains(search)
                    }
            } ?? []
        // Return and Previous/Next must follow the same order as the sections on screen.
        let groups = Dictionary(grouping: filtered, by: \.group)
        return Group.allCases.flatMap { group -> [KnowledgeIndex.Issue] in
            let rows = groups[group] ?? []
            guard !changed.isEmpty else { return rows }
            return rows.filter { affected($0) } + rows.filter { !affected($0) }
        }
    }

    private func affected(_ item: KnowledgeIndex.Issue) -> Bool {
        changed.contains(item.source.url.path) || item.related.contains { changed.contains($0.url.path) }
    }

    var questions: [TeamQuestion] {
        guard filter == .team || (filter == .all && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        else { return [] }
        return snapshot?.team.matching(query) ?? []
    }

    func showQuestions(_ record: TeamQuestion? = nil, savedID: String? = nil) {
        selection = nil
        query = ""
        filter = .team
        position = savedID ?? record?.id
        requestedQuestion = record
    }

    func savedPrivateQuestion() {
        notice = maintenanceString("privateSaved")
    }

    func openQuestion(_ record: TeamQuestion) {
        guard visible, authorized, owner?.window?.attachedSheet == nil else { return }
        owner?.reviewTeamQuestion(record)
    }

    func act(on issue: KnowledgeIndex.Issue, ask: Bool = false, previewed: Bool = false) {
        guard visible, authorized, let owner, owner.window?.attachedSheet == nil,
            selection == issue.id, let snapshot,
            snapshot.issues.contains(where: { $0.id == issue.id && $0.fingerprint == issue.fingerprint })
        else { return }
        if ask || snapshot.team.status(for: issue) != nil {
            owner.reviewTeamQuestion(issue)
        } else if let fix = correction(for: issue) {
            owner.reviewKnowledgeFix(fix, previewed: previewed)
        } else if issue.kind == .task || issue.kind.isBroken {
            visit(issue, passage: issue.source, explore: false)
        } else {
            owner.reviewTeamQuestion(issue)
        }
    }

    func correction(for issue: KnowledgeIndex.Issue) -> KnowledgeFix? {
        guard issue.kind == .clarification else { return nil }
        return snapshot?.fixes.first {
            $0.source.sameSource(as: issue.source) && issue.related.first?.sameSource(as: $0.evidence) == true
        }
    }

    var canReset: Bool { !deferred.isEmpty }
    func hide(_ item: KnowledgeIndex.Issue) {
        deferred.insert(item.fingerprint)
        selection = nil
    }
    func reset() {
        deferred.removeAll()
        selection = nil
    }

    func path(_ passage: RelatedPassage) -> String {
        passage.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
    }

    func activate() {
        if visible { pause() }
        visible = true
        events = ProjectEvents(root) { [weak self] in self?.refresh(delayed: true) }
        monitor = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.refresh(delayed: true) } }
        refresh()
    }

    func pause() {
        requestedQuestion = nil
        cancelVisit()
        visible = false
        events = nil
        if let monitor { NSWorkspace.shared.notificationCenter.removeObserver(monitor) }
        monitor = nil
        cancelScan()
    }

    func stop() {
        requestedQuestion = nil
        cancelVisit()
        cancelScan()
        notice = assistantString("Stopped.")
    }

    private func cancelVisit() {
        visitID = UUID()
        visitTask?.cancel()
        visitTask = nil
        checkingPassage = false
    }

    private func cancelScan() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        checking = false
        checked = 0
        pending = false
    }

    func updateChanges(_ paths: Set<String>) {
        let all = paths.union(recentEdits)
        let affected = snapshot?.affected(by: all) ?? all
        if changed != affected { changed = affected }
    }

    func refresh(delayed: Bool = false, action: KnowledgeWindow.Action = .refresh) {
        guard visible else { return }
        guard authorized else {
            invalidate()
            return
        }
        if delayed && checking {
            pending = true
            return
        }
        cancelScan()
        let token = generation
        let previous = snapshot
        if !delayed {
            notice = nil
            checking = true
        }
        worker = Task { [weak self, root] in
            if delayed {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
            guard self?.generation == token else { return }
            guard self?.authorized == true else {
                self?.invalidate()
                return
            }
            guard let session = self?.owner?.knowledgeSession, let identity = self?.identity else { return }
            self?.checking = true
            let progress: @Sendable (Int) -> Void = { [weak self] count in
                Task { @MainActor in
                    guard let self, self.generation == token, self.checking else { return }
                    self.checked = max(self.checked, count)
                }
            }
            let result: Result<KnowledgeIndex, Error>
            do {
                result = .success(
                    try await session.reconcile(root, authorizedBy: identity, action: action, progress: progress))
            } catch {
                result = .failure(error)
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.checking = false
            self.worker = nil
            guard let owner = self.owner, self.authorized else {
                self.invalidate()
                return
            }
            switch result {
            case .success(let next):
                if previous?.generation != next.generation {
                    self.recentEdits = next.edits(since: previous)
                }
                self.notice = nil
                if let id = self.selection, let old = previous?.issues.first(where: { $0.id == id }),
                    next.issues.first(where: { $0.id == id })?.fingerprint != old.fingerprint
                {
                    self.selection = nil
                    if old.kind == .clarification,
                        let fix = previous?.fixes.first(where: { $0.source.sameSource(as: old.source) }),
                        next.confirms(fix)
                    {
                        self.notice = knowledgeString("verified", fix.replacement)
                    } else {
                        self.notice = knowledgeString("rechecked")
                    }
                }
                self.deferred.formIntersection(next.issues.map(\.fingerprint))
                if previous?.generation != next.generation { self.snapshot = next }
                self.updateChanges(Set(owner.changedFiles.keys))
                if let record = self.requestedQuestion, self.filter == .team {
                    if let current = next.team.records.first(where: {
                        $0.file == record.file && $0.bytes == record.bytes
                    }) {
                        self.openQuestion(current)
                    } else {
                        self.notice = knowledgeString("rechecked")
                    }
                }
            case .failure:
                self.snapshot = nil
                self.selection = nil
                self.notice = knowledgeString("failed")
            }
            self.requestedQuestion = nil
            if self.pending { self.refresh(delayed: true) }
        }
    }

    func visit(_ item: KnowledgeIndex.Issue, passage: RelatedPassage, explore: Bool) {
        guard visible, authorized, let owner, owner.window?.attachedSheet == nil,
            snapshot?.issues.contains(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }) == true,
            ([item.source] + item.related).contains(where: { $0.sameSource(as: passage) })
        else { return }
        cancelVisit()
        let expected = visitID
        checkingPassage = true
        visitTask = Task { [weak self, root] in
            let check = Task.detached(priority: .userInitiated) {
                let context = AssistantRelatedContext(document: passage.url, source: "", root: root, included: [])
                let checkout = GitInspection.root(containing: root)
                return (try? context.admits([passage.url], checkout: checkout)) == true && passage.current
            }
            let valid = await withTaskCancellationHandler(
                operation: { await check.value }, onCancel: { check.cancel() })
            guard let self, self.visitID == expected, !Task.isCancelled else { return }
            self.checkingPassage = false
            self.visitTask = nil
            guard self.visible, self.selection == item.id, self.authorized,
                self.snapshot?.issues.contains(where: { $0.fingerprint == item.fingerprint }) == true,
                let owner = self.owner, owner.knowledgeRoot == root, owner.window?.attachedSheet == nil
            else { return }
            guard valid, let target = owner.onOpenSourceTab?(passage.url), target !== owner,
                target.openedProjectRoot == owner.openedProjectRoot,
                target.showKnowledgeSource(
                    passage, explore: explore, related: item.related,
                    needsRanking: item.kind == .task || item.kind == .topic)
            else {
                self.notice = passageString("changed")
                return
            }
            target.rememberPassageReturn(to: owner) { [weak self] in
                guard let self else { return }
                if self.visible { self.refresh(delayed: true) } else { self.owner?.relatedPassages.resumeWorkspace() }
            }
        }
    }
}

struct FolderReviewPane: InspectorAppearance {
    func setDark(_ dark: Bool) {
        if model.dark != dark { model.dark = dark }
    }
    private var ink: Color { model.dark ? .white : .black }
    private var detail: Color { model.dark ? .white.opacity(0.74) : .black.opacity(0.65) }
    private var linkColor: Color { model.dark ? Color(red: 0.42, green: 0.74, blue: 1) : Color(nsColor: .linkColor) }
    @ObservedObject var model: FolderReview
    @State private var scrollID: String?
    @FocusState private var filtering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: model.root.lastPathComponent).foregroundStyle(ink)
                        .font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                    if let snapshot = model.snapshot, !model.checking {
                        coverage(snapshot)
                    }
                }
                Spacer(minLength: 0)
                if !model.checking && !model.checkingPassage && model.authorized && model.snapshot != nil {
                    Button(passageString("refresh"), systemImage: "arrow.clockwise") { model.refresh() }
                        .help(passageString("refresh"))
                }
                Button(passageString("close"), systemImage: "xmark") { model.onClose?() }
                    .help(passageString("close"))
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(detail)
            .accessibilityElement(children: .contain)
            if model.checking || model.checkingPassage {
                let count = model.checked > 0 && model.checking ? " · " + knowledgeString("checked", model.checked) : ""
                ReviewActivityLine(relatedString("localProgress") + count, cancel: model.stop)
            } else if let notice = model.notice {
                Text(verbatim: notice).foregroundStyle(detail)
            }
            if let snapshot = model.snapshot {
                controls
                if snapshot.coverage.moreFiles || snapshot.coverage.earlierFiles > 0 {
                    HStack {
                        if snapshot.coverage.moreFiles {
                            Button(maintenanceString("more")) { model.refresh(action: .more) }
                        }
                        if snapshot.coverage.earlierFiles > 0 {
                            Button(maintenanceString("restart")) { model.refresh(action: .restart) }
                        }
                    }.disabled(model.checking || model.checkingPassage)
                }
                if model.filter == .team {
                    Button(knowledgeString("all"), systemImage: "chevron.backward") { model.filter = .all }
                        .buttonStyle(.borderless).foregroundStyle(linkColor)
                }
                results(snapshot)
            } else {
                Spacer()
                Text(verbatim: knowledgeString("purpose")).foregroundStyle(detail)
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                if !model.checking, model.authorized {
                    Button(model.notice == nil ? knowledgeString("check") : passageString("refresh")) {
                        model.refresh()
                    }.frame(maxWidth: .infinity)
                }
                Spacer()
            }
        }
        .padding(18)
        .frame(maxWidth: 850, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, model.dark ? .dark : .light)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onExitCommand {
            if model.checking || model.checkingPassage {
                model.stop()
            } else if !model.query.isEmpty {
                model.query = ""
            } else if let id = model.selection {
                model.position = id
                model.selection = nil
            } else if model.filter != .all {
                model.filter = .all
            } else {
                model.onClose?()
            }
        }
    }

    @ViewBuilder private func coverage(_ snapshot: KnowledgeIndex) -> some View {
        let summary = Text(verbatim: snapshot.coverage.summary).font(.callout)
            .foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
        if model.authorized && (!snapshot.skippedFiles.isEmpty || !snapshot.partialFiles.isEmpty) {
            DisclosureGroup {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        paths(snapshot.skippedFiles, label: "skipped")
                        paths(snapshot.partialFiles, label: "partial")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 130)
                .textSelection(.enabled)
            } label: {
                summary
            }
        } else {
            summary
        }
    }

    @ViewBuilder private func paths(_ files: [String], label: String) -> some View {
        if !files.isEmpty {
            Text(maintenanceString(label)).font(.callout.weight(.medium)).foregroundStyle(ink)
            ForEach(files, id: \.self) { path in
                Text(verbatim: path).font(.callout).foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func results(_ snapshot: KnowledgeIndex) -> some View {
        let visible = model.issues
        if let index = visible.firstIndex(where: { $0.id == model.selection }) {
            let item = visible[index]
            HStack {
                Button(knowledgeString(model.filter.rawValue), systemImage: "chevron.backward") {
                    model.position = item.id
                    model.selection = nil
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: "\(index + 1) / \(visible.count)").monospacedDigit().foregroundStyle(detail)
                Button(knowledgeString("previous"), systemImage: "chevron.up") {
                    model.selection = visible[index - 1].id
                }
                .disabled(index == 0).labelStyle(.iconOnly).help(knowledgeString("previous"))
                Button(knowledgeString("next"), systemImage: "chevron.down") {
                    model.selection = visible[index + 1].id
                }
                .disabled(index + 1 == visible.count).labelStyle(.iconOnly).help(knowledgeString("next"))
            }.buttonStyle(.borderless).foregroundStyle(linkColor)
            ScrollView {
                question(item, snapshot: snapshot)
            }.id(item.id)
        } else {
            let groups = Dictionary(grouping: visible, by: \.group)
            let questions = model.questions
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if model.filter == .all && model.query.isEmpty {
                        Text(verbatim: knowledgeString("purpose")).foregroundStyle(detail)
                            .fixedSize(horizontal: false, vertical: true)
                        if !snapshot.team.isEmpty {
                            Button {
                                model.filter = .team
                            } label: {
                                Label(
                                    maintenanceString("folderQuestions") + " · " + String(snapshot.team.count),
                                    systemImage: "person.2")
                            }.buttonStyle(.borderless).foregroundStyle(linkColor)
                        }
                    }
                    ForEach(FolderReview.Group.allCases, id: \.self) { group in
                        if let items = groups[group] {
                            section(
                                group, items, team: snapshot.team, expandable: groups.count > 1 && model.query.isEmpty)
                            Divider()
                        }
                    }
                    if !questions.isEmpty {
                        questionList(questions)
                    } else if visible.isEmpty {
                        Text(
                            verbatim: knowledgeString(model.query.isEmpty && model.filter == .all ? "empty" : "noMatch")
                        )
                        .foregroundStyle(detail).frame(maxWidth: .infinity).multilineTextAlignment(.center).padding()
                        if model.canReset && model.filter != .team {
                            Button(knowledgeString("reset")) { model.reset() }.frame(maxWidth: .infinity)
                        }
                    }
                }.scrollTargetLayout()
            }
            .scrollPosition(id: $scrollID, anchor: .top)
            .onAppear { scrollID = model.position }
            .onChange(of: snapshot.generation) { _, _ in
                if model.filter == .team, let position = model.position { scrollID = position }
            }
            .onChange(of: scrollID) { _, value in model.position = value }
        }
    }

    @ViewBuilder private func section(
        _ group: FolderReview.Group, _ items: [KnowledgeIndex.Issue], team: TeamQuestions, expandable: Bool
    ) -> some View {
        let caption = group == .decisions ? maintenanceString("worthChecking") : knowledgeString(group.rawValue)
        let open = !expandable || model.expandedGroups.contains(group)
        Button {
            if open {
                model.expandedGroups.remove(group)
            } else {
                model.expandedGroups.insert(group)
            }
        } label: {
            HStack {
                Text(verbatim: caption).font(.headline).foregroundStyle(ink)
                Text(verbatim: String(items.count)).foregroundStyle(detail).monospacedDigit()
                Spacer()
                if expandable {
                    Image(systemName: open ? "chevron.down" : "chevron.forward")
                        .foregroundStyle(detail).font(.caption)
                }
            }.padding(.vertical, 7).padding(.horizontal, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!expandable)
        .reviewHover()
        .accessibilityValue(knowledgeString(open ? "expanded" : "collapsed"))
        .padding(.top, 4)
        if open {
            ForEach(items) { issue in
                row(issue, status: team.status(for: issue))
            }
        }
    }

    @ViewBuilder private func questionList(_ questions: [TeamQuestion]) -> some View {
        Text(verbatim: maintenanceString("folderQuestions") + " · " + String(questions.count))
            .font(.headline).accessibilityAddTraits(.isHeader)
        Text(verbatim: maintenanceString("saved")).font(.callout).foregroundStyle(detail)
        ForEach(questions) { question in
            HStack {
                TeamQuestionRow(item: question) { model.openQuestion(question) }
                ShareQuestion(item: question)
                    .disabled(model.checking || !model.authorized)
            }.id(question.id)
        }
    }

    private var controls: some View {
        HStack {
            TextField(knowledgeString(model.filter == .all ? "filter" : model.filter.rawValue), text: $model.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(knowledgeString("filter"))
                .focused($filtering)
                .onAppear { filtering = true }
                .onSubmit {
                    if let first = model.issues.first {
                        model.selection = first.id
                        scrollID = first.id
                    } else if let first = model.questions.first {
                        model.openQuestion(first)
                    }
                }
            Menu {
                Picker(knowledgeString("filter"), selection: $model.filter) {
                    ForEach(FolderReview.Filter.allCases, id: \.self) { filter in
                        if model.filter == filter
                            || (filter != .changes || !model.changed.isEmpty)
                                && (filter != .team || model.snapshot?.team.isEmpty == false)
                                && (filter != .clarification || model.snapshot?.fixes.isEmpty == false)
                        {
                            Text(verbatim: knowledgeString(filter.rawValue)).tag(filter)
                        }
                    }
                }
                if model.canReset {
                    Divider()
                    Button(knowledgeString("reset")) { model.reset() }
                }
            } label: {
                Label(
                    knowledgeString("filter"),
                    systemImage: model.filter == .all
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
            .help(knowledgeString(model.filter.rawValue))
            .accessibilityLabel(knowledgeString("filter"))
            .accessibilityValue(knowledgeString(model.filter.rawValue))
        }
    }

    @ViewBuilder private func row(_ issue: KnowledgeIndex.Issue, status: String?) -> some View {
        let open = Button {
            model.selection = issue.id
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: issue.kind.symbol)
                    .foregroundStyle(issue.kind.tint).frame(width: 17)
                VStack(alignment: .leading, spacing: 4) {
                    if let fix = model.correction(for: issue) {
                        Text(verbatim: fix.replacement).foregroundStyle(ink).fontWeight(.medium)
                            .lineLimit(3).multilineTextAlignment(.leading)
                    } else if issue.kind == .changedCopy {
                        // Inspect both statements without leaving the list. Neither is an approved replacement.
                        Text(verbatim: issue.source.quote).foregroundStyle(ink).fontWeight(.medium)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        if let other = issue.related.first {
                            Text(verbatim: other.quote).foregroundStyle(ink)
                                .lineLimit(2).multilineTextAlignment(.leading)
                        }
                    } else {
                        Text(verbatim: issue.title).foregroundStyle(ink).fontWeight(.medium)
                            .lineLimit(3).multilineTextAlignment(.leading)
                    }
                    Text(verbatim: subtitle(issue, status: status)).font(.callout).foregroundStyle(detail)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").foregroundStyle(detail).font(.caption)
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).reviewHover()
        .accessibilityIdentifier("ReviewResult." + issue.kind.rawValue)
        if status != nil || issue.kind != .topic && issue.kind != .repeated {
            let action = nextAction(issue, status: status)
            let shortcut = Button(action.title) {
                model.selection = issue.id
                action.perform()
            }
            .controlSize(.regular)
            .lineLimit(2)
            .accessibilityLabel(action.title + " · " + issue.title)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    open
                    shortcut
                }
                VStack(alignment: .leading, spacing: 2) {
                    open
                    shortcut.padding(.leading, 35)
                }
            }
        } else {
            open
        }
    }

    private func subtitle(_ issue: KnowledgeIndex.Issue, status: String?) -> String {
        let caption = status ?? knowledgeString(issue.kind.rawValue)
        let path = model.path(issue.source)
        if issue.kind == .changedCopy, let other = issue.related.first {
            return [status, path, model.path(other)].compactMap { $0 }.joined(separator: " · ")
        }
        if caption == knowledgeString(issue.group.rawValue) { return path }
        return caption + " · " + path
    }

    private func nextAction(_ item: KnowledgeIndex.Issue, status: String?) -> EvidenceAction {
        EvidenceAction(
            title: knowledgeString(status == nil ? item.primaryAction : "discussion"),
            symbol: status != nil || item.primaryAction == "ask" ? "bubble.left.and.bubble.right" : item.kind.symbol
        ) { model.act(on: item) }
    }

    private func question(_ item: KnowledgeIndex.Issue, snapshot: KnowledgeIndex) -> some View {
        let status = snapshot.team.status(for: item)
        return VStack(alignment: .leading, spacing: 12) {
            Label(status ?? knowledgeString(item.kind.rawValue), systemImage: item.kind.symbol)
                .foregroundStyle(ink).fontWeight(.medium)
            if let heading = item.source.heading, item.title == item.source.quote, item.kind == .clarification {
                Text(verbatim: heading).font(.title3.bold()).foregroundStyle(ink)
            } else {
                Text(verbatim: item.title).font(.title3.bold()).foregroundStyle(ink).fixedSize(
                    horizontal: false, vertical: true)
            }
            if item.kind == .changedCopy || item.kind == .clarification {
                Text(verbatim: item.kind == .changedCopy ? maintenanceString("checkScope") : knowledgeString("unit"))
                    .foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions(item, status: status) }.fixedSize()
                VStack(alignment: .leading, spacing: 8) { actions(item, status: status) }
            }
            let fix = status == nil ? model.correction(for: item) : nil
            if let fix {
                VStack(alignment: .leading, spacing: 6) {
                    ReviewPassage(text: fix.source.quote, added: false)
                    ReviewPassage(text: fix.replacement, added: true)
                }.reviewCard(selected: false)
            }
            EvidencePages(
                source: item.source, related: item.related, path: model.path,
                suppliesDefinition: fix != nil, fix: fix,
                next: nextAction(item, status: status), widget: fix != nil,
                openDraft: fix == nil ? nil : { model.act(on: item, previewed: true) }
            ) { passage in
                model.visit(item, passage: passage, explore: false)
            }
            Button(knowledgeString("hide")) { model.hide(item) }.buttonStyle(.borderless)
                .foregroundStyle(detail)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 10)
    }

    @ViewBuilder private func actions(_ item: KnowledgeIndex.Issue, status: String?) -> some View {
        if item.kind != .topic && item.kind != .repeated || status != nil {
            let action = nextAction(item, status: status)
            Button(action.title, systemImage: action.symbol, action: action.perform)
                .buttonStyle(.borderedProminent)
        }
        if ReaderView.isMarkdownFile(item.source.url) {
            Button(passageString("related"), systemImage: "safari") {
                model.visit(item, passage: item.source, explore: true)
            }.buttonStyle(.borderless).foregroundStyle(linkColor)
        }
        if status == nil && (item.kind == .topic || item.kind == .repeated || item.kind.isBroken) {
            Button(knowledgeString("ask")) { model.act(on: item, ask: true) }.buttonStyle(.borderless)
        }
    }
}

extension KnowledgeIndex.Issue {
    var group: FolderReview.Group {
        switch kind {
        case .clarification: .ready
        case .changedCopy: .decisions
        case .ambiguous, .missingLink, .missingHeading: .links
        case .task: .task
        case .topic, .repeated: .topic
        }
    }

    var primaryAction: String {
        switch kind {
        case .clarification: "fix"
        case .task: "openTask"
        case .missingLink, .missingHeading: "openSource"
        default: "ask"
        }
    }
}

extension KnowledgeIndex.Kind {
    fileprivate var isBroken: Bool { self == .missingHeading || self == .missingLink }
    fileprivate var tint: Color {
        switch self {
        case .missingLink, .missingHeading, .changedCopy, .ambiguous: .orange
        case .task, .clarification: .accentColor
        default: .secondary
        }
    }
    fileprivate var symbol: String {
        switch self {
        case .clarification: "pencil.line"
        case .missingLink, .missingHeading: "link.badge.plus"
        case .ambiguous: "questionmark.circle"
        case .changedCopy: "arrow.left.arrow.right"
        case .repeated: "doc.on.doc"
        case .task: "checklist"
        case .topic: "point.3.connected.trianglepath.dotted"
        }
    }
}

extension ReaderWindow {
    var knowledgeRoot: URL? {
        guard let grant = openedProjectRoot, let root = relatedDocumentRoot,
            root.pathComponents.starts(with: grant.pathComponents),
            AssistantProjectSearch.canSuggest(in: root)
        else { return nil }
        return root
    }

    @objc func checkFolder(_ sender: Any?) {
        openFolderReview()
    }

    func showFolderQuestions(_ record: TeamQuestion? = nil) {
        openFolderReview(questions: true, record: record)
    }

    private func openFolderReview(questions: Bool = false, record: TeamQuestion? = nil) {
        guard window?.attachedSheet == nil, let root = knowledgeRoot else { return }
        func show(in target: ReaderWindow) {
            target.relatedPassages.showFolder(root)
            if questions { target.relatedPassages.folder?.showQuestions(record) }
        }
        // The review belongs to one user grant and tab group. A tab displaying
        // a draft, comparison or conversation must never be repurposed for it.
        if let existing = window?.tabGroup?.windows.compactMap({ $0.windowController as? ReaderWindow }).first(
            where: {
                $0.knowledgeSession === knowledgeSession && $0.relatedPassages.folder?.root == root
                    && $0.relatedPassages.folder?.authorized == true && $0.exploreActive
                    && $0.documentURL == nil && $0.writer == nil
            })
        {
            guard let host = existing.window else { return }
            host.tabGroup?.selectedWindow = host
            host.makeKeyAndOrderFront(nil)
            if host.attachedSheet == nil { show(in: existing) }
            return
        }
        // A folder with no file open already has a suitable main pane.
        if let onFolderReviewTab,
            documentURL != nil || writer != nil || relatedPassages.isPinned || workspaceDestination != .work
        {
            guard let sibling = onFolderReviewTab(), sibling.knowledgeRoot == root, sibling.writer == nil,
                sibling.documentURL == nil, sibling.knowledgeSession === knowledgeSession
            else { return }
            show(in: sibling)
            sibling.relatedPassages.folder?.onClose = { [weak sibling] in
                guard let sibling, sibling.documentURL == nil, sibling.writer == nil else { return }
                if sibling.window?.tabGroup?.windows.count ?? 0 > 1 {
                    sibling.window?.performClose(nil)
                } else {
                    sibling.relatedPassages.cancel()
                }
            }
            return
        }
        guard writer == nil, !relatedPassages.isPinned else { return }
        show(in: self)
    }
}
