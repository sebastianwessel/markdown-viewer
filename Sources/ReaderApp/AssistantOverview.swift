import SwiftUI

/// The host keeps one overview per source revision and assistant. Review state
/// is private to this view of the findings and never changes a Markdown task.
@MainActor
final class AssistantOverview: ObservableObject {
    enum Action: Equatable {
        case show(AssistantEvidence)
        case compare([AssistantEvidence])
        case comment(AssistantEvidence, String)
        case replace(AssistantEvidence, String)
        case explain(AssistantEvidence)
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
    @Published var canEdit = false
    @Published var canComment = false
    @Published private(set) var findings = AssistantFindings()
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
    var aiTotal: Int { isAnalysis ? findings.items.count { $0.check == nil } : 0 }
    var openInterpretations: [String] {
        guard isAnalysis else { return [] }
        return findings.items.enumerated().compactMap { index, item in
            item.check == nil && status[index] == nil ? item.text : nil
        }
    }
    var aiRemaining: Int { openInterpretations.count }
    var progress: String {
        if stale { return overviewString("stale") }
        if loading { return overviewString("loading") }
        let label = String(format: overviewString("progress"), remaining, total)
        return findings.partial ? label + " · " + overviewString("partial") : label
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
            if let qualitySource {
                next.includeChecks(qualitySource, usesCurrent: useCurrent)
            } else if turn != nil, markdown || project != nil {
                next.includeChecks(source, project: project)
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

    func showMore() { expanded = true }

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

    /// Reconstruct the action from the current card, even if a menu or
    /// disclosure was open across a context switch.
    enum Intent { case show, comment, compare, explain, propose }
    func perform(_ intent: Intent, at index: Int, citation: Int = 0, revision: UUID) {
        guard !stale, revision == self.revision, findings.items.indices.contains(index) else { return }
        let item = findings.items[index]
        guard item.evidence.indices.contains(citation) else { return }
        let passage = item.evidence[citation]
        let action: Action
        switch intent {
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

struct AssistantOverviewPane: View {
    @ObservedObject var model: AssistantOverview

    var body: some View {
        let items = model.findings.items
        let revision = model.revision
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(overviewString(model.isAnalysis ? (model.hasChecks ? "mixed" : "analysis") : "local")).font(
                    .headline)
                Spacer(minLength: 0)
                if model.total > 0 {
                    Button(overviewString("back")) {
                        model.go(to: model.selection - 1)
                    }.disabled(model.selection == 0).help(overviewString("previous")).accessibilityLabel(
                        overviewString("previous"))
                    Text("\(model.selection + 1) / \(model.total)").monospacedDigit().font(.callout)
                    Button(overviewString("forward")) {
                        model.go(to: model.selection + 1)
                    }.disabled(model.selection + 1 >= model.total).help(overviewString("next")).accessibilityLabel(
                        overviewString("next"))
                }
            }.controlSize(.small)
            if model.stale || model.findings.partial {
                Label(
                    overviewString(model.stale ? "staleHint" : "partialHint"), systemImage: "exclamationmark.triangle"
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !model.findings.summary.isEmpty {
                            Text(verbatim: model.findings.summary).textSelection(.enabled).padding(.bottom, 6)
                        }
                        if model.loading {
                            ProgressView(overviewString("loading")).controlSize(.small).padding(8)
                        } else if model.total == 0 || model.isAnalysis {
                            Text(
                                overviewString(model.total == 0 ? "empty" : model.hasChecks ? "verifyMixed" : "verify")
                            )
                            .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                        }
                        ForEach(model.visible, id: \.self) { index in
                            card(index, item: items[index], revision: revision).id(index)
                        }
                        if model.visible.count < model.total {
                            Button(String(format: overviewString("more"), model.total - model.visible.count)) {
                                model.showMore()
                            }.buttonStyle(.link).padding(.vertical, 8)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.onAppear {
                    if model.selection > 0 { proxy.scrollTo(model.selection, anchor: .top) }
                }.onChange(of: model.selection) { _, selected in
                    proxy.scrollTo(selected, anchor: .top)
                }
            }.id(revision)
        }.padding(.horizontal, 2)
    }

    private func card(_ index: Int, item: AssistantFindings.Item, revision: UUID) -> some View {
        let marker = model.status[index]
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(overviewString(item.check != nil ? "checkLabel" : item.kind.rawValue)).font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let marker {
                    Label(
                        overviewString(marker == .dismissed ? "dismissed" : "reviewed"),
                        systemImage: marker == .dismissed ? "minus.circle" : "checkmark.circle"
                    )
                    .font(.caption)
                    Button(overviewString("reopen")) { model.mark(index, nil, revision: revision) }
                } else {
                    Button(overviewString("review")) { model.mark(index, .reviewed, revision: revision) }
                    Button(overviewString("dismiss")) { model.mark(index, .dismissed, revision: revision) }
                }
            }.controlSize(.small)
            Text(item.displayText).textSelection(.enabled).lineLimit(marker == .dismissed ? 1 : nil)
                .fontWeight(item.check == nil ? .regular : .semibold).fixedSize(horizontal: false, vertical: true)
            if marker != .dismissed, let check = item.check {
                localCheck(check, item: item, index: index, revision: revision)
            } else if marker != .dismissed {
                if item.evidence.isEmpty {
                    Label(overviewString("uncited"), systemImage: "questionmark.circle").font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(item.evidence.indices, id: \.self) { offset in
                    let quote = item.evidence[offset]
                    if let file = model.findings.fileLabel(for: quote) {
                        Text(verbatim: file).font(.caption).foregroundStyle(.secondary)
                    }
                    if model.isAnalysis {
                        DisclosureGroup(String(format: overviewString("source"), quote.number)) {
                            Text(verbatim: quote.quote).font(.callout.monospaced()).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.font(.callout)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack { actions(index, offset, item: item, revision: revision) }.fixedSize()
                        VStack(alignment: .leading) { actions(index, offset, item: item, revision: revision) }
                    }.controlSize(.small)
                }
                if item.canCompare {
                    Button(overviewString("compare")) {
                        model.perform(.compare, at: index, revision: revision)
                    }.controlSize(.small)
                }
                if model.isAnalysis, let proposed = item.replacement, let passage = item.evidence.first {
                    Text(verbatim: "− " + passage.quote).font(.callout.monospaced()).textSelection(.enabled)
                    Text(verbatim: "+ " + proposed).font(.callout.monospaced()).textSelection(.enabled)
                    if model.canEdit {
                        Button(overviewString("fix")) { model.perform(.propose, at: index, revision: revision) }
                            .controlSize(.small)
                    }
                }
            }
        }.disabled(model.stale).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(
                model.selection == index ? Color.accentColor.opacity(0.10) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .padding(.bottom, 4)
    }

    @ViewBuilder private func localCheck(
        _ check: AssistantFindings.LocalCheck, item: AssistantFindings.Item,
        index: Int, revision: UUID
    ) -> some View {
        Text(verbatim: check.explanation).font(.callout).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        ForEach(item.evidence.indices, id: \.self) { offset in
            let quote = item.evidence[offset]
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    if let file = model.findings.fileLabel(for: quote) {
                        Text(verbatim: file).font(.caption).foregroundStyle(.secondary)
                    } else if check.usesCurrent {
                        Text(assistantString("Current")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim: quote.quote).font(.callout.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button(overviewString("show")) {
                    model.perform(.show, at: index, citation: offset, revision: revision)
                }.controlSize(.small).accessibilityLabel(overviewString("show") + " · " + quote.quote)
            }.padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
        }
        if let proposed = item.replacement {
            Text(verbatim: "+ " + proposed).font(.callout.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !model.canComment {
            Text(verbatim: check.question).textSelection(.enabled).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        ViewThatFits(in: .horizontal) {
            HStack { checkActions(item, index: index, revision: revision) }.fixedSize()
            VStack(alignment: .leading) { checkActions(item, index: index, revision: revision) }
        }.controlSize(.small)
    }

    @ViewBuilder private func checkActions(_ item: AssistantFindings.Item, index: Int, revision: UUID) -> some View {
        if item.canCompare {
            Button(overviewString("compare")) { model.perform(.compare, at: index, revision: revision) }
        }
        if model.canComment {
            Button(overviewString("askAuthor")) { model.perform(.comment, at: index, revision: revision) }
                .help(item.check?.question ?? "")
        }
        if model.canEdit, item.replacement != nil {
            Button(overviewString("fix")) { model.perform(.propose, at: index, revision: revision) }
        }
    }

    @ViewBuilder private func actions(_ index: Int, _ offset: Int, item: AssistantFindings.Item, revision: UUID)
        -> some View
    {
        Button(overviewString("show")) { model.perform(.show, at: index, citation: offset, revision: revision) }
        if model.canComment && item.kind != .diagram {
            Button(overviewString("comment")) {
                model.perform(.comment, at: index, citation: offset, revision: revision)
            }
        }
        if item.kind == .diagram {
            Button(overviewString("explain")) {
                model.perform(.explain, at: index, citation: offset, revision: revision)
            }
        }
        if !model.isAnalysis, model.canEdit, item.replacement != nil {
            Button(overviewString(item.kind == .completed ? "uncheck" : "check")) {
                model.perform(.propose, at: index, revision: revision)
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
