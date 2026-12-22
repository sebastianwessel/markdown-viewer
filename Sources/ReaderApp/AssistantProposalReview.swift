import SwiftUI

func proposalReviewString(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: localized(key, table: "AssistantProposalReview"), arguments: arguments)
}

/// An answer is reviewed together, but each file is edited in its own undo stack.
/// The index is meaningful only while the original overview revision is live.
@MainActor
final class AssistantProposalReview: ObservableObject {
    struct Hunk: Identifiable {
        let id: Int
        let heading: String
        let reason: String
        let before: String
        let after: String
    }
    struct File: Identifiable {
        let id: URL
        let title: String
        var hunks = [Hunk]()
    }
    let revision: UUID
    let files: [File]
    let summary: String
    private var checkpoint: [AssistantCheckpoint.Change]?
    var isCheckpoint: Bool { checkpoint != nil }

    init(changes: [AssistantCheckpoint.Change], document: URL) {
        revision = UUID()
        summary = ""
        checkpoint = changes
        let hunks = changes.enumerated().map { index, change in
            Hunk(
                id: index, heading: "", reason: proposalReviewString("line", change.line),
                before: change.previous, after: change.current)
        }
        files = [File(id: document, title: document.lastPathComponent, hunks: hunks)]
        selected = Set(changes.indices)
    }

    var selectedPatch: String? {
        guard let checkpoint, !selected.isEmpty, selected.isSubset(of: checkpoint.indices) else { return nil }
        return selected.sorted().map { checkpoint[$0].patch }.joined(separator: "\n@@\n")
    }
    @Published var selected: Set<Int>
    private let window = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)

    init?(model: AssistantOverview, index: Int, project: AssistantProject?, document: URL, source: String) {
        guard model.canEdit, !model.stale, model.findings.items.indices.contains(index),
            let batch = model.findings.items[index].proposalBatch, project?.current != false
        else { return nil }
        revision = model.revision
        summary = model.findings.items[index].question ?? model.findings.summary
        var groups = [File]()
        var included = Set<Int>()
        for (i, item) in model.findings.items.enumerated() where item.proposalBatch == batch && model.status[i] == nil {
            guard let quote = item.evidence.first, let replacement = item.replacement,
                let range = Range(quote.sourceRange, in: source),
                source[range].utf8.elementsEqual(quote.quote.utf8)
            else { return nil }
            let url: URL
            let heading: String
            if let project {
                guard let (file, local) = project.resolve(quote),
                    let bytes = project.files.first(where: { $0.url == file })?.bytes,
                    let text = String(data: bytes, encoding: .utf8)
                else { return nil }
                url = file
                heading = AssistantFindings.Item.heading(in: text as NSString, before: local.location)
            } else {
                url = document
                heading = AssistantFindings.Item.heading(in: source as NSString, before: quote.sourceRange.location)
            }
            if !groups.contains(where: { $0.id == url }) {
                let duplicate =
                    project?.files.contains { $0.url != url && $0.url.lastPathComponent == url.lastPathComponent }
                    == true
                groups.append(File(id: url, title: duplicate ? url.path : url.lastPathComponent))
            }
            guard let position = groups.firstIndex(where: { $0.id == url }) else { return nil }
            groups[position].hunks.append(
                Hunk(id: i, heading: heading, reason: item.text, before: quote.quote, after: replacement))
            included.insert(i)
        }
        guard included.contains(index) else { return nil }
        files = groups
        selected = included
    }

    var anchors: [Int] {
        files.compactMap { file in file.hunks.first(where: { selected.contains($0.id) })?.id }
    }

    func present(on host: NSWindow, done: @escaping (Bool) -> Void) {
        window.title = isCheckpoint ? assistantString("Review Since Checkpoint") : proposalReviewString("title")
        window.contentViewController = NSHostingController(rootView: Preview(model: self))
        window.setContentSize(
            NSSize(
                width: min(660, max(390, host.frame.width - 56)),
                height: min(565, max(335, host.frame.height - 96))))
        host.beginSheet(window) { [weak self] result in
            self?.window.contentViewController = nil
            done(result == .OK)
        }
    }

    func close(_ result: NSApplication.ModalResponse = .cancel) {
        window.sheetParent?.endSheet(window, returnCode: result)
    }

    private struct Preview: View {
        @ObservedObject var model: AssistantProposalReview
        @State private var selectedOnly = false

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Picker(proposalReviewString("title"), selection: $selectedOnly) {
                    Text(proposalReviewString("all")).tag(false)
                    Text(proposalReviewString("selected", model.selected.count)).tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if !model.summary.isEmpty {
                            Text(verbatim: model.summary).textSelection(.enabled).fixedSize(
                                horizontal: false, vertical: true)
                        }
                        ForEach(model.files) { file in
                            let hunks = file.hunks.filter { !selectedOnly || model.selected.contains($0.id) }
                            if !hunks.isEmpty {
                                Text(verbatim: file.title).font(.headline).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                ForEach(hunks) { hunk in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Toggle(
                                            isOn: Binding(
                                                get: { model.selected.contains(hunk.id) },
                                                set: {
                                                    if $0 {
                                                        model.selected.insert(hunk.id)
                                                    } else {
                                                        model.selected.remove(hunk.id)
                                                    }
                                                })
                                        ) {
                                            Text(verbatim: hunk.reason).fontWeight(.medium)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }.toggleStyle(.checkbox)
                                        if !hunk.heading.isEmpty {
                                            Text(verbatim: hunk.heading).font(.callout).foregroundStyle(.secondary)
                                        }
                                        if !hunk.before.isEmpty { ReviewPassage(text: hunk.before, added: false) }
                                        if !hunk.after.isEmpty { ReviewPassage(text: hunk.after, added: true) }
                                    }.reviewCard(selected: model.selected.contains(hunk.id))
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(proposalReviewString(model.isCheckpoint ? "scope" : "hint")).font(.callout).foregroundStyle(
                    .secondary
                ).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(assistantString("Cancel")) { model.close() }.keyboardShortcut(.cancelAction)
                    Button(
                        model.isCheckpoint
                            ? proposalReviewString("include") : proposalReviewString("apply", model.anchors.count)
                    ) { model.close(.OK) }
                    .buttonStyle(.borderedProminent).disabled(model.anchors.isEmpty)
                }
            }.padding(20).frame(minWidth: 350, minHeight: 295)
        }
    }
}
