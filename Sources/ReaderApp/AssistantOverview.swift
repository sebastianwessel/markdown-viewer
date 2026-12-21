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

    enum Status { case reviewed, dismissed }

    nonisolated static var instructions: String { overviewString("instructions") }

    @Published var stale = false {
        didSet { if stale != oldValue { onChange?() } }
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
    var allowCurrentReply = false
    @Published var dark = false
    @Published var canEdit = false
    weak var timeline: TimelineController? {
        didSet { if oldValue !== timeline { checkHistory() } }
    }
    private var historyTask: Task<Void, Never>?
    @Published private var traceable = Set<NSRange>()

    func hasHistory(_ item: AssistantFindings.Item) -> Bool {
        guard !stale, item.evidence.count == 1, let passage = item.evidence.first else { return false }
        return traceable.contains(passage.sourceRange)
    }

    /// Check just the visible citations, sequentially, against this document's
    /// immutable history. An unrelated change cannot enable Question History.
    private func checkHistory() {
        historyTask?.cancel()
        if !traceable.isEmpty { traceable = [] }
        guard let timeline else { return }
        let ranges = visible.compactMap { index -> NSRange? in
            let evidence = findings.items[index].evidence
            return evidence.count == 1 ? evidence.first?.sourceRange : nil
        }
        historyTask = Task { [weak self, weak timeline] in
            for range in Set(ranges) {
                guard !Task.isCancelled, let timeline else { return }
                if await timeline.canTrace(range), !Task.isCancelled {
                    self?.traceable.insert(range)
                }
            }
        }
    }
    @Published var canComment = false
    @Published private(set) var findings = AssistantFindings() {
        didSet { checkHistory() }
    }
    @Published private(set) var selection = 0
    @Published private(set) var status = [Int: Status]()
    @Published private(set) var expanded = false
    private(set) var revision = UUID()
    private(set) var isAnalysis = false
    var onAction: ((Action) -> Void)?
    var onChange: (() -> Void)?

    /// Only data and local progress travel between tabs. The destination
    /// controller must bind fresh actions and grant its own editing rights.
    func copyForTab() -> AssistantOverview {
        let copy = AssistantOverview()
        copy.isAnalysis = isAnalysis
        copy.findings = findings
        copy.selection = selection
        copy.status = status
        copy.expanded = expanded
        copy.stale = stale
        if let scan { copy.observe(scan) }
        return copy
    }

    var total: Int { findings.items.count }
    var hasChecks: Bool { findings.items.contains { $0.check != nil } }
    var remaining: Int { total - status.count }
    var usesCurrent: Bool {
        findings.items.indices.contains(selection) && findings.items[selection].check?.usesCurrent == true
    }
    var aiTotal: Int { isAnalysis ? findings.items.count { $0.needsReview } : 0 }
    var openInterpretations: [String] {
        guard isAnalysis else { return [] }
        return findings.items.enumerated().compactMap { index, item in
            item.needsReview && status[index] == nil ? item.text : nil
        }
    }
    var aiRemaining: Int { openInterpretations.count }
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
            guard item.proposalBatch == batch, status[offset] == nil, let evidence = item.evidence.first,
                findings.fileLabel(for: evidence) == file
            else { return nil }
            return item
        }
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
        scan = nil
        revision = UUID()
        loading = false
        isAnalysis = true
        selection = 0
        status = retained
        findings = next
        onChange?()
    }

    func load(
        source: String, turn: AssistantConversation.Turn? = nil, partial: Bool = false, markdown: Bool = true,
        project: AssistantProject? = nil, qualitySource: String? = nil, useCurrent: Bool = true,
        background: Bool = false
    ) {
        scan = nil
        revision = UUID()
        isAnalysis = turn != nil
        status.removeAll()
        selection = 0
        expanded = false
        stale = false
        let calculate: @Sendable () -> AssistantFindings = {
            var next =
                turn.map { AssistantFindings.analysis($0, source: source, project: project) }
                ?? (markdown || project != nil
                    ? AssistantFindings.local(source, project: project) : AssistantFindings.passages(source))
            if turn == nil, let qualitySource {
                next.includeChecks(qualitySource, usesCurrent: useCurrent)
            }
            next.partial = next.partial || partial
            return next
        }
        if background, max(source.utf8.count, qualitySource?.utf8.count ?? 0) > 16 * 1024 {
            findings = AssistantFindings()
            observe(Scan(calculate))
        } else {
            loading = false
            findings = calculate()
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
            self.findings = result
            self.loading = false
            self.onChange?()
        }
    }

    var visible: Range<Int> { 0..<(expanded ? total : min(3, total)) }

    func showMore() {
        expanded = true
        checkHistory()
    }

    func go(to index: Int) {
        guard findings.items.indices.contains(index) else { return }
        if !visible.contains(index) { showMore() }
        selection = index
        onChange?()
    }

    func mark(_ index: Int, _ value: Status?, revision: UUID) {
        guard !stale, revision == self.revision, findings.items.indices.contains(index) else { return }
        status[index] = value
        go(to: index)
    }

    func canReply(to item: AssistantFindings.Item) -> Bool {
        (item.kind == .question || item.check != nil) && (item.check?.usesCurrent != true || allowCurrentReply)
    }

    /// Reconstruct the action from the current card, even if a menu or
    /// disclosure was open across a context switch.
    enum Intent { case history, show, comment, compare, explain, propose, reply }
    func perform(_ intent: Intent, at index: Int, citation: Int = 0, revision: UUID) {
        guard !stale, revision == self.revision, findings.items.indices.contains(index) else { return }
        let item = findings.items[index]
        if intent == .reply {
            guard canReply(to: item) else { return }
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
            action = .history(passage, item.kind == .question || item.check != nil)
        case .show: action = .show(passage)
        case .comment:
            guard canComment else { return }
            if let check = item.check {
                guard citation == 0 else { return }
                action = .comment(passage, check.question)
            } else {
                action = .comment(passage, isAnalysis ? item.text : "")
            }
        case .compare:
            guard item.canCompare else { return }
            action = .compare(item.evidence)
        case .explain: action = .explain(passage)
        case .propose:
            guard canEdit, citation == 0, item.evidence.count == 1 || item.check != nil,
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

    func setDark(_ dark: Bool) {
        if model.dark != dark { model.dark = dark }
    }

    private var ink: Color { model.dark ? .white : .primary }
    private var detail: Color { model.dark ? .white.opacity(0.78) : .secondary }

    var body: some View {
        let items = model.findings.items
        let revision = model.revision
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    if model.stale || model.findings.partial {
                        Label(
                            overviewString(model.stale ? "staleHint" : "partialHint"),
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.callout).foregroundStyle(detail).padding(ReaderChrome.gap)
                    }
                    if !model.findings.summary.isEmpty {
                        Text(verbatim: model.findings.summary).textSelection(.enabled)
                            .font(model.isAnalysis ? .body : .callout)
                            .help(overviewString(model.isAnalysis ? "verify" : "local"))
                            .foregroundStyle(model.isAnalysis ? ink : detail)
                            .fixedSize(horizontal: false, vertical: true).padding(ReaderChrome.gap)
                    }
                    if model.loading {
                        ProgressView(overviewString("loading")).controlSize(.small).padding(8)
                    } else if model.total == 0 {
                        Text(overviewString("empty"))
                            .font(.callout).foregroundStyle(detail).padding(.horizontal, ReaderChrome.gap).padding(
                                .bottom, ReaderChrome.gap)
                    }
                    ForEach(model.visible, id: \.self) { index in
                        row(index, item: items[index], revision: revision).id(index)
                    }
                    if model.visible.count < model.total {
                        Button(String(format: overviewString("more"), model.total - model.visible.count)) {
                            model.showMore()
                        }.buttonStyle(.bordered).frame(maxWidth: .infinity)
                    }
                }.padding(.vertical, ReaderChrome.gap).frame(maxWidth: .infinity, alignment: .leading)
            }.onAppear {
                if model.selection > 0 { proxy.scrollTo(model.selection, anchor: .top) }
            }.onChange(of: model.selection) { _, selected in
                proxy.scrollTo(selected)
            }
        }.id(revision)
            .foregroundStyle(ink)
            .environment(\.colorScheme, model.dark ? .dark : .light)
    }

    @ViewBuilder private func row(_ index: Int, item: AssistantFindings.Item, revision: UUID) -> some View {
        let marker = model.status[index]
        let label = overviewString(item.check != nil ? "checkLabel" : item.kind.rawValue)
        let active = index == model.selection
        let symbol = item.check != nil ? "text.magnifyingglass" : item.kind.symbol
        if !active {
            let state =
                marker == .dismissed
                ? overviewString("dismissed") : marker == .reviewed ? overviewString("reviewed") : label
            ReviewCardButton(
                title: Text(item.displayText), context: state,
                symbol: marker == .dismissed ? "minus.circle" : marker == .reviewed ? "checkmark.circle" : symbol
            ) {
                guard !model.stale, model.revision == revision else { return }
                model.go(to: index)
            }.disabled(model.stale)
        } else {
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                HStack(spacing: 4) {
                    Image(systemName: marker == .dismissed ? "minus.circle" : symbol)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(active && marker == nil ? Color.accentColor : detail)
                        .accessibilityHidden(true)
                    Text(marker == .dismissed ? overviewString("dismissed") : label)
                        .font(.callout.weight(.medium)).foregroundStyle(detail)
                    Spacer(minLength: 0)
                    ReviewEntryControls(
                        context: label + " \(index + 1)",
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
                                    item.kind == .question || item.check != nil ? "questionHistory" : "passageHistory"),
                                systemImage: "clock.arrow.circlepath"
                            ) {
                                model.perform(.history, at: index, revision: revision)
                            }
                        }
                        if model.canComment && !item.evidence.isEmpty,
                            item.check != nil
                                || item.evidence.count == 1
                                    && (model.canReply(to: item) || item.kind == .diagram
                                        || model.canEdit && item.replacement != nil)
                        {
                            Button(
                                overviewString(item.check == nil ? "comment" : "askAuthor"), systemImage: "bubble.left"
                            ) {
                                model.perform(.comment, at: index, revision: revision)
                            }
                        }
                    }
                }
                Text(item.displayText).textSelection(.enabled).lineLimit(marker == nil ? nil : 1)
                    .font(item.check == nil ? .body : .headline)
                    .foregroundStyle(marker == nil ? ink : detail)
                    .fixedSize(horizontal: false, vertical: true)
                if marker == nil {
                    if let check = item.check {
                        Text(verbatim: check.explanation).font(.callout).foregroundStyle(detail)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if item.evidence.isEmpty {
                        Label(overviewString("uncited"), systemImage: "questionmark.circle")
                            .font(.callout).foregroundStyle(detail)
                    }
                    ForEach(item.evidence.indices, id: \.self) { offset in
                        let quote = item.evidence[offset]
                        if let file = model.findings.fileLabel(for: quote) {
                            Text(verbatim: file).font(.callout.weight(.medium)).foregroundStyle(detail)
                        } else if item.check?.usesCurrent == true {
                            Text(assistantString("Current")).font(.callout).foregroundStyle(detail)
                        }
                        if item.check != nil || model.isAnalysis && item.replacement != nil {
                            if item.replacement != nil && offset == 0 {
                                ReviewPassage(text: quote.quote, added: false)
                            } else {
                                passage(quote.quote)
                            }
                        } else if model.isAnalysis {
                            DisclosureGroup(String(format: overviewString("source"), quote.number)) {
                                passage(quote.quote)
                            }.font(.callout)
                        }
                        if item.evidence.count > 1 {
                            ReviewCardActions {
                                show(index, offset, revision)
                                if item.check == nil && model.canComment {
                                    Button(overviewString("comment"), systemImage: "bubble.left") {
                                        model.perform(.comment, at: index, citation: offset, revision: revision)
                                    }
                                }
                            }
                        }
                    }
                    if let proposed = item.replacement, model.isAnalysis || item.check != nil {
                        ReviewPassage(text: proposed, added: true)
                    }
                    if let check = item.check, item.replacement == nil {
                        Text(verbatim: check.question).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ReviewCardActions { actions(item, index, revision) }
                }
            }.disabled(model.stale).reviewCard(selected: active && marker == nil)
        }
    }

    private func passage(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).textSelection(.enabled)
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
        } else if model.canEdit && item.replacement != nil {
            let key = item.check != nil || model.isAnalysis ? "fix" : (item.kind == .completed ? "uncheck" : "check")
            let count = item.isProposal ? item.evidence.first.map { model.proposals(for: $0).count } ?? 0 : 0
            let title = count > 1 ? String(format: overviewString("fileEdits"), count) : overviewString(key)
            Button(title) { model.perform(.propose, at: index, revision: revision) }
        } else if model.canReply(to: item) {
            Button(overviewString("reply"), systemImage: "arrowshape.turn.up.left") {
                model.perform(.reply, at: index, revision: revision)
            }
        } else if model.canComment && item.evidence.count == 1 {
            Button(overviewString("comment"), systemImage: "bubble.left") {
                model.perform(.comment, at: index, revision: revision)
            }
        }
    }
}

extension AssistantFindings.Item {
    /// Keep code and emphasis. Only our controls may open a location.
    var displayText: AttributedString {
        guard check == nil, kind != .passage, text.utf8.count <= 4096,
            var parsed = try? AttributedString(
                markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(text) }
        parsed.link = nil
        parsed.imageURL = nil
        return parsed
    }
}

extension AssistantFindings.Kind {
    fileprivate var symbol: String {
        switch self {
        case .risk: "exclamationmark.triangle"
        case .conflict: "arrow.left.arrow.right"
        case .task: "checklist"
        case .completed: "checkmark.square"
        case .decision: "checkmark.seal"
        case .question: "questionmark.bubble"
        case .diagram: "point.3.connected.trianglepath.dotted"
        case .fact: "info.circle"
        case .section: "text.alignleft"
        case .interpretation: "sparkles"
        case .passage: "text.quote"
        }
    }
}
