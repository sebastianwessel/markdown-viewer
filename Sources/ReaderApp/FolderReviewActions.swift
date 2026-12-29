import ReaderRendering
import SwiftUI

func folderAction(_ key: String) -> String { localized(key, table: "FolderActions") }

private struct FolderDraftTarget: View {
    let path: String
    let line: Int?

    var body: some View {
        let title = [path, line.map { proposalReviewString("line", $0) }].compactMap { $0 }.joined(separator: " · ")
        Label(title, systemImage: "doc.text")
            .font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle).help(title)
    }
}

struct FolderCorrectionActions: View {
    @ObservedObject var model: FolderReview
    let item: KnowledgeIndex.Issue
    let fix: KnowledgeFix
    @Bindable var input: FolderReviewInput
    @State private var focused = false
    @State private var composing = false

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.inset) {
            FolderDraftTarget(path: model.path(item.source), line: item.source.sourceLine)
            ComparedInstructions(fix: fix).equatable().textSelection(.enabled)
            if model.canOpenDraft {
                if input.mode == .declined {
                    Label(suggestionString("declined"), systemImage: "xmark.circle").foregroundStyle(.secondary)
                    Button(suggestionString("restore"), systemImage: "arrow.uturn.backward") { input.reset() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("FolderRestore")
                } else {
                    if input.mode == .adjusting {
                        let label = folderAction("wording")
                        Text(label).font(.headline)
                        MarkdownComposer(text: $input.wording, label: label, focused: $focused, composing: $composing)
                            .frame(minHeight: 150, idealHeight: 170, maxHeight: 240)
                        if input.wording.contains(where: \.isNewline) {
                            Text(folderAction("oneLine")).foregroundStyle(.secondary)
                        }
                    }
                    ReviewCardActions {
                        Button(folderAction("accept"), systemImage: "checkmark") {
                            guard !composing else { return }
                            model.act(on: item)
                        }
                        .buttonStyle(.borderedProminent).tint(.accentColor)
                        .disabled(composing || (input.mode == .adjusting && !canAccept))
                        .accessibilityIdentifier("FolderAccept")
                        .accessibilityHint(suggestionString("draft"))
                        if input.mode == .adjusting {
                            Button(writingString("cancel")) {
                                composing = false
                                input.reset()
                            }
                        } else {
                            Button(suggestionString("decline"), systemImage: "xmark") { input.mode = .declined }
                                .accessibilityIdentifier("FolderDecline")
                            Button(folderAction("adjust"), systemImage: "pencil") {
                                input.wording = fix.replacement
                                input.mode = .adjusting
                                focused = true
                            }.accessibilityIdentifier("FolderAdjust")
                        }
                    }
                    Text(suggestionString("draft")).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .reviewCard(selected: false)
    }

    private var canAccept: Bool {
        fix.change.canUseWording(input.wording) && input.wording.utf8.count <= ReaderFileData.markdownLimit
    }
}

struct FolderAmendmentActions: View {
    @ObservedObject var model: FolderReview
    let amendment: FolderAmendment
    @Bindable var input: FolderReviewInput
    @State private var focused = false
    @State private var composing = false

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.inset) {
            FolderDraftTarget(path: model.path(amendment.item.source), line: amendment.item.source.sourceLine)
            switch amendment.form {
            case .task:
                task
            case .fields(let fields, let table):
                answer(fields, table: table)
            case .instruction:
                compose(folderAction("instruction"), text: $input.wording)
                submit
            }
            Text(folderAction("unsaved")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .reviewCard(selected: false)
    }

    @ViewBuilder private var task: some View {
        if input.mode == .details {
            compose(folderAction("details"), text: $input.wording)
            Toggle(folderAction("done"), isOn: $input.done)
            submit
        } else {
            ReviewCardActions {
                Button(folderAction("done"), systemImage: "checkmark.square") { model.apply(amendment, complete: true) }
                    .buttonStyle(.borderedProminent).tint(.accentColor)
                    .accessibilityIdentifier("FolderComplete")
                    .accessibilityHint(folderAction("unsaved"))
                Button(folderAction("details"), systemImage: "plus") {
                    input.mode = .details
                    focused = true
                }.accessibilityIdentifier("FolderDetails")
            }
        }
    }

    @ViewBuilder private func answer(_ fields: [KnowledgeRule.MissingField], table: Bool) -> some View {
        if fields.count > 1 {
            Picker(folderAction("field"), selection: $input.field) {
                ForEach(fields.indices, id: \.self) { i in
                    Text(verbatim: "\(i + 1) · " + fields[i].label).tag(i)
                }
            }.disabled(composing)
        }
        let index = input.field
        let text = Binding(get: { input.answers[index] ?? "" }, set: { input.answers[index] = $0 })
        compose(folderAction("answer"), text: text).id(index)
        if table {
            Text(folderAction("table")).font(.callout).foregroundStyle(.secondary)
        }
        if let result = amendment.replacement(for: input.response) {
            ReviewPassage(text: result, added: true)
        }
        submit
    }

    @ViewBuilder private func compose(_ label: String, text: Binding<String>) -> some View {
        Text(label).font(.headline)
        MarkdownComposer(text: text, label: label, focused: $focused, composing: $composing)
            .frame(minHeight: 150, idealHeight: 170, maxHeight: 240)
    }

    private var submit: some View {
        ReviewCardActions {
            Button(folderAction("apply"), systemImage: "square.and.pencil") {
                guard !composing else { return }
                model.apply(amendment)
            }
            .buttonStyle(.borderedProminent).tint(.accentColor)
            .disabled(composing || amendment.replacement(for: input.response) == nil)
            .accessibilityIdentifier("FolderApply")
            if input.mode == .details {
                Button(writingString("cancel")) {
                    composing = false
                    input.reset()
                }
            }
        }
    }
}
