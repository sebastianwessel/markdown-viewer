import AppKit
import SwiftUI

struct TeamQuestionRow: View {
    let item: TeamQuestion
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.question).fontWeight(.medium).lineLimit(3)
                if let latest = item.messages.last {
                    Text(verbatim: latest.author + " · " + latest.text).lineLimit(2)
                }
                Label(
                    item.status,
                    systemImage: item.needsCheck
                        ? "arrow.clockwise"
                        : item.resolved ? "checkmark.circle" : "bubble.left.and.bubble.right"
                )
                .font(.callout).foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading).contentShape(Rectangle())
        }.buttonStyle(.plain).reviewHover()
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
        let sheet = TeamQuestionSheet(folder: folder, item: item, suggest: suggest, action: item.actions[0]) {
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
                    if let target = visit(proposal.file), target !== self, target.knowledgeRoot == proposal.root {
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
    @ObservedObject var folder: FolderReview
    @State var item: TeamQuestion
    let suggest: Bool
    @State var action: TeamQuestion.Action
    let finish: @MainActor (TeamQuestion?, Bool) async -> Bool
    @State private var author = ""
    @State private var text = ""
    @State private var checked = false
    @State private var busy = false
    @State private var failed = false
    @FocusState private var composing: Bool

    private var fresh: Bool { item.bytes == nil }
    private var proposal: TeamQuestion? { item.proposal(author: author, text: text, action: action, checked: checked) }

    var body: some View {
        let update = folder.snapshot?.teamUpdate(for: item, action: action) ?? .conflict
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if fresh {
                        Label(knowledgeString("ask"), systemImage: "bubble.left.and.bubble.right")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                    } else {
                        history
                    }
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
                        composer(current: update.isCurrent)
                        if update.isCurrent, let proposal {
                            DisclosureGroup(decisionRecordString("Markdown preview")) {
                                Text(verbatim: proposal.markdown).font(.callout.monospaced())
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    let path = item.root.lastPathComponent + "/" + item.id
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Label {
                                Text(verbatim: path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            } icon: {
                                Image(systemName: "folder")
                            }
                            .help(item.file.path)
                            if !fresh {
                                Button(teamString("open")) { perform(item, open: true) }
                                    .buttonStyle(.link).fixedSize().disabled(!text.isEmpty || !update.isCurrent)
                            }
                        }
                        Text(teamString("visibility")).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }
            switch update {
            case .reload(let latest):
                Text(teamString("updated")).fixedSize(horizontal: false, vertical: true)
                Button(teamString("reload"), systemImage: "arrow.clockwise") {
                    item = latest
                    checked = false
                    failed = false
                }
            case .conflict:
                Label(teamString("conflict"), systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            case .current:
                if failed { Text(teamString("failed")).fixedSize(horizontal: false, vertical: true) }
            }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(localized("Cancel")) { perform(nil) }.keyboardShortcut(.cancelAction)
                if item.available {
                    Button(teamString("save")) { perform(proposal) }.disabled(!update.isCurrent || proposal == nil)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }.disabled(busy).padding(18)
            .onAppear {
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

    private func composer(current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !fresh {
                Picker(teamString("action"), selection: $action) {
                    ForEach(item.actions, id: \.self) { choice in
                        Text(teamString(choice.rawValue)).tag(choice)
                    }
                }.pickerStyle(.segmented).labelsHidden().disabled(!current)
            }
            let label = teamString(fresh ? "question" : action == .resolve ? "reason" : "message")
            if fresh { Text(label).font(.callout.weight(.medium)).accessibilityHidden(true) }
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
            if current && action == .resolve { Toggle(teamString("confirm"), isOn: $checked) }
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
