import ReaderRendering
import SwiftUI

/// Only the local review owns this link. Comment text never becomes part of
/// a provider finding or an assistant message.
struct FindingComment {
    let store: ReviewStore
    var note: ReviewNote
    let passage: AssistantEvidence
}

/// The host keeps one overview per source revision and assistant. Review state
/// is private to this view of the findings and never changes a Markdown task.
@MainActor
final class AssistantOverview: ObservableObject {
    enum Action: Equatable {
        case show(AssistantEvidence)
        case history(AssistantEvidence, Bool)
        case compare([AssistantEvidence])
        case comment(AssistantEvidence, String)
        case editComment(Int)
        case replace(AssistantEvidence, String)
        case explain(AssistantEvidence)
        case reply(AssistantFindings.Item)
        case suggest(AssistantFindings.Item)
    }

    struct ProposalCheck {
        let requiresPull: Bool
        let validate: PullDecisionReview.Check
        var comments: [CommentItem] = []
    }
    var decisionChecks = [UUID: ProposalCheck]()
    var canReviewPullDecision: (() -> Bool)?

    func canReviewEdit(at index: Int) -> Bool {
        guard findings.items.indices.contains(index) else { return false }
        let item = findings.items[index]
        if let batch = item.proposalBatch, decisionChecks[batch]?.requiresPull == true {
            return canReviewPullDecision?() == true
        }
        return canEdit
    }

    enum Status {
        case reviewed, dismissed, commented, draftOpened

        var outcome: (label: String, symbol: String) {
            switch self {
            case .reviewed: (overviewString("reviewed"), "checkmark.circle")
            case .dismissed: (overviewString("dismissed"), "minus.circle")
            case .commented: (briefString("commentSaved"), "bubble.left.fill")
            case .draftOpened: (briefString("draftOpened"), "square.and.pencil")
            }
        }
    }

    nonisolated static var instructions: String { overviewString("instructions") }

    @Published var stale = false {
        didSet {
            guard stale != oldValue else { return }
            if stale { clearKnowledgeFixes() }
            checkHistory()
            onChange?()
        }
    }
    /// Identical open tabs can await the same immutable result. Replacing
    /// the last observer cancels its scan without invalidating another tab.
    private final class Scan {
        let task: Task<AssistantFindings, Never>
        init(_ calculate: @escaping @Sendable () -> AssistantFindings) {
            task = Task.detached(priority: .userInitiated) { calculate() }
        }
        deinit { task.cancel() }
    }

    private var scan: Scan?
    @Published private(set) var loading = false
    @Published var canEdit = false
    @Published var canRequestSuggestions = true
    @Published var briefBusy = false
    @Published var linkedPages = [String]()
    var onCheckLink: ((String) -> Void)?
    // When the inspector switches to Outline or Notes, keep the same
    // request reachable from the already-open findings in this window.
    enum BriefStatus: Equatable {
        case working(String, request: UUID)
        case notice(String)
    }
    @Published var briefStatus: BriefStatus?
    var onBriefStatus: ((BriefStatus) -> Void)?
    var presentCanvas: ((EvidencePages) -> Bool)?
    @Published var composingReply = false
    var onResumeReply: (() -> Void)?
    var grouped = false
    var isDiff = false
    private var choseFinding = false

    /// A cited summary may occupy source index zero but appear below every
    /// action. Start with the first open row in reading order. Late evidence
    /// must never move a selection made by the reader.
    private func selectFirstOpenGroup() {
        guard grouped, !choseFinding, !composingReply else { return }
        let order = brief.order
        guard let first = order.first(where: isOpen) ?? order.first(where: { status[$0] == nil }) else { return }
        if selection != first { selection = first }
    }
    weak var timeline: TimelineController? {
        didSet { if oldValue !== timeline { checkHistory() } }
    }
    private var historyTask: Task<Void, Never>?
    @Published private var traceable = Set<NSRange>()

    var knowledgeTask: Task<Void, Never>?
    // Only provider analyses may start the additional project lookup.
    var requestedReviewActions = false
    @Published private(set) var knowledgeFixes = [Int: KnowledgeFix]()
    @Published var comparisonActions: [Int: EvidenceAction] = [:]
    @Published var fixActionTitle: String?
    var onKnowledgeFix: ((KnowledgeFix, RelatedPassage?) -> Void)?
    var suggestionDecisions = [Int: SuggestionDecision]()
    var onOpenReviewedDraft: ((KnowledgeFix) -> Void)?

    /// Multiple model tags may raise the same missing unit. Keep one review
    /// action at the highest priority and retain the original answer in chat.
    func attachKnowledgeFixes(_ matches: [Int: KnowledgeFix]) {
        guard !matches.isEmpty else { return }
        var assigned = [NSRange: Int]()
        var unique = [Int: KnowledgeFix]()
        var next = findings
        next.items.removeAll(keepingCapacity: true)
        var retained = [Int: Status]()
        var links = [Int: FindingComment]()
        var position = 0
        for (index, item) in findings.items.enumerated() {
            let newIndex = next.items.count
            if let fix = matches[index] {
                if let original = assigned[fix.source.range], comments[index] == nil {
                    if index == selection { position = original }
                    continue
                }
                assigned[fix.source.range] = newIndex
                unique[newIndex] = fix
            }
            if index == selection { position = newIndex }
            retained[newIndex] = status[index]
            links[newIndex] = comments[index]
            next.items.append(item)
        }
        if next.items.count != findings.items.count {
            revision = UUID()
            selection = position
            status = retained
            comments = links
            justCommented = nil
            findings = next
        }
        knowledgeFixes = unique
        selectFirstOpenGroup()
        onChange?()
    }

    func inspectKnowledgeFix(at index: Int, revision: UUID, passage: RelatedPassage? = nil) {
        guard self.revision == revision, !stale, status[index] == nil, let fix = knowledgeFixes[index] else { return }
        if let passage, passage.sameSource(as: fix.source) {
            perform(.show, at: index, revision: revision)
        } else if passage == nil || passage?.sameSource(as: fix.evidence) == true {
            onKnowledgeFix?(fix, passage)
        }
    }

