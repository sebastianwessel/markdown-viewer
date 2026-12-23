import AppKit
import SwiftUI

struct TeamQuestionRows: View {
    let questions: TeamQuestions
    let query: String
    let open: (TeamQuestion) -> Void

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = questions.records.filter { item in
            term.isEmpty || item.question.localizedStandardContains(term) || item.status.localizedStandardContains(term)
                || item.sources.contains { $0.label.localizedStandardContains(term) }
                || item.messages.contains { $0.text.localizedStandardContains(term) }
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if visible.isEmpty { Text(knowledgeString("noMatch")).foregroundStyle(.secondary) }
                ForEach(visible) { item in
                    Button {
                        open(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.question).fontWeight(.medium).lineLimit(3)
                            Label(
                                item.status,
                                systemImage: item.needsCheck
                                    ? "arrow.clockwise"
                                    : item.resolved ? "checkmark.circle" : "bubble.left.and.bubble.right"
                            )
                            .font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }
}

@MainActor
extension ReaderWindow {
    func reviewTeamQuestion(_ issue: KnowledgeIndex.Issue) {
        guard let folder = relatedPassages.folder, folder.authorized, let snapshot = folder.snapshot,
            snapshot.issues.contains(where: { $0.id == issue.id && $0.fingerprint == issue.fingerprint })
        else { return }
        guard let item = snapshot.team.existing(for: issue) ?? TeamQuestion(issue: issue, root: folder.root)
        else { return }
        presentTeamQuestion(item, folder: folder, suggest: issue.kind == .changedCopy)
    }

    func reviewTeamQuestion(_ record: TeamQuestion) {
        guard let folder = relatedPassages.folder, folder.authorized,
            let item = folder.snapshot?.team.records.first(where: { $0.file == record.file && $0.bytes == record.bytes }
            )
        else { return }
        presentTeamQuestion(item, folder: folder)
    }

    private func presentTeamQuestion(_ item: TeamQuestion, folder: FolderReview, suggest: Bool = false) {
        guard let parent = window, parent.attachedSheet == nil, item.root == knowledgeRoot,
            let grant = ProjectFolderIdentity(item.root)
        else { return }
        let checkout = GitInspection.root(containing: item.root)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 525),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = knowledgeString(item.bytes == nil ? "ask" : "discussion")
        panel.contentMinSize = NSSize(width: 380, height: 345)
        let sheet = TeamQuestionSheet(item: item, suggest: suggest) {
            [weak panel, weak self, weak folder] proposal, open in
            guard let self, let panel, let parent = panel.sheetParent else { return false }
            guard let proposal else {
                parent.endSheet(panel)
                return true
            }
            guard let folder, folder.authorized, folder === relatedPassages.folder else { return false }
            do {
                if open {
                    let check = Task.detached(priority: .userInitiated) {
                        try proposal.verify(grant: grant, checkout: checkout, recordOnly: true)
                    }
                    try await check.value
                    guard folder.authorized, let visit = onOpenSourceTab, panel.sheetParent === parent else {
                        return false
                    }
                    parent.endSheet(panel)
                    if let target = visit(item.file), target !== self, target.knowledgeRoot == item.root {
                        target.rememberPassageReturn(to: self) { [weak folder] in folder?.refresh(delayed: true) }
                    }
                } else {
                    guard let writingSessions else { return false }
                    try await writingSessions.reserveFiles(proposal.files) {
                        let write = Task.detached(priority: .userInitiated) {
                            try proposal.save(grant: grant, checkout: checkout)
                        }
                        try await write.value
                    }
                    parent.endSheet(panel)
                    writingSessions.onSave?(proposal.file)
                    folder.refresh()
                }
                return true
            } catch {
                folder.refresh()
                return false
            }
        }
        let controller = NSHostingController(rootView: sheet)
        controller.sizingOptions = []
        panel.contentViewController = controller
        panel.setContentSize(
            NSSize(
                width: min(490, max(380, parent.frame.width - 30)),
                height: min(525, max(345, parent.frame.height - 95))))
        parent.beginSheet(panel) { _ in panel.orderOut(nil) }
    }
}

private struct TeamQuestionSheet: View {
    @State var item: TeamQuestion
    let suggest: Bool
    let finish: @MainActor (TeamQuestion?, Bool) async -> Bool
    @State private var action: TeamQuestion.Action = .reply
    @State private var author = ""
    @State private var text = ""
    @State private var checked = false
    @State private var busy = false
    @State private var failed = false
    @FocusState private var composing: Bool

    private var fresh: Bool { item.bytes == nil }
    private var proposal: TeamQuestion? { item.proposal(author: author, text: text, action: action, checked: checked) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !fresh { history }
                    Text(verbatim: item.root.lastPathComponent + "/" + item.id)
                        .font(.callout.monospaced()).textSelection(.enabled)
                    Text(teamString("visibility")).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                    ForEach(item.sources.indices, id: \.self) { i in
                        let source = item.sources[i]
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: source.label).font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: source.passage?.quote ?? passageString("unavailable"))
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    if item.needsCheck {
                        Label(teamString("changed"), systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if item.available {
                        Divider()
                        composer
                        if let proposal {
                            DisclosureGroup(decisionRecordString("Markdown preview")) {
                                Text(verbatim: proposal.markdown).font(.callout.monospaced())
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }
            if failed { Text(teamString("failed")).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if !fresh && text.isEmpty { Button(teamString("open")) { perform(item, open: true) } }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(localized("Cancel")) { perform(nil) }.keyboardShortcut(.cancelAction)
                if item.available {
                    Button(teamString("save")) { perform(proposal) }.disabled(proposal == nil)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }.disabled(busy).padding(18)
            .onAppear {
                if item.resolved { action = .reopen }
                if fresh {
                    if suggest && text.isEmpty { text = teamString("suggest") }
                    composing = true
                }
            }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: item.question).font(.headline)
            Text(verbatim: item.askedBy + " · " + item.status).foregroundStyle(.secondary)
            ForEach(item.messages.indices, id: \.self) { i in
                let message = item.messages[i]
                Text(verbatim: teamString(message.action.rawValue) + " · " + message.author).fontWeight(.medium)
                Text(verbatim: message.text).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
        }.textSelection(.enabled)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !fresh {
                Picker(teamString("action"), selection: $action) {
                    if item.resolved {
                        Text(teamString("Reopen")).tag(TeamQuestion.Action.reopen)
                    } else {
                        Text(teamString("Reply")).tag(TeamQuestion.Action.reply)
                    }
                    if !item.resolved || item.needsCheck {
                        Text(teamString("Resolve")).tag(TeamQuestion.Action.resolve)
                    }
                }.pickerStyle(.segmented).labelsHidden()
            }
            let label = teamString(fresh ? "question" : action == .resolve ? "reason" : "message")
            TextField(label, text: $text, axis: .vertical)
                .lineLimit(2...5).accessibilityLabel(label).focused($composing)
                .onChange(of: text) { _, value in
                    if value.contains(where: \.isNewline) {
                        text = value.split(whereSeparator: \.isNewline).joined(separator: " ")
                    }
                }
            HStack {
                TextField(teamString("author"), text: $author).accessibilityLabel(teamString("author"))
                if fresh { TextField(teamString("owner"), text: $item.owner).accessibilityLabel(teamString("owner")) }
            }
            if action == .resolve { Toggle(teamString("confirm"), isOn: $checked) }
        }.textFieldStyle(.roundedBorder)
    }

    private func perform(_ proposal: TeamQuestion?, open: Bool = false) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            failed = !(await finish(proposal, open))
            busy = false
        }
    }
}
