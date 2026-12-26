import AppKit
import ReaderRendering
import SwiftUI
import UniformTypeIdentifiers

func decisionRecordString(_ key: String) -> String {
    localized(key, table: "DecisionRecord")
}

/// A proposal about one resolved request. Never include the document excerpt,
/// review responses, private context or other requests in the exported file.
struct ReviewDecisionRecord {
    fileprivate let draft: ReviewDraft
    fileprivate let root: URL
    var title = ""
    var decision = ""
    var verified = false
    var reviewQuestion = ""

    init(note: ReviewNote, document: URL, root: URL) throws {
        draft = ReviewDraft(url: document, note: note, source: nil)
        self.root = root
        try validate()
    }

    private func validate() throws {
        let note = draft.note
        guard note.resolved, note.intent != .note,
            !note.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            try ReviewStore(document: draft.url).load().contains(note)
        else { throw RecordError.changed }
    }

    var canSave: Bool {
        verified && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !decision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var markdown: String {
        // Indent the existing request as literal Markdown, including every
        // line of a path or comment containing markup.
        let request = [draft.path(in: root), draft.note.comment].joined(separator: "\n\n")
            .components(separatedBy: .newlines).map { "    " + $0 }.joined(separator: "\n")
        var sections = [
            "# " + title.trimmingCharacters(in: .whitespacesAndNewlines),
            "**" + decisionRecordString("Proposed") + "**",
            "## " + decisionRecordString("Context"),
            draft.note.intent.reviewTitle + " · " + draft.id.uuidString,
            request,
            "## " + decisionRecordString("Decision and rationale"),
            decision.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        // A team may opt into one portable question, including Markdown
        // links they supply. Do not copy personal source watches or chat.
        let question = reviewQuestion.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        if !question.isEmpty { sections.append("- [ ] " + question) }
        return sections.joined(separator: "\n\n") + "\n"
    }

    func save(to destination: URL) throws {
        guard canSave, destination.isFileURL, destination.pathExtension.lowercased() == "md",
            destination.standardizedFileURL.resolvingSymlinksInPath().path
                != draft.url.standardizedFileURL.resolvingSymlinksInPath().path
        else { throw RecordError.destination }
        try validate()
        // This excludes existing files, including hard links and dangling symlinks,
        // even if another process created one while the save panel was open.
        do {
            try Data(markdown.utf8).write(to: destination, options: .withoutOverwriting)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw RecordError.destination
        }
    }

    private enum RecordError: LocalizedError {
        case changed, destination
        var errorDescription: String? {
            switch self {
            case .changed: decisionRecordString("Reopen the request and check that it is still resolved.")
            case .destination: decisionRecordString("Choose a new Markdown file. Existing files cannot be replaced.")
            }
        }
    }

    @MainActor
    static func present(note: ReviewNote, document: URL, root: URL, on parent: NSWindow) {
        guard parent.attachedSheet == nil else { return }
        do {
            let record = try Self(note: note, document: document, root: root)
            let panel = record.makePanel()
            parent.beginSheet(panel) { _ in panel.orderOut(nil) }
        } catch { parent.presentError(error) }
    }

    @MainActor
    func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 492),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.title = decisionRecordString("Create Decision Record…")
        panel.isReleasedWhenClosed = false
        let editor = DecisionEditor(record: self) { [weak panel] proposal in
            guard let panel, let parent = panel.sheetParent else { return }
            guard let proposal else {
                parent.endSheet(panel)
                return
            }
            let save = NSSavePanel()
            save.nameFieldStringValue = "ADR-\(draft.id.uuidString.prefix(8)).md"
            save.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
            save.message = decisionRecordString("Choose a new Markdown file. Existing files cannot be replaced.")
            save.beginSheetModal(for: panel) { result in
                guard result == .OK, let destination = save.url else { return }
                do {
                    try proposal.save(to: destination)
                    parent.endSheet(panel)
                } catch { panel.presentError(error) }
            }
        }
        let host = NSHostingController(rootView: editor)
        panel.contentViewController = host
        let minimum = host.view.fittingSize
        panel.contentMinSize = minimum
        panel.setContentSize(NSSize(width: max(500, minimum.width), height: max(492, minimum.height)))
        return panel
    }
}

private struct DecisionEditor: View {
    @State var record: ReviewDecisionRecord
    @State private var preview = false
    @State private var composing = false
    let finish: (ReviewDecisionRecord?) -> Void

    var body: some View {
        let source = record.draft.path(in: record.root)
        VStack(alignment: .leading, spacing: ReaderChrome.inset) {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text(verbatim: source).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: "doc.text")
                }.font(.callout).foregroundStyle(.secondary).help(source)
                Text(verbatim: record.draft.note.comment)
                    .lineLimit(2).fontWeight(.medium).help(record.draft.note.comment)
                    .textSelection(.enabled)
            }
            TextField(decisionRecordString("Decision title"), text: $record.title)
                .textFieldStyle(.roundedBorder).font(.headline)
                .accessibilityLabel(decisionRecordString("Decision title"))
            Picker(decisionRecordString("Create Decision Record…"), selection: $preview) {
                Text(decisionRecordString("Decision and rationale")).tag(false)
                Text(decisionRecordString("Markdown preview")).tag(true)
            }.pickerStyle(.segmented).labelsHidden().disabled(composing)
            Group {
                if preview {
                    ScrollView {
                        Text(verbatim: record.markdown).font(.system(.body, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.accessibilityLabel(decisionRecordString("Markdown preview"))
                } else {
                    MarkdownComposer(
                        text: $record.decision, label: decisionRecordString("Decision and rationale"),
                        composing: $composing
                    )
                    .frame(minHeight: 154)
                }
            }
            .padding(10).frame(maxWidth: .infinity, minHeight: 110, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.separator, lineWidth: 0.5))
            if !preview {
                TextField(reviewSourceString("question"), text: $record.reviewQuestion)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(reviewSourceString("question"))
                    .help(reviewSourceString("questionHelp"))
                if !record.reviewQuestion.isEmpty {
                    Text(reviewSourceString("questionHelp")).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(decisionRecordString("I verified the fix in the document."), isOn: $record.verified)
            HStack {
                Spacer()
                Button(reviewString("Cancel")) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button(decisionRecordString("Save Proposal…")) { finish(record) }
                    .keyboardShortcut(.defaultAction).disabled(composing || !record.canSave)
            }
        }
        .padding(20).frame(minWidth: 450, minHeight: 440)
    }
}