    func approveCanvasDraft(_ preview: KnowledgeFix, at index: Int, revision: UUID) {
        guard self.revision == revision, !stale, !briefBusy, status[index] == nil,
            let fix = knowledgeFixes[index], fix.matches(preview)
        else { return }
        onOpenReviewedDraft?(fix)
    }

    func completedItems() async -> [AssistantFindings.Item] {
        if let scan { return await scan.task.value.items }
        return findings.items
    }

    func clearKnowledgeFixes() {
        knowledgeTask?.cancel()
        knowledgeTask = nil
        if !comparisonActions.isEmpty { comparisonActions.removeAll() }
        if fixActionTitle != nil { fixActionTitle = nil }
        onKnowledgeFix = nil
        suggestionDecisions.removeAll()
        onOpenReviewedDraft = nil
        if !knowledgeFixes.isEmpty { knowledgeFixes = [:] }
    }

    deinit {
        historyTask?.cancel()
        knowledgeTask?.cancel()
    }

    func hasHistory(_ item: AssistantFindings.Item) -> Bool {
        guard !stale, item.evidence.count == 1, let passage = item.evidence.first else { return false }
        return traceable.contains(passage.sourceRange)
    }

    /// Check the visible citations against one immutable document history.
    /// Publish once so the list doesn't re-render for every eligible citation.
    private func checkHistory() {
        historyTask?.cancel()
        if !traceable.isEmpty { traceable = [] }
        guard !stale, let timeline else { return }
        let ranges = visible.compactMap { index -> NSRange? in
            let evidence = findings.items[index].evidence
            return evidence.count == 1 ? evidence.first?.sourceRange : nil
        }
        guard !ranges.isEmpty else { return }
        historyTask = Task { [weak self, weak timeline] in
            guard !Task.isCancelled, let timeline else { return }
            let result = await timeline.traceable(Set(ranges))
            guard !Task.isCancelled, let self, self.timeline === timeline, result != traceable else { return }
            traceable = result
        }
    }
    @Published var canComment = false
    var revealsSourceOnActivation = false
    @Published private(set) var findings = AssistantFindings() {
        didSet {
            if !decisionChecks.isEmpty {
                let active = Set(findings.items.compactMap(\.proposalBatch))
                decisionChecks = decisionChecks.filter { active.contains($0.key) }
            }
            checkHistory()
        }
    }
    @Published private(set) var selection = 0
    @Published private(set) var status = [Int: Status]()
    @Published private(set) var comments = [Int: FindingComment]()
    @Published private(set) var justCommented: Int?

    func recordComment(_ link: FindingComment, at index: Int, revision: UUID) {
        guard !stale, revision == self.revision, visible.contains(index),
            findings.items[index].evidence.contains(link.passage), comments[index] == nil
        else { return }
        comments[index] = link
        guard status[index] == nil else { return }
        if selection == index {
            updateStatus([index], .commented, from: index)
            if selection != index { justCommented = index }
        } else {
            // A delayed save must not take focus away from the next decision.
            status[index] = .commented
            onChange?()
        }
    }

    func editComment(at index: Int, revision: UUID) {
        guard !stale, !briefBusy, revision == self.revision, canComment, comments[index] != nil else { return }
        onAction?(.editComment(index))
    }

    /// Reconcile by document and note ID, never by the selected words.
    /// A failed read is not proof of deletion.
    func refreshComments() {
        guard !comments.isEmpty else { return }
        var changed = false
        for group in Dictionary(grouping: comments, by: { $0.value.store.url }).values {
            guard let store = group.first?.value.store, let notes = try? store.load() else { continue }
            for (index, link) in group {
                if let note = notes.first(where: { $0.id == link.note.id }) {
                    guard note != link.note else { continue }
                    comments[index]?.note = note
                } else {
                    comments[index] = nil
                    if status[index] == .commented { status[index] = nil }
                    if justCommented == index { justCommented = nil }
                }
                changed = true
            }
        }
        if changed { onChange?() }
    }

    private var inherited = [String: Status]()
    private var judgments: [String: Status] {
        let keys = findings.items.compactMap(\.judgment)
        let groups = Dictionary(grouping: keys) { $0 }
        var result: [String: Status] = [:]
        for (index, disposition) in status where disposition == .reviewed || disposition == .dismissed {
            if let key = findings.items[index].judgment, groups[key]?.count == 1 { result[key] = disposition }
        }
        return result
    }

    func inheritJudgments(from previous: AssistantOverview) {
        guard !isAnalysis, !loading else { return }
        inherited = previous.judgments
    }

    private func settle(_ next: AssistantFindings) {
        let groups = Dictionary(grouping: next.items.compactMap(\.judgment)) { $0 }
        for (index, item) in next.items.enumerated() {
            if let key = item.judgment, groups[key]?.count == 1 { status[index] = inherited[key] }
        }
        inherited = [:]
        findings = next
        selectFirstOpenGroup()
    }

    private(set) var revision = UUID()
    private(set) var isAnalysis = false
    private(set) var fullAnalysis = false
    var onAction: ((Action) -> Void)?
    var onReview: ((Int) -> Void)?
    var onOpenDraft: ((Int) -> Void)?

    /// The expanded card already shows the complete single-file diff. Keep
    /// any choice, warning or team decision in the full approval flow.
    func canOpenDraft(at index: Int) -> Bool {
        guard grouped, onOpenDraft != nil, !stale, !briefBusy, selection == index, visible.contains(index),
            canReviewEdit(at: index), status[index] == nil
        else { return false }
        let item = findings.items[index]
        guard let batch = item.proposalBatch, decisionChecks[batch] == nil, item.unmatchedEdits.isEmpty,
            let quote = item.evidence.first, item.evidence.count == 1, let after = item.replacement,
            visible.allSatisfy({ $0 == index || findings.items[$0].proposalBatch != batch })
        else { return false }
        return !AssistantProposalReview.Hunk(
            id: index, heading: "", reason: item.text, before: quote.quote, after: after
        ).changesSeparator
    }

