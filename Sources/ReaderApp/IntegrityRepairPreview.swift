import ReaderRendering
import SwiftUI

/// The review owns this state so that returning from a source or a different
/// result restores both the chosen wording and any exceptions.
@MainActor
final class IntegrityRepairPreview: ObservableObject {
    let plan: IntegrityRepair
    @Published private(set) var choice: Int?
    @Published var wording = [Int: [Int: String]]()
    @Published var excluded = [Int: Set<Int>]()
    @Published var checking = false
    @Published var unavailable = false

    struct Input {
        let evidence: IntegrityRepair.Evidence
        let choice: Int
        let wording: [Int: [Int: String]]
        let excluded: [Int: Set<Int>]
    }

    var input: Input? {
        guard let choice else { return nil }
        return Input(evidence: plan.evidence, choice: choice, wording: wording, excluded: excluded)
    }

    init(plan: IntegrityRepair, restoring input: Input? = nil) {
        self.plan = plan
        if let input, input.evidence == plan.evidence {
            choice = input.choice
            wording = input.wording
            excluded = input.excluded
        } else if plan.choices.count == 1 {
            choose(0)
        }
    }

    func choose(_ index: Int) {
        guard !checking, choice != index, plan.choices.indices.contains(index) else { return }
        if wording[index] == nil {
            wording[index] = Dictionary(
                uniqueKeysWithValues: plan.choices[index].edits.enumerated().map {
                    ($0.offset, $0.element.replacement)
                })
        }
        choice = index
    }

    /// One instruction can occur in a draft and a published page. Keep
    /// status and ownership beside the file that supplied them.
    func sources(for key: IntegrityRepair.RelatedPassageKey) -> [RelatedPassage] {
        let passages = plan.passages
        guard let source = passages.first(where: { key == .init($0) }) else { return [] }
        return passages.filter { $0.quote.utf8.elementsEqual(source.quote.utf8) }
    }

    var selected: [Int: String] {
        guard let choice, let current = wording[choice] else { return [:] }
        let option = plan.choices[choice]
        return current.filter { index, text in
            guard option.edits.indices.contains(index), excluded[choice]?.contains(index) != true else { return false }
            return option.origin != .custom || text != option.edits[index].source.quote
        }
    }

    var canApply: Bool {
        guard !checking, let choice, !selected.isEmpty else { return false }
        let option = plan.choices[choice]
        return selected.allSatisfy { index, text in
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.contains("\0")
                && text != option.edits[index].source.quote
        }
    }

    var draftCount: Int {
        guard let choice else { return 0 }
        return Set(selected.keys.map { plan.choices[choice].edits[$0].source.url }).count
    }
}

struct IntegrityRepairChoices: View {
    @ObservedObject var model: IntegrityRepairPreview
    @State private var composing = Set<Int>()
    let openDrafts: () -> Void
    private var plan: IntegrityRepair { model.plan }

    init(model: IntegrityRepairPreview, review: FolderReview) {
        self.init(model: model) { review.openDrafts(model) }
    }

