import AppKit
import Combine
import ReaderRendering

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

@MainActor
final class FolderReview: ObservableObject {
    let root: URL
    private weak var owner: ReaderWindow?
    @Published private(set) var snapshot: KnowledgeIndex? {
        didSet {
            if oldValue?.generation != snapshot?.generation { invalidateEvidence() }
        }
    }
    // A scan can be interrupted while a newer save awaits reconciliation.
    // Retry from that save, keeping the visible results and their evidence together.
    private var pendingSave: FolderIntegrity?
    @Published private var integrity: FolderIntegrity? {
        didSet {
            pendingSave = nil
            if oldValue?.id != integrity?.id { invalidateEvidence() }
        }
    }
    private func invalidateEvidence() {
        cachedResults = nil
        for (key, state) in repairs {
            switch state {
            case .preparing(let task): task.cancel()
            case .ready(let preview): pendingInputs[key] = preview.input
            }
        }
        if !repairs.isEmpty { repairs.removeAll() }
        if snapshot == nil {
            pendingInputs.removeAll()
            inlineInputs.removeAll()
        }
    }

    private var pendingInputs = [String: IntegrityRepairPreview.Input]()
    private var inlineInputs = [String: FolderReviewInput]()

    func input(for issue: KnowledgeIndex.Issue) -> FolderReviewInput {
        if let input = inlineInputs[issue.fingerprint] { return input }
        let clarify = issue.kind == .gap && issue.source.reason == .linked
        let input = FolderReviewInput(original: clarify ? issue.source.quote : "")
        inlineInputs[issue.fingerprint] = input
        return input
    }

    // Reading the overview must not create editors or turn a prefilled
    // instruction into a user draft. A new source gets a new fingerprint.
    func inlineStatus(for issue: KnowledgeIndex.Issue) -> String? {
        guard let input = inlineInputs[issue.fingerprint] else { return nil }
        if input.mode == .declined { return suggestionString("declined") }
        return input.hasDraft ? writingString("draft") : nil
    }

    private enum RepairState {
        case preparing(Task<IntegrityRepair?, Never>)
        case ready(IntegrityRepairPreview)
    }

    @Published private var repairs = [String: RepairState]()
    private let preparation = FolderRepairPreparation()
    private var saveObservation: AnyCancellable?

    var checkedChanges: FolderIntegrity? {
        guard let integrity, integrity.report.index.generation == snapshot?.generation else { return nil }
        return integrity
    }

    var integrityTitle: String {
        knowledgeString(integrity?.outgoing == true ? "outgoing" : "integrity")
    }

    func title(for filter: Filter) -> String {
        switch filter {
        case .integrity: integrityTitle
        case .clarification: knowledgeString("ready")
        default: knowledgeString(filter.rawValue)
        }
    }

    var filterTitle: String { title(for: filter) }
    var title: String {
        filter == .integrity ? integrityTitle + " · " + root.lastPathComponent : root.lastPathComponent
    }
    @Published private(set) var checking = false
    @Published private(set) var checked = 0
    @Published private(set) var checkingPassage = false
    private var visitTask: Task<Void, Never>?
    @Published private var feedback: Feedback?
    var notice: String? { feedback?.message }
    var needsAttention: Bool {
        switch feedback {
        case .unavailable, .changed, .failed: true
        case .stopped, .rechecked, .verified, .privateSaved, nil: false
        }
    }

    private enum Feedback: Equatable {
        case unavailable, privateSaved, stopped, rechecked, failed, changed
        case verified(String)