    func openDraft(at index: Int, revision: UUID) {
        guard self.revision == revision, canOpenDraft(at: index) else { return }
        onOpenDraft?(index)
    }
    private var chosen: Set<Int>?
    private(set) var chosenTopic: String?

    func approveSelection(_ review: AssistantProposalReview, dispatch: (Int) -> Void) {
        guard !stale, revision == review.revision else { return }
        let included = review.selected
        guard !included.isEmpty, included.allSatisfy({ status[$0] == nil && canReviewEdit(at: $0) }) else { return }
        chosen = included
        chosenTopic = CommentItem.topicName(review.commentTopic)
        defer { chosenTopic = nil }
        for anchor in review.anchors { dispatch(anchor) }
    }

    var onChange: (() -> Void)?

    /// Only data and local progress travel between tabs. The destination
    /// controller must bind fresh actions and grant its own editing rights.
    func copyForTab() -> AssistantOverview {
        let copy = AssistantOverview()
        // Never detach a discussion proposal from its mandatory checks.
        guard decisionChecks.isEmpty else { return copy }
        copy.isAnalysis = isAnalysis
        copy.requestedReviewActions = requestedReviewActions
        copy.fullAnalysis = fullAnalysis
        copy.findings = findings
        copy.selection = selection
        copy.choseFinding = choseFinding
        copy.status = status
        copy.comments = comments
        copy.inherited = inherited
        copy.stale = stale
        if let scan { copy.observe(scan) }
        return copy
    }

    var total: Int { findings.items.count }
    var remaining: Int { total - status.count }
    private func actionable(_ index: Int) -> Bool {
        (knowledgeFixes[index] != nil || findings.items[index].needsReview)
            && pendingProposal(for: findings.items[index]) == nil
    }

    var aiTotal: Int { isAnalysis ? visible.count(where: actionable) : 0 }
    private var reviewOrder: [Int] { grouped ? brief.order : Array(visible) }

    func isOpen(_ index: Int) -> Bool {
        visible.contains(index) && status[index] == nil && actionable(index)
    }

    func pendingProposal(for item: AssistantFindings.Item) -> Int? {
        guard item.suggestedResolution != nil else { return nil }
        return findings.items.indices.first {
            guard let batch = findings.items[$0].proposalBatch else { return false }
            return item.addresses(batch) && status[$0] == nil
        }
    }
    var openInterpretations: [String] {
        isAnalysis ? reviewOrder.filter(isOpen).map { findings.items[$0].text } : []
    }
    var aiRemaining: Int { isAnalysis ? visible.count(where: isOpen) : 0 }
    var openCountLabel: String {
        guard !stale, !loading, aiTotal > 0 else { return "" }
        return String(format: briefString("openCount"), aiRemaining)
    }

    /// Only risks, questions, tasks and edits count toward review progress.
    /// When the answer is entirely informational the reader can still step
    /// through the context without manufacturing an issue count.
    var nextOpen: Int? { nextOpen(after: selection) }
    var previousOpen: Int? { nextOpen(after: selection, previous: true) }

    func stepOpen(previous: Bool, revision: UUID) {
        guard !briefBusy, revision == self.revision, let next = nextOpen(after: selection, previous: previous) else {
            return
        }
        go(to: next)
    }

    private func nextOpen(after index: Int, previous: Bool = false) -> Int? {
        guard !stale, !loading else { return nil }
        let factsOnly = aiTotal == 0
        let order = reviewOrder
        let available: (Int) -> Bool = { factsOnly ? self.status[$0] == nil : self.isOpen($0) }
        if previous { return nextReviewItem(in: order.reversed(), after: index, isOpen: available) }
        return nextReviewItem(in: order, after: index, isOpen: available)
    }
    var progress: String {
        if stale { return overviewString("stale") }
        if loading { return overviewString("loading") }
        let label: String
        if isAnalysis && aiTotal > 0 {
            label = String(format: overviewString("progress"), selection + 1, total, aiRemaining)
        } else if total > 1 {
            label = String(format: overviewString("position"), selection + 1, total)
        } else {
            return findings.partial ? overviewString("partial") : ""
        }
        return findings.partial ? label + " · " + overviewString("partial") : label
    }

    func chosenIndices(for passage: AssistantEvidence) -> Set<Int> {
        let batch = proposalIndices(for: passage)
        if !batch.isEmpty { return batch }
        // Inline fixes have no batch. Only the exact activated row can be
        // completed, even when two findings quote the same passage.
        guard !stale, isOpen(selection) else { return [] }
        let item = findings.items[selection]
        guard !item.isProposal, item.evidence == [passage], item.replacement != nil else { return [] }
        return [selection]
    }

    /// Only combine open proposals from the same answer and file. Matching
    /// original text alone could include a different file or an older answer.
    private func proposalIndices(for passage: AssistantEvidence) -> Set<Int> {
        guard !stale,
            let index = findings.items.firstIndex(where: { $0.isProposal && $0.evidence.first == passage }),
            status[index] == nil, let batch = findings.items[index].proposalBatch
        else { return [] }
        let file = findings.fileLabel(for: passage)
        return Set(
            visible.filter { offset in
                let item = findings.items[offset]
                guard item.proposalBatch == batch, status[offset] == nil,
                    chosen == nil || chosen?.contains(offset) == true, let evidence = item.evidence.first,
                    findings.fileLabel(for: evidence) == file
                else { return false }
                return true
            })
    }

    func proposals(for passage: AssistantEvidence) -> [AssistantFindings.Item] {
        proposalIndices(for: passage).sorted().map { findings.items[$0] }
    }

    func resume(_ remaining: AssistantFindings) {
        guard !isAnalysis, !remaining.items.isEmpty else { return }
        clearKnowledgeFixes()
        revision = UUID()
        isAnalysis = true
        findings = remaining
        onChange?()
    }

