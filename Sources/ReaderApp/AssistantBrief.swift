import ReaderRendering
import SwiftUI

func briefString(_ key: String) -> String {
    localized(key, table: "AssistantBrief")
}

/// Group only what the provider actually returned. Keys are original indices,
/// so a view reorder cannot move a checkmark or edit to another quotation.
struct AssistantBrief {
    enum Group: String, CaseIterable {
        case conflicts, risks, questions, proposals, tasks, decisions, updates, facts
    }

    struct Section: Identifiable {
        let id: Group
        let indices: [Int]
    }

    /// Only complete, approved saved files may supply the surrounding paragraphs
    /// shown by the page canvas. Excerpts and snapshots retain quote controls.
    static func sourcePages(_ item: AssistantFindings.Item, in project: AssistantProject?) -> [RelatedPassage]? {
        guard !item.evidence.isEmpty, item.replacement == nil, let project, !project.excerptsOnly else { return nil }
        var pages = [RelatedPassage]()
        for citation in item.evidence {
            guard let file = project.sourceFile(for: citation), !file.snapshot, file.excerpt == nil,
                let text = String(data: file.bytes, encoding: .utf8),
                let range = (text as NSString).uniqueRange(of: citation.quote),
                range.location == citation.sourceRange.location - file.range.location,
                range.length == citation.sourceRange.length,
                !pages.contains(where: {
                    $0.url == file.url && NSIntersectionRange($0.range, range).length > 0
                })
            else { return nil }
            pages.append(
                RelatedPassage(
                    url: file.url, bytes: file.bytes, range: range, quote: citation.quote,
                    heading: nil, metadata: "", reason: pages.isEmpty ? .selection : .possible,
                    score: 0))
        }
        return pages
    }

    let sections: [Section]
    var order: [Int] { sections.flatMap(\.indices) }

    init(items: [AssistantFindings.Item], corrections: Set<Int>) {
        let grouped = Dictionary(grouping: items.indices) { index -> Group in
            let item = items[index]
            if corrections.contains(index) || item.replacement != nil { return .proposals }
            switch item.kind {
            case .conflict: return .conflicts
            case .question: return .questions
            case .risk: return .risks
            case .task: return .tasks
            case .decision: return .decisions
            case .fact, .diagram, .interpretation: return item.citesChange ? .updates : .facts
            }
        }
        // A requested draft has its own approval step. Keep that batch
        // together and first, ahead of findings from the previous analysis.
        let order =
            items.first?.isProposal == true
            ? [Group.proposals] + Group.allCases.filter { $0 != .proposals }
            : Group.allCases
        sections = order.compactMap { key in
            grouped[key].map { Section(id: key, indices: $0) }
        }
    }
}

@MainActor
extension AssistantOverview {
    var brief: AssistantBrief {
        AssistantBrief(items: findings.items, corrections: Set(knowledgeFixes.keys))
    }
}

/// The context is supplied only by the window that owns this conversation.
/// The review itself stays bound to its original model and evidence.
struct AssistantBriefContext {
    let scope: String
    var project: AssistantProject?
    var showFiles: (() -> Void)?
    let close: () -> Void
}

struct AssistantBriefHeader: View {
    let context: AssistantBriefContext
    @ObservedObject var model: AssistantOverview
    let order: [Int]

    var body: some View {
        let heading = VStack(alignment: .leading, spacing: 2) {
            Text(overviewString("analysis"))
                .font(.title.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: context.scope)
                .font(.body).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(context.scope)
                .frame(idealWidth: 150, alignment: .leading)
        }
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ReaderChrome.gap) {
                    heading
                    Spacer(minLength: 0)
                    controls
                }
                VStack(alignment: .leading, spacing: 4) {
                    heading
                    controls.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, ReaderChrome.inset).padding(.vertical, ReaderChrome.gap)
            Divider()
        }
    }

    private var controls: some View {
        let position = order.firstIndex(of: model.selection)
        return HStack(spacing: ReaderChrome.gap) {
            if let showFiles = context.showFiles {
                Button(sidebarString("Changed files"), systemImage: "doc.on.doc", action: showFiles)
                    .labelStyle(.iconOnly)
                    .help(sidebarString("Changed files"))
                    .disabled(model.stale || model.briefBusy)
            }
            if let position, order.count > 1 {
                Text(String(format: overviewString("position"), position + 1, order.count))
                    .font(.body).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                ControlGroup {
                    step(position - 1, title: overviewString("previous"), symbol: "chevron.up")
                    step(position + 1, title: overviewString("next"), symbol: "chevron.down")
                }.fixedSize()
            }
            Button(action: context.close) {
                Image(systemName: "xmark")
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).reviewHover()
            .accessibilityLabel(briefString("close")).help(briefString("close"))
        }
        .fixedSize()
    }

    private func step(_ position: Int, title: String, symbol: String) -> some View {
        var available: Bool { order.indices.contains(position) && !model.stale && !model.briefBusy }
        return Button(title, systemImage: symbol) {
            guard available else { return }
            model.go(to: order[position])
        }
        .labelStyle(.iconOnly).help(title)
        .disabled(!available)
    }
}