    init(model: IntegrityRepairPreview, openDrafts: @escaping () -> Void) {
        self.model = model
        self.openDrafts = openDrafts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.inset) {
            if plan.choices.count > 1 {
                Text(heading).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(plan.choices.indices, id: \.self) { i in
                        choiceButton(i).disabled(!composing.isEmpty)
                    }
                }
            } else if let option = plan.choices.first {
                let (title, detail) = choiceLabel(option)
                Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                if !detail.isEmpty { Text(verbatim: detail).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            if let choice = model.choice {
                let option = plan.choices[choice]
                if plan.choices.count > 1 { Divider() }
                if option.origin == .custom {
                    Text(integrityAction("customHint")).foregroundStyle(.secondary)
                }
                ForEach(option.edits.indices, id: \.self) { id in
                    amendment(option, choice: choice, id: id)
                }.id(choice)
                if model.unavailable {
                    Label(knowledgeFixString("unavailable"), systemImage: "exclamationmark.triangle")
                }
                submit
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(model.checking)
    }

    private var heading: String {
        if case .link = plan.choices.first?.origin { return repairString("which") }
        return integrityAction("which")
    }

    private func name(_ row: RelatedPassage) -> String {
        row.url.pathComponents.dropFirst(plan.report.index.root.pathComponents.count).joined(separator: "/")
            + " · " + proposalReviewString("line", row.sourceLine ?? 1)
    }

    private func choiceLabel(_ option: IntegrityRepair.Option) -> (String, String) {
        switch option.origin {
        case .link(let target):
            let path = target.address(relativeTo: plan.report.index.root)
            let title =
                target.section?.title ?? plan.report.index.library.pages[target.url]?.outline.headings.first?.title
            return (title ?? path, title == nil ? "" : path)
        case .definition:
            return (knowledgeFixString("check"), "")
        case .restore:
            return (integrityAction("restore"), plan.choices.count == 1 ? "" : option.edits[0].replacement)
        case .custom:
            return (integrityAction("custom"), "")
        case .passage(let key):
            let sources = model.sources(for: key)
            guard let row = sources.first else { return ("", "") }
            let details = sources.map {
                [name($0), $0.metadata].filter { !$0.isEmpty }.joined(separator: " · ")
            }.joined(separator: "\n")
            if let values = plan.issue.conflictingValues {
                if row.sameSource(as: plan.issue.source) { return (values.source, details) }
                if plan.issue.related.first?.sameSource(as: row) == true { return (values.peer, details) }
            }
            return (row.quote, details)
        }
    }

    private func choiceButton(_ index: Int) -> some View {
        let (title, detail) = choiceLabel(plan.choices[index])
        let selected = model.choice == index
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            model.choose(index)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if !detail.isEmpty {
                        Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(ReaderChrome.gap)
            .background(shape.fill(Color.accentColor.opacity(selected ? 0.1 : 0)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).reviewHover()
            .accessibilityLabel([title, detail].filter { !$0.isEmpty }.joined(separator: " · "))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("IntegrityChoice.\(index)")
    }

    private func amendment(_ option: IntegrityRepair.Option, choice: Int, id: Int) -> some View {
        let edit = option.edits[id]
        let enabled = Binding(
            get: { model.excluded[choice]?.contains(id) != true },
            set: { keep in
                if keep {
                    model.excluded[choice]?.remove(id)
                } else {
                    model.excluded[choice, default: []].insert(id)
                }
            })
        let text = Binding(
            get: { model.wording[choice]?[id] ?? edit.replacement },
            set: { model.wording[choice]?[id] = $0 })
        let path = integrityAction("update", name(edit.source))
        return VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            if option.edits.count > 1 && option.origin != .custom {
                Toggle(path, isOn: enabled).disabled(composing.contains(id)).fixedSize(
                    horizontal: false, vertical: true)
            } else {
                Label(path, systemImage: "doc.text").font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            if enabled.wrappedValue {
                if case .link = option.origin {
                    Text(repairString("updated")).font(.subheadline.bold())
                    Text(verbatim: edit.replacement).textSelection(.enabled)
                } else {
                    let label = option.origin == .custom ? integrityAction("custom") : suggestionString("after")
                    if option.origin != .custom { Text(label).font(.subheadline.bold()) }
                    let composingField = Binding(
                        get: { composing.contains(id) },
                        set: { active in
                            if active { composing.insert(id) } else { composing.remove(id) }
                        })
                    MarkdownComposer(text: text, label: label + " · " + path, composing: composingField)
                        .frame(minHeight: 146, idealHeight: 166, maxHeight: 230)
                        .id(edit.source.url.absoluteString + String(choice) + "-" + String(id))
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var submit: some View {
        if model.checking {
            HStack {
                ProgressView().controlSize(.small)
                Text(knowledgeFixString("checking"))
            }
        } else {
            let count = model.draftCount
            Button(
                count > 1 ? proposalReviewString("apply", count) : proposalReviewString("draft"),
                systemImage: "square.and.pencil", action: openDrafts
            )
            .buttonStyle(.borderedProminent)
            .disabled(!composing.isEmpty || !model.canApply)
            .accessibilityIdentifier("IntegrityDraft")
            Text(integrityAction("draftHint")).font(.callout).foregroundStyle(.secondary)
        }
    }
}