    /// Add suggestions to this exact revision without clearing
    /// unrelated findings, checkmarks, or the document's original overview.
    func reviewProposals(
        _ turn: AssistantConversation.Turn, source: String, project: AssistantProject?, partial: Bool,
        origin: (revision: UUID, index: Int)? = nil
    ) {
        guard !stale, !turn.proposals.isEmpty else { return }
        var next = AssistantFindings.analysis(turn, source: source, project: project)
        guard !next.items.isEmpty else { return }
        var replacements = IndexSet()
        for item in next.items {
            guard let span = item.evidence.first?.sourceRange else { continue }
            replacements.insert(integersIn: span.location..<NSMaxRange(span))
        }
        var retained = [Int: Status]()
        var links = [Int: FindingComment]()
        next.partial = next.partial || partial || findings.partial
        if !findings.summary.isEmpty, findings.items.contains(where: { !$0.isProposal }) {
            next.summary = findings.summary
        }
        for (index, item) in findings.items.enumerated() {
            if item.isProposal, let range = item.evidence.first?.sourceRange,
                replacements.intersects(integersIn: range.location..<NSMaxRange(range))
            {
                continue
            }
            var retainedItem = item
            if let origin, origin.revision == revision, origin.index == index,
                item.acceptsReply, let batch = next.items.first?.proposalBatch
            {
                if let previous = item.suggestedResolution {
                    retainedItem.previousResolutionBatches.insert(previous)
                }
                retainedItem.suggestedResolution = batch
            }
            retained[next.items.count] = status[index]
            links[next.items.count] = comments[index]
            next.append(retainedItem, from: findings)
        }
        chosen = nil
        scan = nil
        clearKnowledgeFixes()
        revision = UUID()
        loading = false
        isAnalysis = true
        selection = 0
        choseFinding = false
        status = retained
        comments = links
        justCommented = nil
        findings = next
        onChange?()
    }

    func load(
        source: String, turn: AssistantConversation.Turn, partial: Bool = false,
        project: AssistantProject? = nil,
        background: Bool = false
    ) {
        chosen = nil
        scan = nil
        clearKnowledgeFixes()
        revision = UUID()
        isAnalysis = true
        requestedReviewActions = false
        fullAnalysis = !partial && project == nil
        if !status.isEmpty { inherited = judgments }
        status.removeAll()
        comments.removeAll()
        justCommented = nil
        selection = 0
        choseFinding = false
        stale = false
        let calculate: @Sendable () -> AssistantFindings = { [isDiff] in
            var next = AssistantFindings.analysis(turn, source: source, project: project, isDiff: isDiff)
            // A cited opening sentence has its own source controls. Keep it
            // above the queue just like a summary without references.
            let lead = next.items.first?.kind == .interpretation && next.summary.isEmpty ? 1 : 0
            next.items[lead...].sort { $0.kind.priority < $1.kind.priority }
            next.partial = next.partial || partial
            return next
        }
        if background, max(source.utf8.count, turn.answer.utf8.count) > 16 * 1024 {
            findings = AssistantFindings()
            observe(Scan(calculate))
        } else {
            loading = false
            settle(calculate())
        }
        onChange?()
    }

    private func observe(_ pending: Scan) {
        scan = pending
        loading = true
        let task = pending.task
        let token = revision
        Task { [weak self] in
            let result = await task.value
            guard let self, self.revision == token, !task.isCancelled else { return }
            self.scan = nil
            self.settle(result)
            self.loading = false
            self.onChange?()
        }
    }

    var visible: Range<Int> { findings.items.indices }

    func go(to index: Int) {
        guard findings.items.indices.contains(index) else { return }
        justCommented = nil
        choseFinding = true
        selection = index
        onChange?()
    }

    /// Only a single, verified passage in the current document can follow
    /// the card. Opening another file or inspecting a proposal stays explicit.
    func revealsSource(at index: Int) -> Bool {
        guard revealsSourceOnActivation, !stale, status[index] == nil,
            findings.items.indices.contains(index)
        else { return false }
        let item = findings.items[index]
        guard !item.isProposal, item.evidence.count == 1, let passage = item.evidence.first else { return false }
        return findings.fileLabel(for: passage) == nil
    }

    func activate(_ index: Int, revision: UUID) {
        guard !stale, self.revision == revision else { return }
        if revealsSource(at: index) {
            perform(.show, at: index, revision: revision)
        } else {
            go(to: index)
        }
    }

    func mark(_ index: Int, _ value: Status?, revision: UUID) {
        guard !stale, !briefBusy, revision == self.revision, findings.items.indices.contains(index) else { return }
        chosen = nil
        updateStatus([index], value, from: index)
    }

    /// One notification per confirmed file. Keep the approved selection for
    /// other files still being validated against this same answer.
    func markDraftOpened(_ indices: Set<Int>, revision: UUID) {
        guard !stale, revision == self.revision, let first = indices.min(),
            indices.allSatisfy({ visible.contains($0) && status[$0] == nil })
        else { return }
        updateStatus(indices, .draftOpened, from: indices.contains(selection) ? selection : first)
    }

    private func updateStatus(_ indices: Set<Int>, _ value: Status?, from index: Int) {
        var updated = status
        for offset in indices { updated[offset] = value }
        // A partial draft cannot settle the original question. Declining a
        // proposal makes the question actionable again when the batch ends.
        if let batch = findings.items[index].proposalBatch {
            for origin in visible where findings.items[origin].addresses(batch) {
                let edits = visible.filter { offset in
                    guard let proposed = findings.items[offset].proposalBatch else { return false }
                    return findings.items[origin].addresses(proposed)
                }
                guard edits.allSatisfy({ findings.items[$0].unmatchedEdits.isEmpty }) else { continue }
                let resolved = edits.allSatisfy { updated[$0] == .draftOpened }
                let wasResolved = edits.allSatisfy { status[$0] == .draftOpened }
                if resolved, updated[origin] == nil { updated[origin] = .reviewed }
                if wasResolved, !resolved, updated[origin] == .reviewed { updated[origin] = nil }
            }
        }
        status = updated
        // Move only the card. Activating a citation here would leave the
        // review, change the reader's selection or interrupt a drafted reply.
        go(to: value == nil ? index : (nextOpen(after: index) ?? index))
    }

