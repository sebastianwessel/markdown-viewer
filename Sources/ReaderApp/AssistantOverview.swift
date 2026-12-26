import ReaderRendering
import SwiftUI

/// The host keeps one overview per source revision and assistant. Review state
/// is private to this view of the findings and never changes a Markdown task.
@MainActor
final class AssistantOverview: ObservableObject {
    enum Action: Equatable {
        case show(AssistantEvidence)
        case history(AssistantEvidence, Bool)
        case compare([AssistantEvidence])
        case comment(AssistantEvidence, String)
        case replace(AssistantEvidence, String)
        case explain(AssistantEvidence)
        case reply(AssistantFindings.Item)
    }

    struct ProposalCheck {
        let requiresPull: Bool
        let validate: PullDecisionReview.Check
        var comments: [CommentItem] = []
    }
    var decisionChecks = [UUID: ProposalCheck]()

    enum Status { case reviewed, dismissed }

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
    @Published var dark = false
    @Published var canEdit = false
    @Published var briefBusy = false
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
    var grouped = false
    var isDiff = false
    private var choseFinding = false

    /// A cited summary may occupy source index zero but appear below every
    /// action. Start with the first open row in reading order. Late evidence
    /// must never move a selection made by the reader.
    private func selectFirstOpenGroup() {
        guard grouped, !choseFinding, !composingReply else { return }
        let order = brief.order
        guard let first = order.first(where: needsReview) ?? order.first(where: { status[$0] == nil }) else { return }
        if selection != first { selection = first }
    }
    weak var timeline: TimelineController? {
        didSet { if oldValue !== timeline { checkHistory() } }
    }
    private var historyTask: Task<Void, Never>?
    @Published private var traceable = Set<NSRange>()

