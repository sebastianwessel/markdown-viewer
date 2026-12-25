import AppKit
import ReaderRendering
import SwiftUI

@MainActor
final class IntegrityRepairPreview: ObservableObject {
    let plan: IntegrityRepair
    @Published private(set) var choice: Int?
    @Published var wording = [Int: [Int: String]]()
    @Published var excluded = [Int: Set<Int>]()
    private let sheet = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)

    let sizing = ReviewSheetSize()

    init(plan: IntegrityRepair) {
        self.plan = plan
        if plan.options.count == 1 { choose(0) }
    }

    func choose(_ index: Int) {
        guard plan.options.indices.contains(index) else { return }
        if wording[index] == nil {
            wording[index] = Dictionary(
                uniqueKeysWithValues: plan.options[index].edits.enumerated().map {
                    ($0.offset, $0.element.replacement)
                })
        }
        guard choice != index else { return }
        if choice == nil { sizing.revealForm() }
        choice = index
    }

    var selected: [Int: String] {
        guard let choice, let current = wording[choice] else { return [:] }
        return current.filter { excluded[choice]?.contains($0.key) != true }
    }

    var canApply: Bool {
        guard let choice, !selected.isEmpty else { return false }
        return selected.allSatisfy { index, text in
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.contains("\0")
                && text != plan.options[choice].edits[index].source.quote
        }
    }

    var draftCount: Int {
        guard let choice else { return 0 }
        return Set(selected.keys.map { plan.options[choice].edits[$0].source.url }).count
    }

    var isLinkRepair: Bool {
        if case .link = plan.options.first?.origin { return true }
        return false
    }

    func present(in host: NSWindow) async -> NSApplication.ModalResponse {
        sheet.title = knowledgeString("fix")
        sizing.install(
            Content(model: self), in: sheet, minimum: NSSize(width: 360, height: 230),
            preferred: NSSize(
                width: min(620, max(360, host.frame.width - 44)),
                height: min(510, max(310, host.frame.height - 96))))
        defer { sheet.contentViewController = nil }
        return await host.beginSheet(sheet)
    }

    private func close(_ result: NSApplication.ModalResponse) {
        sheet.sheetParent?.endSheet(sheet, returnCode: result)
    }

    private struct Content: View {
        @ObservedObject var model: IntegrityRepairPreview
        private var plan: IntegrityRepair { model.plan }

        private func name(_ row: RelatedPassage) -> String {
            row.url.pathComponents.dropFirst(plan.report.index.root.pathComponents.count).joined(separator: "/")
                + " · " + proposalReviewString("line", row.sourceLine ?? 1)
        }

        private func choiceLabel(_ option: IntegrityRepair.Option) -> (String, String) {
            switch option.origin {
            case .link(let target):
                let path = target.address(relativeTo: plan.report.index.root)
                if let section = target.section { return (section.title, path) }
                let title = plan.report.index.library.pages[target.url]?.outline.headings.first?.title
                return (path, title ?? plan.issue.related.first { $0.url == target.url }?.quote ?? "")
            case .definition:
                return (knowledgeString("fix"), option.edits[0].replacement)
            case .restore:
                return (integrityAction("restore"), option.edits[0].replacement)
            case .passage(let key):
                guard let row = plan.passages.first(where: { key == .init($0) }) else { return ("", "") }
                return (name(row), row.quote)
            }
        }

        @ViewBuilder private func amendment(_ edit: PassageChange, choice: Int, id: Int) -> some View {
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
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                if plan.options[choice].edits.count > 1 {
                    Toggle(name(edit.source), isOn: enabled)
                } else {
                    Text(verbatim: name(edit.source)).font(.headline)
                }
                if !edit.source.quote.isEmpty {
                    Text(suggestionString("before")).font(.subheadline).bold()
                    Text(verbatim: edit.source.quote).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if enabled.wrappedValue {
                    Text(suggestionString("after")).font(.subheadline).bold()
                    TextField(suggestionString("after"), text: text, axis: .vertical)
                        .lineLimit(1...10).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(suggestionString("after") + " · " + name(edit.source))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.isLinkRepair {
                            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                                Label(name(plan.issue.source), systemImage: "doc.text")
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                Text(verbatim: plan.issue.source.quote).textSelection(.enabled)
                            }
                        }
                        if plan.options.count > 1 {
                            Text(model.isLinkRepair ? repairString("which") : integrityAction("which"))
                                .font(.title3).bold().accessibilityAddTraits(.isHeader)
                            ForEach(plan.options.indices, id: \.self) { i in
                                let label = choiceLabel(plan.options[i])
                                let selected = model.choice == i
                                Button {
                                    model.choose(i)
                                } label: {
                                    HStack(alignment: .top, spacing: ReaderChrome.gap) {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                                            .accessibilityHidden(true)
                                        VStack(alignment: .leading) {
                                            Text(verbatim: label.0)
                                                .font(model.isLinkRepair ? .headline : .subheadline)
                                                .foregroundStyle(model.isLinkRepair ? Color.primary : .secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                            if !label.1.isEmpty {
                                                Text(verbatim: label.1)
                                                    .foregroundStyle(model.isLinkRepair ? Color.secondary : .primary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                        .background(
                                            selected
                                                ? Color.accentColor.opacity(0.1)
                                                : Color(nsColor: .controlBackgroundColor),
                                            in: RoundedRectangle(cornerRadius: 10)
                                        )
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).reviewHover()
                                    .accessibilityLabel(
                                        [label.0, label.1].filter { !$0.isEmpty }.joined(separator: " · ")
                                    )
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        } else if model.isLinkRepair, let option = plan.options.first {
                            let target = choiceLabel(option)
                            Label {
                                VStack(alignment: .leading) {
                                    Text(verbatim: target.0).font(.headline)
                                    if case .link(let destination) = option.origin, destination.section != nil {
                                        Text(verbatim: target.1).foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: "link")
                            }
                            .accessibilityLabel(
                                [reviewBriefString("Link target"), target.0, target.1]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                        } else if plan.options.first?.origin == .definition, let evidence = plan.issue.related.first {
                            Text(knowledgeFixString("check")).font(.headline)
                            Text(verbatim: name(evidence)).font(.subheadline).foregroundStyle(.secondary)
                            Text(verbatim: evidence.quote).textSelection(.enabled)
                            Divider()
                        } else if plan.options.first?.origin == .restore {
                            Text(integrityAction("restore")).font(.headline)
                        }
                        if let choice = model.choice {
                            if model.isLinkRepair {
                                Divider()
                                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                                    Text(repairString("updated")).font(.headline).accessibilityAddTraits(.isHeader)
                                    Text(verbatim: plan.options[choice].edits[0].replacement).textSelection(.enabled)
                                }
                            } else {
                                ForEach(plan.options[choice].edits.indices, id: \.self) { id in
                                    if plan.options.count > 1 || id > 0 { Divider() }
                                    amendment(plan.options[choice].edits[id], choice: choice, id: id)
                                }
                            }
                            Text(proposalReviewString("hint")).font(.callout).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
                .fitReviewSheet(model.sizing)
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack {
                        ask.fixedSize()
                        Spacer()
                        commands.fixedSize()
                    }
                    VStack(alignment: .trailing) {
                        ask
                        commands
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }.padding(18)
            }.background(Color(nsColor: .windowBackgroundColor))
        }

        private var ask: some View {
            Button(knowledgeFixString("ask"), systemImage: "bubble.left") { model.close(.alertThirdButtonReturn) }
        }

        private var commands: some View {
            HStack {
                Button(reviewString("Cancel")) { model.close(.cancel) }.keyboardShortcut(.cancelAction)
                let count = model.draftCount
                Button(count > 1 ? proposalReviewString("apply", count) : proposalReviewString("draft")) {
                    model.close(.OK)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction).disabled(!model.canApply)
            }
        }
    }
}