        var message: String {
            switch self {
            case .unavailable: passageString("unavailable")
            case .privateSaved: maintenanceString("privateSaved")
            case .stopped: assistantString("Stopped.")
            case .rechecked: knowledgeString("rechecked")
            case .failed: knowledgeString("failed")
            case .changed: passageString("changed")
            case .verified(let wording): knowledgeString("verified", wording)
            }
        }
    }
    @Published var query = "" {
        didSet {
            guard oldValue != query else { return }
            cachedResults = nil
            if !query.isEmpty, selection != nil { selection = nil }
        }
    }
    @Published var filter: Filter = .all {
        didSet {
            guard oldValue != filter else { return }
            cachedResults = nil
            selection = nil
            position = nil
            if oldValue == .integrity, integrity?.outgoing == true {
                integrity = owner?.integritySession.report.map { FolderIntegrity($0, outgoing: false) }
            }
        }
    }
    @Published var selection: String? {
        didSet {
            guard oldValue != selection else { return }
            if selection != nil, !needsAttention { feedback = nil }
            owner?.updateReturnTitle()
        }
    }
    @Published private(set) var changed = Set<String>() {
        didSet { cachedResults = nil }
    }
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
        integrity = nil
        recentEdits.removeAll()
        changed.removeAll()
        selection = nil
        deferred.removeAll()
        feedback = .unavailable
    }
    private var events: ProjectEvents?
    private var monitor: NSObjectProtocol?
    private var visible = false
    private var pending = false
    private var requestedQuestion: TeamQuestion?
    private var deferred = Set<String>() {
        didSet { cachedResults = nil }
    }
    @Published var dark = false
    var position: String?
    var onClose: (() -> Void)?

    enum Destination {
        case resume, review
        case changes(KnowledgeIntegrity, outgoing: Bool)
        case questions(TeamQuestion?)
    }

    enum Filter: String, CaseIterable {
        case all, integrity, clarification, decisions, links, task, changedCopy, changes, team
    }

    enum Group: String, CaseIterable {
        case ready, decisions, links, task
    }

    @Published var expandedGroups: Set<Group> = [.ready, .decisions, .links]

    init(root: URL, owner: ReaderWindow) {
        self.root = root
        identity = ProjectFolderIdentity(root)
        self.owner = owner
    }

    func presentCanvas(_ pages: EvidencePages) -> Bool {
        guard visible, authorized, let owner else { return false }
        return owner.presentEvidence(pages, returningTo: knowledgeString("check")) != nil
    }

    // A linked section that was emptied can only be recognized by comparing
    // revisions. Its evidence belongs to this check, not the broad scan.
    var reviewEvidence: [KnowledgeIndex.Issue] {
        if filter == .integrity { return checkedChanges?.issues ?? [] }
        // Related passages and matching text are useful evidence in Explore.
        // Neither creates work, even when the filter matches their headings.
        return snapshot?.issues.filter { $0.group != nil } ?? []
    }

    /// One projection drives the list, Return and previous/next. Toggling
    /// disclosure, changing appearance or reporting progress never re-filters.
    struct Results {
        let sections: [Group: [KnowledgeIndex.Issue]]
        let ordered: [KnowledgeIndex.Issue]
        let questions: [TeamQuestion]
    }
    private var cachedResults: Results?
    var issues: [KnowledgeIndex.Issue] { results.ordered }
    var questions: [TeamQuestion] { results.questions }

    /// Resolve against the live order. A background refresh can reorder or
    /// remove a result between drawing the controls and activating them.
    func advance(from item: KnowledgeIndex.Issue, forward: Bool) {
        let current = issues
        guard selection == item.id, let index = current.firstIndex(where: { $0.id == item.id }) else { return }
        let next = forward ? index + 1 : index - 1
        guard current.indices.contains(next) else { return }
        selection = current[next].id
    }

    func exitCurrentLevel() {
        if checking || checkingPassage {
            stop()
        } else if selection != nil {
            returnToResults()
        } else if !query.isEmpty {
            query = ""
        } else if filter != .all {
            filter = .all
        } else {
            onClose?()
        }
    }

    func returnToResults() {
        guard let item = issues.first(where: { $0.id == selection }) else {
            selection = nil
            return
        }
        if let group = item.group, !expandedGroups.contains(group) { expandedGroups.insert(group) }
        position = item.id
        selection = nil
    }

    func showAllResults() {
        query = ""
        filter = .all
        selection = nil
        position = nil
    }

    var results: Results {
        if let cachedResults { return cachedResults }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Hiding a match in the broad report does not address a new finding.
        let filtered =
            reviewEvidence.filter { item in
                if filter != .integrity, deferred.contains(item.fingerprint) { return false }
                switch filter {
                case .all, .integrity: break
                case .team: return false
                case .clarification: guard item.kind == .clarification else { return false }
                case .links:
                    guard [.missingLink, .missingHeading, .ambiguous].contains(item.kind) else { return false }
                case .task: guard item.kind == .task else { return false }
                case .changedCopy: guard item.kind == .changedCopy else { return false }
                case .decisions: guard item.group == .decisions else { return false }
                case .changes:
                    guard affected(item) else { return false }
                }
                return search.isEmpty || item.title.localizedStandardContains(search)
                    || correction(for: item)?.replacement.localizedStandardContains(search) == true
                    || ([item.source] + item.related).contains {
                        $0.quote.localizedStandardContains(search) || path($0).localizedStandardContains(search)
                    }
            }
        // Return and Previous/Next must follow the same order as the sections on screen.
        var groups = [Group: [KnowledgeIndex.Issue]]()
        for issue in filtered {
            if let group = issue.group { groups[group, default: []].append(issue) }
        }
        // A verified disagreement deserves attention before speculative matches.
        // Keep document order within each class and retain the saved-change priority.
        if let decisions = groups[.decisions] {
            groups[.decisions] =
                decisions.filter { $0.conflictingValues != nil }
                + decisions.filter { $0.conflictingValues == nil }
        }
        if !changed.isEmpty {
            for (group, rows) in groups {
                var priority = [KnowledgeIndex.Issue]()
                var rest = [KnowledgeIndex.Issue]()
                for row in rows {
                    if affected(row) { priority.append(row) } else { rest.append(row) }
                }
                groups[group] = priority + rest
            }
        }
        let includeQuestions = filter == .team || (filter == .all && !search.isEmpty)
        let result = Results(
            sections: groups, ordered: Group.allCases.flatMap { groups[$0] ?? [] },
            questions: includeQuestions ? snapshot?.team.matching(search) ?? [] : [])
        cachedResults = result
        return result
    }

    private func affected(_ item: KnowledgeIndex.Issue) -> Bool {
        changed.contains(item.source.url.path) || item.related.contains { changed.contains($0.url.path) }
    }

    func showQuestions(_ record: TeamQuestion? = nil, savedID: String? = nil) {
        selection = nil
        query = ""
        filter = .team
        position = savedID ?? record?.id
        requestedQuestion = record
    }

    func open(_ destination: Destination) {
        guard visible, authorized else { return }
        switch destination {
        case .resume: break
        case .review:
            if filter == .integrity { filter = .all }
        case .questions(let record):
            showQuestions(record)
        case .changes(let report, let outgoing):
            guard root == report.index.root else { return }
            requestedQuestion = nil
            query = ""
            position = nil
            selection = nil
            integrity = FolderIntegrity(report, outgoing: outgoing)
            filter = .integrity
            refresh(action: .restart)
            return
        }
        refresh()
    }

    func preparingOptions(_ issue: KnowledgeIndex.Issue) -> Bool {
        if case .preparing = repairs[issue.fingerprint] { return true }
        return false
    }

    func offersOptions(_ issue: KnowledgeIndex.Issue) -> Bool {
        guard case .ready(let preview) = repairs[issue.fingerprint] else { return false }
        return !preview.plan.options.isEmpty
    }

    func isRepairCandidate(_ issue: KnowledgeIndex.Issue) -> Bool {
        switch issue.kind {
        case .changedCopy, .ambiguous: return true
        case .missingLink, .missingHeading, .gap, .clarification:
            return checkedChanges?.contains(issue) == true
        default: return false
        }
    }

    func repairID(for issue: KnowledgeIndex.Issue) -> UUID? {
        guard isRepairCandidate(issue) else { return nil }
        return checkedChanges?.id ?? snapshot?.generation
    }

    private func repairReport(for issue: KnowledgeIndex.Issue) -> KnowledgeIntegrity? {
        guard let snapshot, isRepairCandidate(issue) else { return nil }
        if let changes = checkedChanges, changes.contains(issue) {
            return changes.report
        }
        return KnowledgeIntegrity.review(issue, in: snapshot)
    }

    func conflict(for issue: KnowledgeIndex.Issue) -> Bool {
        issue.conflictingValues != nil
    }

    func decisionSummary(for issue: KnowledgeIndex.Issue) -> String? {
        guard let values = issue.conflictingValues, let peer = issue.related.first else { return nil }
        let sameFileName = issue.source.url.lastPathComponent == peer.url.lastPathComponent
        func source(_ row: RelatedPassage) -> String {
            guard sameFileName else { return row.url.lastPathComponent }
            guard let line = row.sourceLine else { return path(row) }
            return path(row) + " · " + proposalReviewString("line", line)
        }
        if case .ready(let preview) = repairs[issue.fingerprint], let change = preview.plan.restoration {
            if change.source.sameSource(as: issue.source), change.previous.quote == peer.quote {
                return integrityAction("changedValue", source(issue.source), values.peer, values.source, source(peer))
            }
            if change.source.sameSource(as: peer), change.previous.quote == issue.source.quote {
                return integrityAction("changedValue", source(peer), values.source, values.peer, source(issue.source))
            }
        }
        return integrityAction("conflict", source(issue.source), values.source, source(peer), values.peer)
    }

    var canOpenDraft: Bool {
        guard let owner, owner.writingSessions != nil else { return false }
        return owner.reviewDestination != .history && !owner.reviewDestination.isReview
    }

    func decision(for issue: KnowledgeIndex.Issue) -> IntegrityRepairPreview? {
        guard canOpenDraft, case .ready(let preview) = repairs[issue.fingerprint], !preview.plan.options.isEmpty
        else { return nil }
        return preview
    }

    func openDrafts(_ preview: IntegrityRepairPreview) {
        let issue = preview.plan.issue
        guard authorized, isSelected(issue), decision(for: issue) === preview, preview.canApply else { return }
        owner?.reviewIntegrityFix(preview)
    }

    func prepareRepair(for issue: KnowledgeIndex.Issue) async {
        let key = issue.fingerprint
        guard !Task.isCancelled, let id = repairID(for: issue), authorized, visible else { return }
        // The review owns a single request per finding, even if resizing or
        // revisiting the detail recreates the SwiftUI task while it is running.
        let request: Task<IntegrityRepair?, Never>
        switch repairs[key] {
        case .ready: return
        case .preparing(let task): request = task
        case nil:
            guard let report = repairReport(for: issue) else { return }
            request = Task { [preparation] in await preparation.plan(for: issue, report: report) }
            repairs[key] = .preparing(request)
        }
        let result = await request.value
        guard case .preparing(request) = repairs[key] else { return }
        guard let plan = result, repairID(for: issue) == id, visible, authorized else {
            repairs[key] = nil
            return
        }
        repairs[key] = .ready(IntegrityRepairPreview(plan: plan, restoring: pendingInputs.removeValue(forKey: key)))
    }

    func savedPrivateQuestion() {
        feedback = .privateSaved
    }

    func openQuestion(_ record: TeamQuestion) {
        guard visible, authorized, owner?.window?.attachedSheet == nil else { return }
        owner?.reviewTeamQuestion(record)
    }

    func isSelected(_ issue: KnowledgeIndex.Issue) -> Bool {
        visible && selection == issue.id
            && reviewEvidence.contains { $0.id == issue.id && $0.fingerprint == issue.fingerprint }
    }

    func act(on issue: KnowledgeIndex.Issue, ask: Bool = false) {
        guard visible, authorized, let owner, owner.window?.attachedSheet == nil,
            isSelected(issue), let snapshot
        else { return }
        // Inline previews can only be accepted by their explicit draft action.
        guard ask || (!preparingOptions(issue) && decision(for: issue) == nil) else { return }
        if ask || isRepairCandidate(issue) || snapshot.team.status(for: issue) != nil {
            owner.reviewTeamQuestion(issue)
        } else if let fix = correction(for: issue) {
            let input = input(for: issue)
            let mode = input.mode
            let wording = mode == .adjusting ? input.wording : fix.replacement
            guard canOpenDraft, mode == .initial || mode == .adjusting,
                fix.change.canUseWording(wording), wording.utf8.count <= ReaderFileData.markdownLimit
            else { return }
            owner.inspectChange(fix.change, wording: wording) { [weak self] in
                guard let self else { return false }
                return self.authorized && self.isSelected(issue) && self.canOpenDraft
                    && self.inlineInputs[issue.fingerprint] === input && input.mode == mode
                    && (mode != .adjusting || input.wording.utf8.elementsEqual(wording.utf8))
                    && self.snapshot?.team.status(for: issue) == nil
            }
        } else if issue.kind == .task || issue.kind.isBroken {
            visit(issue, passage: issue.source, explore: false)
        } else {
            owner.reviewTeamQuestion(issue)
        }
    }

    func amendment(for item: KnowledgeIndex.Issue) -> FolderAmendment? {
        guard canOpenDraft, owner?.reviewDestination == .local, let snapshot,
            !preparingOptions(item), decision(for: item) == nil,
            snapshot.team.status(for: item) == nil
        else { return nil }
        return FolderAmendment(item, in: snapshot)
    }

    /// Reconcile the complete finding, including the header of a table or
    /// passages referenced by a task. Stop, Back and a changed result all
    /// revoke a pending submission before opening an editor.
    func apply(_ amendment: FolderAmendment, complete: Bool = false) {
        let item = amendment.item
        guard authorized, isSelected(item), !checking, !checkingPassage,
            let owner, let identity, let host = owner.window, host.isVisible, host.attachedSheet == nil,
            let sessions = owner.writingSessions, self.amendment(for: item) != nil
        else { return }
        let input = input(for: item)
        let mode = input.mode
        guard !complete || (item.kind == .task && mode == .initial) else { return }
        let response = complete ? FolderAmendment.Response(done: true) : input.response
        guard amendment.replacement(for: response) != nil else { return }
        let session = owner.knowledgeSession
        cancelVisit()
        let expected = visitID
        checkingPassage = true
        feedback = nil
        visitTask = Task { [weak self, root] in
            let prepared: [IntegrityRepair.Prepared]?
            do {
                let latest = try await session.reconcile(root, authorizedBy: identity)
                try Task.checkCancellation()
                let check = Task.detached(priority: .userInitiated) {
                    try amendment.prepare(response, in: latest)
                }
                prepared = try await withTaskCancellationHandler(
                    operation: { try await check.value }, onCancel: { check.cancel() })
            } catch {
                prepared = nil
            }
            guard let self, self.visitID == expected, !Task.isCancelled else { return }
            self.checkingPassage = false
            self.visitTask = nil
            guard self.authorized, self.isSelected(item), self.amendment(for: item) != nil,
                owner.knowledgeSession === session, owner.writingSessions === sessions,
                owner.window === host, host.isVisible, host.attachedSheet == nil,
                self.inlineInputs[item.fingerprint] === input, input.mode == mode,
                complete || input.response == response
            else { return }
            do {
                guard let prepared else { throw MarkdownDraft.Failure.conflict }
                try IntegrityRepair.open(
                    prepared, from: owner, sessions: sessions, root: root, passages: [item.source] + item.related)
                input.reset()
            } catch {
                self.feedback = .changed
                self.refresh(background: true)
            }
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
        guard filter != .integrity, let index = issues.firstIndex(where: { $0.fingerprint == item.fingerprint }) else {
            return
        }
        deferred.insert(item.fingerprint)
        position = issues.isEmpty ? nil : issues[min(index, issues.count - 1)].id
        selection = nil
    }
    func reset() {
        deferred.removeAll()
        selection = nil
    }

    func path(_ passage: RelatedPassage) -> String {
        passage.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
    }

    func activate(_ destination: Destination) {
        guard !visible else { return open(destination) }
        visible = true
        // Published emits its current report synchronously. Apply it first
        // and start only the scan requested by the destination below.
        let session = owner?.integritySession
        pendingSave = nil
        if integrity?.outgoing != true, integrity != nil || session?.report != nil,
            integrity?.report.hasSameInputs(as: session?.report) != true
        {
            integrity = session?.report.map { FolderIntegrity($0, outgoing: false) }
            if integrity == nil && filter == .integrity { filter = .all }
        }
        saveObservation = session?.$report.dropFirst().sink { [weak self] report in
            guard let self, self.visible, self.authorized, self.integrity?.outgoing != true else { return }
            guard let report, report.index.root == self.root else {
                self.integrity = nil
                if self.filter == .integrity { self.filter = .all }
                self.refresh(delayed: true)
                return
            }
            if (self.pendingSave ?? self.integrity)?.report.hasSameInputs(as: report) == true { return }
            self.pendingSave = FolderIntegrity(report, outgoing: false)
            self.refresh(background: true)
        }
        events = ProjectEvents(root) { [weak self] in self?.refresh(delayed: true) }
        monitor = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.refresh(delayed: true) } }
        open(destination)
    }

    func pause() {
        saveObservation = nil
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
        feedback = .stopped
    }

    private func cancelVisit() {
        visitID = UUID()
        visitTask?.cancel()
        visitTask = nil
        if checkingPassage { checkingPassage = false }
    }

    private func cancelScan() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        if checking { checking = false }
        if checked != 0 { checked = 0 }
        pending = false
    }

    private func reconcileSelection(in next: KnowledgeIndex, changes: FolderIntegrity?) {
        guard let id = selection else { return }
        let old = reviewEvidence.first { $0.id == id }
        let evidence = filter == .integrity ? changes?.issues ?? [] : next.issues
        if let old, evidence.contains(where: { $0.id == id && $0.fingerprint == old.fingerprint }) { return }
        selection = nil
        if let old, old.kind == .clarification,
            let fix = snapshot?.fixes.first(where: { $0.source.sameSource(as: old.source) }), next.confirms(fix)
        {
            feedback = .verified(fix.replacement)
        } else {
            feedback = .rechecked
        }
    }

    func updateChanges(_ paths: Set<String>) {
        let all = paths.union(recentEdits)
        let affected = snapshot?.affected(by: all) ?? all
        if changed != affected { changed = affected }
    }

    func refresh(
        delayed: Bool = false, action: KnowledgeWindow.Action = .refresh, background: Bool = false
    ) {
        guard visible else { return }
        guard authorized else {
            invalidate()
            return
        }
        if action == .more, filter == .integrity { filter = .all }
        if delayed && worker != nil {
            pending = true
            return
        }
        cancelScan()
        let token = generation
        let previous = snapshot
        // File events also arrive for unrelated paths. Revalidate quietly
        // while a report is on screen, keeping explicit scans cancellable.
        let foreground = (!delayed && !background) || previous == nil
        if foreground {
            if feedback != nil { feedback = nil }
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
            let progress: @Sendable (Int) -> Void = { [weak self] count in
                guard foreground else { return }
                Task { @MainActor in
                    guard let self, self.generation == token, self.checking else { return }
                    if count > self.checked { self.checked = count }
                }
            }
            let displayed = self?.integrity
            let focus = self?.pendingSave ?? displayed
            let result: Result<(KnowledgeIndex, FolderIntegrity?), Error>
            do {
                let current = try await session.reconcile(
                    root, authorizedBy: identity, action: action, progress: progress)
                let checked = try await focus?.rechecked(with: current)
                result = .success((current, checked))
            } catch {
                result = .failure(error)
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            if self.checking { self.checking = false }
            self.worker = nil
            guard let owner = self.owner, self.authorized else {
                self.invalidate()
                return
            }
            switch result {
            case .success(let (next, rechecked)):
                let changes = self.integrity?.id == displayed?.id ? rechecked : self.integrity
                self.present(next, changes: changes, replacing: focus, owner: owner)
            case .failure:
                // A failed refresh must not infer that a finding was resolved.
                // All actions revalidate their own sources before use.
                self.feedback = .failed
            }
            self.requestedQuestion = nil
            if self.pending { self.refresh(delayed: true) }
        }
    }

    private func present(
        _ next: KnowledgeIndex, changes: FolderIntegrity?, replacing prior: FolderIntegrity?, owner: ReaderWindow
    ) {
        if feedback == .failed { feedback = nil }
        reconcileSelection(in: next, changes: changes)
        if snapshot?.generation != next.generation {
            recentEdits = next.edits(since: snapshot)
            deferred.formIntersection(next.issues.map(\.fingerprint))
            snapshot = next
        }
        if integrity?.id != changes?.id {
            integrity = changes
            if let changes, let prior, !prior.outgoing,
                changes.report.index.window == prior.report.baseline.window,
                changes.report.index.generation != prior.report.index.generation
            {
                owner.integritySession.reconciled(changes.report, replacing: prior.report)
            }
        }
        if !pendingInputs.isEmpty || !inlineInputs.isEmpty {
            let current = Set(next.issues.map(\.fingerprint)).union(changes?.issues.map(\.fingerprint) ?? [])
            pendingInputs = pendingInputs.filter { current.contains($0.key) }
            inlineInputs = inlineInputs.filter { current.contains($0.key) }
        }
        updateChanges(Set(owner.changedFiles.keys))
        guard let record = requestedQuestion, filter == .team else { return }
        if let current = next.team.records.first(where: { $0.file == record.file && $0.bytes == record.bytes }) {
            openQuestion(current)
        } else {
            feedback = .rechecked
        }
    }

    func visit(_ item: KnowledgeIndex.Issue, passage: RelatedPassage, explore: Bool) {
        guard visible, authorized, let owner, owner.window?.attachedSheet == nil,
            reviewEvidence.contains(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }),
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
                self.reviewEvidence.contains(where: { $0.fingerprint == item.fingerprint }),
                let owner = self.owner, owner.knowledgeRoot == root, owner.window?.attachedSheet == nil
            else { return }
            guard valid, let target = owner.onOpenSourceTab?(passage.url), target !== owner,
                target.openedProjectRoot == owner.openedProjectRoot,
                target.showKnowledgeSource(
                    passage, explore: explore, related: item.related,
                    needsRanking: item.kind == .task)
            else {
                self.feedback = .changed
                return
            }
            target.rememberPassageReturn(to: owner) { [weak self] in
                guard let self else { return }
                if self.visible { self.refresh(delayed: true) } else { self.owner?.relatedPassages.resumeWorkspace() }
            }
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
        openFolderReview(.review)
    }

    func showIntegrity(_ report: KnowledgeIntegrity, outgoing: Bool = false) {
        guard report.index.root == knowledgeRoot else { return }
        openFolderReview(.changes(report, outgoing: outgoing))
    }

    func showFolderQuestions(_ record: TeamQuestion? = nil) {
        openFolderReview(.questions(record))
    }

    private func openFolderReview(_ destination: FolderReview.Destination) {
        guard window?.attachedSheet == nil, let root = knowledgeRoot else { return }
        func show(in target: ReaderWindow) {
            target.relatedPassages.showFolder(root, destination: destination)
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