    var knowledgeTask: Task<Void, Never>?
    // Prepared local reviews must never trigger a linked-file lookup.
    var requestedReviewActions = false
    @Published private(set) var knowledgeFixes = [Int: KnowledgeFix]()
    @Published var comparisonActions: [Int: EvidenceAction] = [:]
    @Published var fixActionTitle: String?
    var onKnowledgeFix: ((KnowledgeFix, RelatedPassage?) -> Void)?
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
        var position = 0
        for (index, item) in findings.items.enumerated() {
            let newIndex = next.items.count
            if let fix = matches[index] {
                if let original = assigned[fix.source.range] {
                    if index == selection { position = original }
                    continue
                }
                assigned[fix.source.range] = newIndex
                unique[newIndex] = fix
            }
            if index == selection { position = newIndex }
            retained[newIndex] = status[index]
            next.items.append(item)
        }
        if next.items.count != findings.items.count {
            revision = UUID()
            selection = position
            status = retained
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
    private var inherited = [String: Status]()
    private var judgments: [String: Status] {
        let keys = findings.items.compactMap(\.judgment)
        let groups = Dictionary(grouping: keys) { $0 }
        var result: [String: Status] = [:]
        for (index, disposition) in status {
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
    private var chosen: Set<Int>?
    private(set) var chosenTopic: String?

    func approveSelection(_ review: AssistantProposalReview, dispatch: (Int) -> Void) {
        guard canEdit, !stale, revision == review.revision else { return }
        let included = review.selected
        guard !included.isEmpty, included.allSatisfy({ status[$0] == nil }) else { return }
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
        copy.inherited = inherited
        copy.stale = stale
        if let scan { copy.observe(scan) }
        return copy
    }

    var total: Int { findings.items.count }
    var remaining: Int { total - status.count }
    var aiTotal: Int { isAnalysis ? findings.items.count { $0.needsReview } : 0 }
    private var reviewOrder: [Int] { grouped ? brief.order : Array(visible) }
    private func needsReview(_ index: Int) -> Bool {
        status[index] == nil && findings.items[index].needsReview
    }
    var openInterpretations: [String] {
        isAnalysis ? reviewOrder.filter(needsReview).map { findings.items[$0].text } : []
    }
    var aiRemaining: Int { isAnalysis ? visible.count(where: needsReview) : 0 }

    /// Only risks, questions, tasks and edits count toward review progress.
    /// When the answer is entirely informational the reader can still step
    /// through the context without manufacturing an issue count.
    var nextOpen: Int? { nextOpen(after: selection) }
    private func nextOpen(after index: Int) -> Int? {
        guard !stale, !loading else { return nil }
        let factsOnly = aiTotal == 0
        return nextReviewItem(in: reviewOrder, after: index) {
            factsOnly ? status[$0] == nil : needsReview($0)
        }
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

    /// Only combine open proposals from the same answer and file. Matching
    /// original text alone could include a different file or an older answer.
    func proposals(for passage: AssistantEvidence) -> [AssistantFindings.Item] {
        guard !stale,
            let index = findings.items.firstIndex(where: { $0.isProposal && $0.evidence.first == passage }),
            status[index] == nil, let batch = findings.items[index].proposalBatch
        else { return [] }
        let file = findings.fileLabel(for: passage)
        return findings.items.enumerated().compactMap { offset, item in
            guard item.proposalBatch == batch, status[offset] == nil,
                chosen == nil || chosen?.contains(offset) == true, let evidence = item.evidence.first,
                findings.fileLabel(for: evidence) == file
            else { return nil }
            return item
        }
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
        _ turn: AssistantConversation.Turn, source: String, project: AssistantProject?, partial: Bool
    ) {
        guard !stale, !turn.proposals.isEmpty else { return }
        var next = AssistantFindings.analysis(turn, source: source, project: project)
        guard !next.items.isEmpty else { return }
        let replacements = next.items.compactMap { $0.evidence.first?.sourceRange }
        var retained = [Int: Status]()
        var count = replacements.count
        next.partial = next.partial || partial || findings.partial
        if !findings.summary.isEmpty, findings.items.contains(where: { !$0.isProposal }) {
            next.summary = findings.summary
        }
        for (index, item) in findings.items.enumerated() {
            if item.isProposal, let range = item.evidence.first?.sourceRange {
                if replacements.contains(where: { NSIntersectionRange($0, range).length > 0 }) { continue }
                guard count < 256 else {
                    next.partial = true
                    continue
                }
                count += 1
            }
            retained[next.items.count] = status[index]
            next.append(item, from: findings)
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
        status[index] = value
        // Move only the card. Activating a citation here would leave the
        // review, change the reader's selection or interrupt a drafted reply.
        go(to: value == nil ? index : (nextOpen(after: index) ?? index))
    }

    func canReply(to item: AssistantFindings.Item) -> Bool {
        item.acceptsReply
    }

    /// Reconstruct the action from the current card, even if a menu or
    /// disclosure was open across a context switch.
    enum Intent { case history, show, comment, compare, explain, propose, reply }
    func perform(_ intent: Intent, at index: Int, citation: Int = 0, revision: UUID) {
        guard !stale, revision == self.revision, findings.items.indices.contains(index) else { return }
        let item = findings.items[index]
        if intent == .reply {
            guard knowledgeFixes[index] == nil, canReply(to: item) else { return }
            go(to: index)
            if !stale, revision == self.revision { onAction?(.reply(item)) }
            return
        }
        guard item.evidence.indices.contains(citation) else { return }
        let passage = item.evidence[citation]
        let action: Action
        switch intent {
        case .reply: return
        case .history:
            guard hasHistory(item) else { return }
            action = .history(passage, item.kind == .question)
        case .show: action = .show(passage)
        case .comment:
            guard canComment else { return }
            action = .comment(passage, item.text)
        case .compare:
            guard item.canCompare else { return }
            action = .compare(item.evidence)
        case .explain: action = .explain(passage)
        case .propose:
            guard status[index] == nil, knowledgeFixes[index] == nil, canEdit, citation == 0, item.evidence.count == 1,
                let change = item.replacement
            else { return }
            action = .replace(passage, change)
        }
        go(to: index)
        if !stale, revision == self.revision { onAction?(action) }
    }
}

struct AssistantOverviewPane: InspectorAppearance {
    @ObservedObject var model: AssistantOverview
    var briefContext: AssistantBriefContext?
    var returnToChat: (() -> Void)?

    func setDark(_ dark: Bool) {
        if model.dark != dark { model.dark = dark }
    }

    private var ink: Color { model.dark ? .white : .primary }
    private var detail: Color { model.dark ? .white.opacity(0.78) : .secondary }

    var body: some View {
        let items = model.findings.items
        let revision = model.revision
        let brief = briefContext.map { _ in model.brief }
        VStack(spacing: 0) {
            if let briefContext, let brief {
                AssistantBriefHeader(context: briefContext, model: model, order: brief.order)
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
                    .frame(maxWidth: brief == nil ? .infinity : 820, alignment: .leading)
                    // Wrap controls to the visible column. Their ideal row width
                    // must never resize a user-adjusted inspector.
                    .containerRelativeFrame(.horizontal)
                }.onAppear {
                    if model.selection != (brief?.order.first ?? 0) { proxy.scrollTo(model.selection, anchor: .top) }
                }.onChange(of: model.selection) { _, selected in
                    proxy.scrollTo(selected)
                }
            }.id(revision)
        }
        .foregroundStyle(ink)
        .environment(\.colorScheme, model.dark ? .dark : .light)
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
        let symbol = item.replacement != nil || fix != nil ? "pencil" : item.kind.symbol
        let showsFindingAsTitle = briefContext != nil && fix == nil && marker == nil && !item.isProposal
        if !active {
            let state =
                marker == .dismissed
                ? overviewString("dismissed")
                : marker == .reviewed
                    ? overviewString("reviewed")
                    : briefContext == nil && model.revealsSource(at: index)
                        ? overviewString("show") + " · " + label : label
            ReviewCardButton(
                title: file.map { Text(verbatim: $0 + " · " + item.text) } ?? title, context: state,
                symbol: marker == .dismissed ? "minus.circle" : marker == .reviewed ? "checkmark.circle" : symbol,
                tint: tint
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
                    Image(systemName: marker == .dismissed ? "minus.circle" : symbol)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 18, height: ReaderChrome.actionSize)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    if showsFindingAsTitle {
                        title.textSelection(.enabled).font(.system(size: 16, weight: .medium)).foregroundStyle(ink)
                            .lineSpacing(3).padding(.top, 4)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(marker == .dismissed ? overviewString("dismissed") : label)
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
                    if !showsFindingAsTitle {
                        title.textSelection(.enabled).lineLimit(marker == nil ? nil : 1)
                            .font(.system(size: 15)).lineSpacing(3)
                            .foregroundStyle(marker == nil ? ink : detail)
                            .fixedSize(horizontal: false, vertical: true)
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
                                            if model.canComment {
                                                Button(overviewString("comment"), systemImage: "bubble.left") {
                                                    model.perform(
                                                        .comment, at: index, citation: offset, revision: revision)
                                                }
                                            }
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
        return ReviewCardFooter(actions: actions) {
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
                if model.hasHistory(item) {
                    Button(
                        timelineString(
                            item.kind == .question ? "questionHistory" : "passageHistory"),
                        systemImage: "clock.arrow.circlepath"
                    ) {
                        model.perform(.history, at: index, revision: revision)
                    }
                }
                if model.canComment && item.evidence.count == 1
                    && (model.canReply(to: item) || item.kind == .diagram
                        || model.canEdit && item.replacement != nil)
                {
                    Button(
                        overviewString("comment"), systemImage: "bubble.left"
                    ) {
                        model.perform(.comment, at: index, revision: revision)
                    }
                }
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
            if let next {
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
            if next == nil {
                if let briefContext {
                    if let showFiles = briefContext.showFiles {
                        Button(sidebarString("Changed files"), systemImage: "doc.on.doc", action: showFiles)
                    }
                    Button(briefString("close"), action: briefContext.close)
                } else if let returnToChat {
                    Button(assistantString("Conversation"), action: returnToChat)
                }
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
            } else if model.canReply(to: item) && !model.composingReply {
                Button(reply.title, systemImage: reply.symbol, action: reply.perform)
                    .buttonStyle(.borderedProminent)
            }
            if pages.count > 1, model.canComment {
                Menu(overviewString("comment")) {
                    ForEach(pages.indices, id: \.self) { offset in
                        let page = pages[offset]
                        Button(page.url.lastPathComponent + " · " + page.quote.prefix(48)) {
                            model.perform(.comment, at: index, citation: offset, revision: revision)
                        }
                    }
                }.fixedSize()
            }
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
        } else if model.canEdit && item.replacement != nil {
            if item.isProposal, let onReview = model.onReview {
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
            if !model.composingReply {
                Button(
                    briefString(item.kind == .question ? "answer" : "clarify"), systemImage: "arrowshape.turn.up.left"
                ) {
                    model.perform(.reply, at: index, revision: revision)
                }.buttonStyle(.borderedProminent)
            }
        } else if briefContext != nil && item.evidence.count == 1 && !model.composingReply {
            Button(briefString("ask"), systemImage: "sparkles") {
                model.perform(.explain, at: index, revision: revision)
            }
            if model.canComment {
                Button(overviewString("comment"), systemImage: "bubble.left") {
                    model.perform(.comment, at: index, revision: revision)
                }
            }
        } else if model.canComment && item.evidence.count == 1 {
            Button(overviewString("comment"), systemImage: "bubble.left") {
                model.perform(.comment, at: index, revision: revision)
            }
        }
    }
}

extension AssistantFindings.Item {
    var displayText: AttributedString { Self.formatted(text) }

    /// Keep code and emphasis. Only our controls may open a location.
    static func formatted(_ text: String) -> AttributedString {
        guard text.utf8.count <= 4096,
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