    func canReply(to item: AssistantFindings.Item) -> Bool {
        item.acceptsReply
    }

    /// Reconstruct the action from the current card, even if a menu or
    /// disclosure was open across a context switch.
    enum Intent { case history, show, comment, compare, explain, propose, reply, suggest, adjust }

    func canSuggest(_ item: AssistantFindings.Item) -> Bool {
        canEdit && canRequestSuggestions && !composingReply && !briefBusy && item.acceptsReply
            && item.replacement == nil && !item.evidence.isEmpty && pendingProposal(for: item) == nil
    }

    func canAdjust(_ index: Int) -> Bool {
        guard canEdit, !stale, !briefBusy, !composingReply, status[index] == nil,
            findings.items.indices.contains(index)
        else { return false }
        if knowledgeFixes[index] != nil { return suggestionDecisions[index] != nil }
        let item = findings.items[index]
        // A team decision must retain its discussion checks and attribution.
        if let batch = item.proposalBatch, decisionChecks[batch] != nil { return false }
        return item.evidence.count == 1 && item.replacement != nil
    }

    func perform(_ intent: Intent, at index: Int, citation: Int = 0, revision: UUID) {
        guard !stale, revision == self.revision, findings.items.indices.contains(index) else { return }
        let item = findings.items[index]
        if intent == .reply || intent == .suggest || intent == .adjust {
            guard status[index] == nil, !briefBusy, !composingReply else { return }
            let action: Action
            if intent == .adjust {
                guard canAdjust(index) else { return }
                if let decision = suggestionDecisions[index] {
                    decision.customize(later: false)
                    return
                }
                guard let wording = item.replacement else { return }
                let context = [item.question, item.text, suggestionString("after"), wording]
                    .compactMap { $0 }.joined(separator: "\n")
                action = .reply(.init(kind: .question, text: context, evidence: item.evidence))
            } else {
                guard knowledgeFixes[index] == nil, canReply(to: item) else { return }
                guard intent != .suggest || canSuggest(item) else { return }
                action = intent == .suggest ? .suggest(item) : .reply(item)
            }
            go(to: index)
            if !stale, revision == self.revision, status[index] == nil { onAction?(action) }
            return
        }
        guard item.evidence.indices.contains(citation) else { return }
        let passage = item.evidence[citation]
        let action: Action
        switch intent {
        case .reply, .suggest, .adjust: return
        case .history:
            guard hasHistory(item) else { return }
            action = .history(passage, item.kind == .question)
        case .show: action = .show(passage)
        case .comment:
            guard canComment, !briefBusy, status[index] == nil else { return }
            if comments[index] != nil {
                editComment(at: index, revision: revision)
                return
            }
            let suggestion =
                item.kind != .task ? item.replacement.map { "\n\n" + suggestionString("after") + "\n" + $0 } ?? "" : ""
            action = .comment(passage, item.text + suggestion)
        case .compare:
            guard item.canCompare else { return }
            action = .compare(item.evidence)
        case .explain: action = .explain(passage)
        case .propose:
            guard status[index] == nil, knowledgeFixes[index] == nil, canReviewEdit(at: index), citation == 0,
                item.evidence.count == 1,
                let change = item.replacement
            else { return }
            action = .replace(passage, change)
        }
        go(to: index)
        if !stale, revision == self.revision { onAction?(action) }
    }
}

struct AssistantOverviewPane: View {
    private struct Focus: Equatable {
        let index: Int
        let status: AssistantOverview.Status?
    }

    @ObservedObject var model: AssistantOverview
    var briefContext: AssistantBriefContext?
    var returnToChat: (() -> Void)?

    // Appearance belongs to each mounted window. A detached inspector can
    // share this review, but must never override the visible tab's colors.
    private let ink = Color.primary
    private let detail = Color.secondary

    var body: some View {
        let items = model.findings.items
        let revision = model.revision
        let brief = briefContext.map { _ in model.displayedBrief }
        let focus = Focus(index: model.selection, status: model.status[model.selection])
        VStack(spacing: 0) {
            if let briefContext {
                AssistantBriefHeader(context: briefContext, model: model)
                if !model.stale, let index = model.justCommented, let link = model.comments[index] {
                    savedCommentNotice(link, index, revision)
                }
                if let status = model.briefStatus {
                    switch status {
                    case .working(let message, _):
                        ReviewActivityLine(message) { model.onBriefStatus?(status) }
                            .padding(ReaderChrome.gap)
                    case .notice(let message):
                        HStack {
                            Text(verbatim: message).font(.callout).fixedSize(horizontal: false, vertical: true)
                            Button(assistantString("Conversation")) { model.onBriefStatus?(status) }
                        }.padding(ReaderChrome.gap)
                    }
                }
            }
            GeometryReader { viewport in
                findingsList(width: viewport.size.width, items: items, revision: revision, brief: brief, focus: focus)
            }
        }
        .foregroundStyle(ink)
    }

