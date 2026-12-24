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

        // A value may be correct while its notation changed. Report only
        // observable separators, without interpreting dates, units or locale.
        var changesSeparator: Bool {
            func gaps(_ text: String) -> [Substring] {
                guard let first = text.firstIndex(where: \.isNumber),
                    let last = text.lastIndex(where: \.isNumber)
                else { return [] }
                return text[first...last].split(whereSeparator: \.isNumber)
            }
            func isSeparator(_ gap: Substring) -> Bool {
                gap.count <= 8 && !gap.contains(where: \.isNewline)
                    && gap.trimmingCharacters(in: .whitespaces).count <= 1
            }
            let old = gaps(before)
            let new = gaps(after)
            return old.count == new.count
                && zip(old, new).contains {
                    $0 != $1 && isSeparator($0) && isSeparator($1)
                }
        }
    }
    struct File: Identifiable {
        let id: URL
        let title: String
        var hunks = [Hunk]()
        var available = true
    }
    let revision: UUID
    let files: [File]
    let summary: String
    private var checkpoint: [AssistantCheckpoint.Change]?
    private var reviewingLinks = false
    private var discussion: String?
    private var noEdits = [String]()
    private var validateDecision: PullDecisionReview.Check?
    private var verification: Task<Void, Never>?
    @Published private var checking = false
    @Published private var outdated = false
    var isCheckpoint: Bool { checkpoint != nil }

    init(files: [File], summary: String, selected: Set<Int>) {
        revision = UUID()
        self.files = files
        reviewingLinks = true
        self.summary = summary
        self.selected = selected
    }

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
        if let check = model.decisionChecks[batch] {
            let revision = model.revision
            validateDecision = { [weak model] in
                guard let model, model.revision == revision, !model.stale else { return false }
                let current = await check()
                guard !Task.isCancelled, model.revision == revision else { return false }
                if !current { model.stale = true }
                return current && !model.stale
            }
        }
        revision = model.revision
        let context = model.findings.items[index].question
        if validateDecision != nil {
            discussion = context
            summary = model.findings.summary
        } else {
            summary = context ?? model.findings.summary
        }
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
        if validateDecision != nil, let project {
            let covered = Set(groups.map(\.id))
            noEdits = project.files.filter { !covered.contains($0.url) }.map { $0.url.lastPathComponent }
        }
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
                width: min(files.count > 1 ? 960 : 660, max(390, host.frame.width - 56)),
                height: min(565, max(335, host.frame.height - 96))))
        host.beginSheet(window) { [weak self] result in
            self?.window.contentViewController = nil
            done(result == .OK)
        }
    }

    func close(_ result: NSApplication.ModalResponse = .cancel) {
        guard result == .OK, let validateDecision else {
            verification?.cancel()
            window.sheetParent?.endSheet(window, returnCode: result)
            return
        }
        guard !checking, !outdated else { return }
        checking = true
        verification = Task {
            let current = await validateDecision()
            guard !Task.isCancelled else { return }
            checking = false
            guard current else {
                outdated = true
                return
            }
            window.sheetParent?.endSheet(window, returnCode: .OK)
        }
    }

    private struct Preview: View {
        @ObservedObject var model: AssistantProposalReview
        @State private var selectedOnly = false
        @Environment(\.colorScheme) private var appearance

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if model.files.count > 1 || model.files.first?.hunks.count != 1 {
                    Picker(proposalReviewString("title"), selection: $selectedOnly) {
                        Text(proposalReviewString("all")).tag(false)
                        Text(proposalReviewString("selected", model.selected.count)).tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !model.summary.isEmpty {
                            Text(verbatim: model.summary).textSelection(.enabled).fixedSize(
                                horizontal: false, vertical: true)
                        }
                        if let discussion = model.discussion {
                            ReviewDisclosure(title: decisionString("title")) {
                                Text(verbatim: discussion).textSelection(.enabled).frame(
                                    maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if !model.noEdits.isEmpty {
                            Text(verbatim: decisionString("noEdits") + " · " + model.noEdits.joined(separator: ", "))
                                .foregroundStyle(.secondary)
                        }
                        let files = model.files.filter { file in
                            !selectedOnly || file.hunks.contains { model.selected.contains($0.id) }
                        }
                        let columns: [GridItem] =
                            files.count > 1
                            ? [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)]
                            : [GridItem(.flexible(), alignment: .top)]
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                            ForEach(files) { file in
                                page(file)
                            }
                        }
                    }
                    .font(.system(size: 15)).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .disabled(model.checking || model.outdated)
                Text(
                    model.outdated
                        ? decisionString("stale") : proposalReviewString(model.isCheckpoint ? "scope" : "hint")
                ).font(.callout).foregroundStyle(
                    .secondary
                ).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if model.checking {
                        ProgressView().controlSize(.small)
                        Text(decisionString("waiting"))
                    }
                    Spacer()
                    Button(assistantString("Cancel")) { model.close() }.keyboardShortcut(.cancelAction)
                    Button(
                        model.isCheckpoint
                            ? proposalReviewString("include") : proposalReviewString("apply", model.anchors.count)
                    ) { model.close(.OK) }
                    .buttonStyle(.borderedProminent).disabled(model.anchors.isEmpty || model.checking || model.outdated)
                }
            }.padding(16).frame(minWidth: 350, minHeight: 295)
        }

        private func page(_ file: File) -> some View {
            let hunks = file.hunks.filter { !selectedOnly || model.selected.contains($0.id) }
            return VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(verbatim: file.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                } icon: {
                    Image(systemName: "doc.text").foregroundStyle(Color.accentColor)
                }.padding(.trailing, 12)
                ForEach(hunks) { hunk in
                    Divider()
                    Toggle(
                        isOn: Binding(
                            get: { model.selected.contains(hunk.id) },
                            set: { include in
                                if include { model.selected.insert(hunk.id) } else { model.selected.remove(hunk.id) }
                            }
                        )
                    ) {
                        Text(verbatim: hunk.reason).fontWeight(.medium)
                            .fixedSize(horizontal: false, vertical: true)
                    }.toggleStyle(.checkbox).reviewHover().disabled(!file.available)
                    if !hunk.heading.isEmpty {
                        Text(verbatim: hunk.heading).font(.callout).foregroundStyle(.secondary)
                    }
                    if !hunk.before.isEmpty { ReviewPassage(text: hunk.before, added: false) }
                    if !hunk.after.isEmpty { ReviewPassage(text: hunk.after, added: true) }
                    if !model.isCheckpoint && !model.reviewingLinks && hunk.changesSeparator {
                        Label(proposalReviewString("separator"), systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(EvidencePaper(dark: appearance == .dark))
            .accessibilityElement(children: .contain)
        }
    }
}