    private func findingsList(
        width: CGFloat, items: [AssistantFindings.Item], revision: UUID, brief: AssistantBrief?, focus: Focus
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    if model.stale || model.findings.partial {
                        ReviewWarning(message: overviewString(model.stale ? "staleHint" : "partialHint"))
                            .font(.callout).padding(ReaderChrome.gap)
                    }
                    if !model.findings.summary.isEmpty {
                        Text(AssistantFindings.Item.formatted(model.findings.summary)).textSelection(.enabled)
                            .font(.system(size: 16)).lineSpacing(4)
                            .help(overviewString("verify"))
                            .foregroundStyle(ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, brief == nil ? ReaderChrome.gap : 0)
                            .padding(.vertical, ReaderChrome.gap)
                    }
                    if model.loading {
                        ReviewActivityLine(overviewString("loading")).padding(ReaderChrome.gap)
                    } else if model.total == 0 {
                        Text(overviewString("empty"))
                            .font(.callout).foregroundStyle(detail).padding(.horizontal, ReaderChrome.gap).padding(
                                .bottom, ReaderChrome.gap)
                    }
                    if let brief {
                        ForEach(brief.sections) { section in
                            HStack(alignment: .firstTextBaseline) {
                                Text(briefString(section.id.rawValue))
                                    .font(.system(size: 18, weight: .semibold))
                                Text(verbatim: String(section.indices.count))
                                    .font(.body).monospacedDigit().foregroundStyle(detail)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, ReaderChrome.inset)
                            ForEach(section.indices, id: \.self) { index in
                                row(index, item: items[index], revision: revision).id(index)
                            }
                        }
                    } else {
                        ForEach(model.visible, id: \.self) { index in
                            row(index, item: items[index], revision: revision).id(index)
                        }
                    }
                }
                .disabled(model.briefBusy)
                .padding(.vertical, ReaderChrome.gap)
                .padding(.horizontal, brief == nil ? 0 : ReaderChrome.inset)
                // The surrounding split view can shrink while the selected
                // card is mounted. Propose the real viewport to lazy rows.
                .frame(width: brief == nil ? width : min(820, width), alignment: .leading)
            }.onAppear {
                if focus.index != (brief?.order.first ?? 0) { proxy.scrollTo(focus.index, anchor: .top) }
            }.onChange(of: focus) { _, selected in
                // Closing the final finding or reopening it moves the
                // same index to another section. Keep its controls visible.
                proxy.scrollTo(selected.index, anchor: .top)
            }
        }.id(revision)
    }

    private func savedCommentNotice(_ link: FindingComment, _ index: Int, _ revision: UUID) -> some View {
        Button {
            guard model.revision == revision, model.comments[index]?.note.id == link.note.id else { return }
            model.go(to: index)
        } label: {
            HStack {
                Image(systemName: "bubble.left.fill").foregroundStyle(Color.accentColor)
                Text(verbatim: briefString("commentSaved")).fontWeight(.medium)
                Text(verbatim: link.note.comment).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
        }
        .buttonStyle(.plain).reviewHover()
        .help(model.findings.items[index].text)
        .padding(.horizontal, ReaderChrome.inset)
        .disabled(model.briefBusy)
    }

    private func findingLabel(_ item: AssistantFindings.Item, at index: Int) -> String {
        if model.knowledgeFixes[index] != nil { return localized("local.title", table: "AssistantClarity") }
        if item.isProposal {
            return item.evidence.first.flatMap { model.findings.fileLabel(for: $0) } ?? overviewString("proposedEdit")
        }
        return overviewString(item.kind.rawValue)
    }

    @ViewBuilder private func row(_ index: Int, item: AssistantFindings.Item, revision: UUID) -> some View {
        let marker = model.status[index]
        let fix = model.knowledgeFixes[index]
        let file = item.isProposal ? item.evidence.first.flatMap { model.findings.fileLabel(for: $0) } : nil
        let label = findingLabel(item, at: index)
        let title = fix.map { Text(verbatim: $0.replacement) } ?? Text(item.displayText)
        let tint = marker == nil ? item.kind.tint : detail
        let active = index == model.selection
        let icon = item.replacement != nil || fix != nil ? "pencil" : item.kind.symbol
        let link = model.comments[index]
        let outcome = marker?.outcome
        let symbol = outcome?.symbol ?? icon
        let state = outcome?.label ?? label
        let showsFindingAsTitle = briefContext != nil && fix == nil && marker == nil && !item.isProposal
        if !active {
            let context =
                briefContext == nil && model.revealsSource(at: index)
                ? overviewString("show") + " · " + label : state
            ReviewCardButton(
                title: file.map { Text(verbatim: $0 + " · " + item.text) } ?? title, context: context,
                symbol: symbol, tint: tint, outcome: marker == nil ? nil : state
            ) {
                guard model.revision == revision, !model.stale else { return }
                if briefContext != nil {
                    model.go(to: index)
                } else {
                    model.activate(index, revision: revision)
                }
            }.disabled(model.stale)
        } else {
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                HStack(alignment: .top, spacing: ReaderChrome.gap) {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 18, height: ReaderChrome.actionSize)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    if showsFindingAsTitle {
                        title.textSelection(.enabled).font(.system(size: 16, weight: .medium)).foregroundStyle(ink)
                            .lineSpacing(3).padding(.top, 4)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(state)
                            .font(.body.weight(.medium)).foregroundStyle(detail)
                            .frame(minHeight: ReaderChrome.actionSize)
                    }
                }
                if let fix, marker == nil {
                    let approve = { model.approveCanvasDraft(fix, at: index, revision: revision) }
                    let action =
                        model.fixActionTitle.map {
                            EvidenceAction(title: $0, symbol: "bubble.left", perform: approve)
                        } ?? ReviewDestination.local.action(approve)
                    Text(knowledgeFixString("check")).font(.system(size: 15)).fixedSize(
                        horizontal: false, vertical: true)
                    EvidencePages(
                        source: fix.source, related: [fix.evidence], suppliesDefinition: true, fix: fix,
                        onReview: { model.inspectKnowledgeFix(at: index, revision: revision) }, widget: true,
                        embedded: true, openDraft: approve, fixAction: action, presentCanvas: model.presentCanvas
                    ) { passage in
                        model.inspectKnowledgeFix(at: index, revision: revision, passage: passage)
                    }
                    passage(fix.evidence.quote)
                    ReviewPassage(text: fix.source.quote, added: false)
                    ReviewPassage(text: fix.replacement, added: true)
                    ReviewDisclosure(title: overviewString("interpretation")) {
                        Text(item.displayText).font(.system(size: 15)).lineSpacing(3)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    footer(item, index, revision) {
                        show(index, 0, revision)
                        Button(action.title, systemImage: action.symbol, action: action.perform)
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    if !showsFindingAsTitle && (marker == nil || link?.note.comment != item.text) {
                        title.textSelection(.enabled).lineLimit(marker == nil || link != nil ? nil : 1)
                            .font(.system(size: 15)).lineSpacing(3)
                            .foregroundStyle(marker == nil ? ink : detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let link {
                        if marker != .commented || link.note.comment != item.text { Divider() }
                        if marker != .commented {
                            Label(briefString("commentSaved"), systemImage: "bubble.left").foregroundStyle(.secondary)
                        }
                        passage(link.note.comment)
                        if let source = item.evidence.firstIndex(of: link.passage), item.evidence.count > 1 {
                            Button(String(format: overviewString("source"), link.passage.number), systemImage: "scope")
                            {
                                model.perform(.show, at: index, citation: source, revision: revision)
                            }.buttonStyle(.link)
                        }
                    }
                    if marker == nil, let project = briefContext?.project,
                        let pages = AssistantBrief.sourcePages(item, in: project)
                    {
                        sources(pages, item: item, project: project, index: index, revision: revision)
                    } else if marker == nil {
                        if item.evidence.isEmpty {
                            Label(overviewString("uncited"), systemImage: "questionmark.circle")
                                .font(.callout).foregroundStyle(detail)
                        }
                        ForEach(item.evidence.indices, id: \.self) { offset in
                            let quote = item.evidence[offset]
                            if !item.isProposal, let file = model.findings.fileLabel(for: quote) {
                                Text(verbatim: file).font(.callout.weight(.medium)).foregroundStyle(detail)
                            }
                            if item.replacement != nil {
                                ReviewPassage(text: quote.quote, added: false)
                            } else {
                                ReviewDisclosure(title: String(format: overviewString("source"), quote.number)) {
                                    passage(quote.quote)
                                    if item.evidence.count > 1 {
                                        ReviewCardActions {
                                            show(index, offset, revision)
                                        }
                                    }
                                }
                            }
                        }
                        if let proposed = item.replacement {
                            ReviewPassage(text: proposed, added: true)
                        }
                        footer(item, index, revision) { actions(item, index, revision) }
                    }
                }
                if marker != nil, !model.stale {
                    followUp(item, index, revision)
                }
            }.disabled(model.stale).reviewCard(selected: active && marker == nil)
        }
    }

    private func footer<Actions: View>(
        _ item: AssistantFindings.Item, _ index: Int, _ revision: UUID,
        @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        let marker = model.status[index]
        let label = findingLabel(item, at: index)
        let correction = item.replacement != nil || model.knowledgeFixes[index] != nil
        return ReviewCardFooter {
            actions()
            if marker == nil, let decision = model.suggestionDecisions[index] {
                Button(suggestionString("later"), systemImage: "bubble.left") {
                    decision.customize(later: true)
                }
            } else if model.canComment, model.comments[index] != nil {
                Button(reviewString("Edit Comment"), systemImage: "square.and.pencil") {
                    model.editComment(at: index, revision: revision)
                }
            } else if marker == nil, model.canComment, !item.evidence.isEmpty {
                commentAction(item, index, revision)
            }
        } status: {
            if correction && marker == nil {
                if model.canAdjust(index) {
                    Button(suggestionString("adjust"), systemImage: "pencil") {
                        model.perform(.adjust, at: index, revision: revision)
                    }
                }
                Button(suggestionString("decline"), systemImage: "xmark") {
                    model.mark(index, .dismissed, revision: revision)
                }
            } else if marker != nil, briefContext != nil {
                Button(reviewString("Reopen"), systemImage: "arrow.uturn.backward") {
                    model.mark(index, nil, revision: revision)
                }
            } else if briefContext != nil, !model.isOpen(index) {
                // Context can be inspected without adding another decision.
                historyButton(item, index, revision)
            } else {
                ReviewEntryControls(
                    context: label + " · " + item.text.prefix(96),
                    checked: Binding(
                        get: { model.status[index] == .reviewed },
                        set: { model.mark(index, $0 ? .reviewed : nil, revision: revision) }),
                    dismissed: marker == .dismissed,
                    toggleDismissal: {
                        model.mark(index, marker == .dismissed ? nil : .dismissed, revision: revision)
                    }
                ) {
                    historyButton(item, index, revision)
                }
            }
        }
    }

    @ViewBuilder private func historyButton(_ item: AssistantFindings.Item, _ index: Int, _ revision: UUID) -> some View
    {
        if model.hasHistory(item) {
            Button(
                timelineString(item.kind == .question ? "questionHistory" : "passageHistory"),
                systemImage: "clock.arrow.circlepath"
            ) {
                model.perform(.history, at: index, revision: revision)
            }
        }
    }

    @ViewBuilder private func followUp(_ item: AssistantFindings.Item, _ index: Int, _ revision: UUID) -> some View {
        let next = model.nextOpen
        if next == nil {
            Text(model.findings.partial ? overviewString("partialHint") : briefString("finished"))
                .font(.callout).foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
        }
        footer(item, index, revision) {
            if briefContext == nil, let next {
                Button(briefString("nextOpen"), systemImage: "arrow.forward") {
                    guard model.revision == revision, model.nextOpen == next else { return }
                    model.go(to: next)
                }
            }
            if item.evidence.count == 1 {
                show(index, 0, revision)
            } else if item.canCompare {
                Button(overviewString("compare")) { model.perform(.compare, at: index, revision: revision) }
            }
            if next == nil, briefContext == nil, let returnToChat {
                Button(assistantString("Conversation"), action: returnToChat)
            }
        }
    }

    @ViewBuilder private func sources(
        _ pages: [RelatedPassage], item: AssistantFindings.Item, project: AssistantProject, index: Int, revision: UUID
    ) -> some View {
        let reply = EvidenceAction(
            title: briefString(item.kind == .question ? "answer" : "clarify"), symbol: "arrowshape.turn.up.left"
        ) {
            model.perform(.reply, at: index, revision: revision)
        }
        EvidencePages(
            source: pages[0], related: Array(pages.dropFirst()),
            path: { passage in
                project.files.first(where: { $0.url == passage.url }).map { project.displayName($0) }
                    ?? passage.url.lastPathComponent
            },
            next: model.canReply(to: item) && !model.composingReply ? reply : nil, widget: true, embedded: true,
            presentCanvas: model.presentCanvas,
            onOpen: { passage in
                guard let offset = pages.firstIndex(where: { $0.sameSource(as: passage) }) else { return }
                model.perform(.show, at: index, citation: offset, revision: revision)
            })
        footer(item, index, revision) {
            if !item.canCompare {
                actions(item, index, revision)
            } else if model.canReply(to: item) {
                responseActions(item, index, revision)
            }
        }
    }

    @ViewBuilder private func commentAction(_ item: AssistantFindings.Item, _ index: Int, _ revision: UUID) -> some View
    {
        if item.evidence.count == 1 {
            Button(overviewString("comment"), systemImage: "bubble.left") {
                model.perform(.comment, at: index, revision: revision)
            }
        } else {
            Menu(overviewString("comment"), systemImage: "bubble.left") {
                ForEach(item.evidence.indices, id: \.self) { offset in
                    let quote = item.evidence[offset]
                    let source = String(format: overviewString("source"), quote.number)
                    let label = [source, model.findings.fileLabel(for: quote), quote.quote].compactMap { $0 }
                    Button(label.joined(separator: " · ")) {
                        model.perform(.comment, at: index, citation: offset, revision: revision)
                    }
                }
            }.fixedSize()
        }
    }

    private func passage(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 9).overlay(alignment: .leading) {
                Rectangle().fill(.tertiary).frame(width: 2)
            }
    }

    private func show(_ index: Int, _ offset: Int, _ revision: UUID) -> some View {
        Button(overviewString("show"), systemImage: "scope") {
            model.perform(.show, at: index, citation: offset, revision: revision)
        }
    }

    @ViewBuilder private func responseActions(_ item: AssistantFindings.Item, _ index: Int, _ revision: UUID)
        -> some View
    {
        let reply = Button(
            briefString(item.kind == .question ? "answer" : "clarify"), systemImage: "arrowshape.turn.up.left"
        ) {
            model.perform(.reply, at: index, revision: revision)
        }
        if model.composingReply {
            Button(briefString("resumeReply"), systemImage: "bubble.left.and.text.bubble.right") {
                guard model.revision == revision, model.composingReply else { return }
                model.onResumeReply?()
            }
        } else if let pending = model.pendingProposal(for: item) {
            Button(proposalReviewString("title"), systemImage: "doc.text.magnifyingglass") {
                guard revision == model.revision, model.pendingProposal(for: item) == pending else { return }
                if let review = model.onReview {
                    review(pending)
                } else {
                    model.go(to: pending)
                }
            }.buttonStyle(.borderedProminent)
        } else if model.canSuggest(item) {
            Button(assistantDecisionString("prepare"), systemImage: "sparkles") {
                model.perform(.suggest, at: index, revision: revision)
            }.buttonStyle(.borderedProminent)
            reply
        } else {
            reply.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private func actions(_ item: AssistantFindings.Item, _ index: Int, _ revision: UUID) -> some View {
        if item.evidence.count == 1 { show(index, 0, revision) }
        if item.canCompare {
            Button(overviewString("compare")) { model.perform(.compare, at: index, revision: revision) }
        }
        if item.kind == .diagram && !item.evidence.isEmpty {
            Button(overviewString("explain")) { model.perform(.explain, at: index, revision: revision) }
        } else if let action = model.comparisonActions[index] {
            Button(action.title, systemImage: action.symbol) {
                guard revision == model.revision, model.status[index] == nil else { return }
                action.perform()
            }
        } else if model.canReviewEdit(at: index) && item.replacement != nil {
            if briefContext != nil, model.canOpenDraft(at: index) {
                Button(proposalReviewString("draft"), systemImage: "square.and.pencil") {
                    model.openDraft(at: index, revision: revision)
                }.buttonStyle(.borderedProminent)
            } else if item.isProposal, let onReview = model.onReview {
                Button(proposalReviewString("title"), systemImage: "doc.text.magnifyingglass") {
                    guard revision == model.revision else { return }
                    onReview(index)
                }.buttonStyle(.borderedProminent)
            } else {
                Button(overviewString("fix"), systemImage: "square.and.pencil") {
                    model.perform(.propose, at: index, revision: revision)
                }.buttonStyle(.borderedProminent)
            }
        } else if model.canReply(to: item) {
            responseActions(item, index, revision)
        } else if briefContext != nil && item.evidence.count == 1 && !model.composingReply {
            Button(briefString("ask"), systemImage: "sparkles") {
                model.perform(.explain, at: index, revision: revision)
            }
        }
    }
}

extension AssistantFindings.Item {
    var displayText: AttributedString { Self.formatted(text) }

    /// Keep code and emphasis. Only our controls may open a location.
    static func formatted(_ text: String) -> AttributedString {
        guard
            var parsed = try? AttributedString(
                markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(text) }
        parsed.link = nil
        parsed.imageURL = nil
        return parsed
    }
}

extension AssistantFindings.Kind {
    fileprivate var priority: Int {
        switch self {
        case .risk, .conflict: 0
        case .question, .task: 1
        default: 2
        }
    }

    fileprivate var tint: Color {
        switch self {
        case .risk: .orange
        case .conflict: .red
        case .question: .accentColor
        case .task: .teal
        default: .secondary
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .risk: "exclamationmark.triangle"
        case .conflict: "arrow.left.arrow.right"
        case .task: "checklist"
        case .decision: "checkmark.seal"
        case .question: "questionmark.bubble"
        case .diagram: "point.3.connected.trianglepath.dotted"
        case .fact: "info.circle"
        case .interpretation: "sparkles"
        }
    }
}
