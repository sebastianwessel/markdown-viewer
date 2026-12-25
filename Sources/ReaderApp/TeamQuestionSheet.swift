import AppKit
import SwiftUI

private enum QuestionDestination {
    case folder
    case open
    case comment(String)
}

struct ShareQuestion: View {
    let item: TeamQuestion

    var body: some View {
        ShareLink(item: item.shareText) {
            Label(maintenanceString("share"), systemImage: "square.and.arrow.up")
        }
        .help(maintenanceString("share"))
    }
}

struct TeamQuestionRow: View {
    let item: TeamQuestion
    var canShare: Bool? = nil
    let open: () -> Void

    var body: some View {
        if let canShare {
            ReviewResultRow {
                summary
            } actions: {
                Button(knowledgeString("discussion"), action: open)
                    .accessibilityLabel(knowledgeString("discussion") + " · " + item.question)
                ShareQuestion(item: item).labelStyle(.iconOnly).disabled(!canShare)
            }
        } else {
            Button(action: open) {
                HStack {
                    summary
                    Image(systemName: "chevron.forward").font(.callout.weight(.medium))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .padding(8)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).reviewHover()
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.question).fontWeight(.medium).lineLimit(3)
            Text(verbatim: item.sourcePaths)
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle).help(item.sourcePaths)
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
extension ReaderWindow {
    func reviewTeamQuestion(_ issue: KnowledgeIndex.Issue) {
        guard let folder = relatedPassages.folder, folder.authorized, let snapshot = folder.snapshot,
            folder.reviewEvidence.contains(where: { $0.id == issue.id && $0.fingerprint == issue.fingerprint })
        else { return }
        guard let item = snapshot.team.existing(for: issue) ?? TeamQuestion(issue: issue, root: folder.root)
        else { return }
        presentTeamQuestion(item, folder: folder, suggestion: item.suggestedQuestion(for: issue))
    }

    func reviewTeamQuestion(_ record: TeamQuestion) {
        guard let folder = relatedPassages.folder, folder.authorized,
            let item = folder.snapshot?.team.records.first(where: { $0.file == record.file && $0.bytes == record.bytes }
            )
        else { return }
        presentTeamQuestion(item, folder: folder)
    }

    private func presentTeamQuestion(_ item: TeamQuestion, folder: FolderReview, suggestion: String? = nil) {
        guard let parent = window, parent.attachedSheet == nil, item.root == knowledgeRoot,
            let grant = ProjectFolderIdentity(item.root)
        else { return }
        let checkout = GitInspection.root(containing: item.root)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 525),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = knowledgeString(item.bytes == nil ? "ask" : "discussion")
        let sizing = ReviewSheetSize()
        let sheet = TeamQuestionSheet(
            sizing: sizing, folder: folder, item: item, suggestion: suggestion, action: item.actions[0]
        ) {
            [weak panel, weak self, weak folder] proposal, destination in
            guard let self, let panel, let parent = panel.sheetParent else { return false }
            guard let proposal else {
                parent.endSheet(panel)
                return true
            }
            guard let folder, folder.authorized, folder === relatedPassages.folder else { return false }
            do {
                switch destination {
                case .comment(let text):
                    let write = Task.detached(priority: .userInitiated) {
                        try proposal.savePrivate(text, grant: grant, checkout: checkout)
                    }
                    try await write.value
                    parent.endSheet(panel)
                    folder.savedPrivateQuestion()
                case .open:
                    let check = Task.detached(priority: .userInitiated) {
                        try proposal.verify(grant: grant, checkout: checkout, recordOnly: true)
                    }
                    try await withTaskCancellationHandler(
                        operation: { try await check.value }, onCancel: { check.cancel() })
                    guard !Task.isCancelled, folder.authorized, let visit = onOpenSourceTab,
                        panel.sheetParent === parent
                    else {
                        return false
                    }
                    parent.endSheet(panel)
                    if let target = visit(proposal.file), target !== self, target.knowledgeRoot == proposal.root {
                        target.rememberPassageReturn(to: self) { [weak folder] in folder?.refresh(delayed: true) }
                    }
                case .folder:
                    guard let writingSessions else { return false }
                    try await writingSessions.reserveFiles(proposal.files) {
                        let write = Task.detached(priority: .userInitiated) {
                            try proposal.save(grant: grant, checkout: checkout)
                        }
                        try await write.value
                    }
                    parent.endSheet(panel)
                    writingSessions.onSave?(proposal.file)
                    folder.showQuestions(savedID: proposal.id)
                    folder.refresh()
                }
                return true
            } catch {
                if !Task.isCancelled { folder.refresh() }
                return false
            }
        }
        sizing.install(
            sheet, in: panel, minimum: NSSize(width: 380, height: 345),
            preferred: NSSize(
                width: min(490, max(380, parent.frame.width - 30)),
                height: min(525, max(345, parent.frame.height - 95))))
        parent.beginSheet(panel) { _ in panel.orderOut(nil) }
    }
}

private struct TeamQuestionSheet: View {
    let sizing: ReviewSheetSize
    @ObservedObject var folder: FolderReview
    @State var item: TeamQuestion
    let suggestion: String?
    @State var action: TeamQuestion.Action
    let finish: @MainActor (TeamQuestion?, QuestionDestination) async -> Bool
    @AppStorage("FolderQuestionAuthor") private var savedAuthor = ""
    @State private var privateNote = false
    @State private var remember = false
    @State private var author = ""
    @State private var text = ""
    @State private var checked = false
    @State private var opening: Task<Void, Never>?
    @State private var saving = false
    private var busy: Bool { opening != nil || saving }
    @State private var failed = false
    @FocusState private var composing: Bool

    private var fresh: Bool { item.bytes == nil }
    private var proposal: TeamQuestion? { item.proposal(author: author, text: text, action: action, checked: checked) }

    var body: some View {
        let update =
            folder.snapshot?.teamUpdate(
                for: item, action: action, changes: folder.filter == .integrity ? folder.checkedChanges : nil
            ) ?? .conflict
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if fresh {
                        Picker(maintenanceString("destination"), selection: $privateNote) {
                            Text(maintenanceString("folder")).tag(false)
                            Text(maintenanceString("private")).tag(true)
                        }.pickerStyle(.segmented).labelsHidden()
                    } else {
                        history
                    }
                    if fresh && suggestion != nil {
                        DisclosureGroup {
                            evidence
                        } label: {
                            Text(verbatim: item.sourcePaths).lineLimit(2).truncationMode(.middle)
                        }
                    } else {
                        evidence
                    }
                    if item.needsCheck {
                        ReviewWarning(message: teamString("changed"))
                    }
                    if item.available {
                        Divider()
                        composer(current: update.isCurrent)
                        if !privateNote, update.isCurrent, let proposal {
                            DisclosureGroup(decisionRecordString("Markdown preview")) {
                                Text(verbatim: proposal.markdown).font(.callout.monospaced())
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if privateNote {
                        Label(maintenanceString("privateHint", item.sources.first?.label ?? ""), systemImage: "lock")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        destination(current: update.isCurrent)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }
            .fitReviewSheet(sizing)
            .disabled(busy)
            if busy {
                ReviewActivityLine(
                    saving
                        ? (privateNote ? maintenanceString("savingPrivate") : teamString("saving"))
                        : relatedString("localProgress"))
            } else if folder.checking {
                ReviewActivityLine(relatedString("localProgress"), cancel: folder.stop)
            } else {
                status(update)
            }
            HStack {
                Spacer()
                Button(opening == nil ? reviewString("Cancel") : assistantString("Stop")) {
                    if let opening {
                        opening.cancel()
                    } else {
                        perform(nil)
                    }
                }.keyboardShortcut(.cancelAction).disabled(saving)
                if item.available {
                    Button(maintenanceString(privateNote ? "savePrivate" : "save")) {
                        if privateNote { perform(item, to: .comment(text)) } else { perform(proposal) }
                    }
                    .disabled(
                        busy || folder.checking || !update.isCurrent
                            || (privateNote ? !TeamQuestion.validText(text) : proposal == nil)
                    )
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }.padding(18)
            .onAppear {
                if !savedAuthor.isEmpty && author.isEmpty {
                    author = savedAuthor
                    remember = true
                }
                if fresh {
                    if let suggestion, text.isEmpty { text = TeamQuestion.inputLine(suggestion) }
                    if item.owner.isEmpty { item.owner = item.suggestedOwner ?? "" }
                    composing = true
                }
            }
    }

    @ViewBuilder private var evidence: some View {
        ForEach(item.sources.indices, id: \.self) { i in
            let source = item.sources[i]
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: source.label).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: source.passage?.quote ?? passageString("unavailable"))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private func destination(current: Bool) -> some View {
        let path = item.root.lastPathComponent
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label {
                    Text(verbatim: path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                } icon: {
                    Image(systemName: "folder")
                }
                .help(item.file.path)
                if !fresh {
                    Spacer(minLength: 0)
                    ShareQuestion(item: item).labelStyle(.iconOnly)
                        .disabled(!text.isEmpty || !current || folder.checking)
                    Button(teamString("open")) { perform(item, to: .open) }
                        .buttonStyle(.link).fixedSize().disabled(!text.isEmpty || !current)
                }
            }
            Text(maintenanceString("visibility")).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private func status(_ update: TeamQuestions.Update) -> some View {
        switch update {
        case .reload(let latest):
            ReviewWarning(message: teamString("updated"))
            Button(teamString("reload"), systemImage: "arrow.clockwise") {
                item = latest
                checked = false
                failed = false
            }
        case .conflict:
            ReviewWarning(message: teamString("conflict"))
        case .current:
            if failed { ReviewWarning(message: teamString("failed")) }
        }
        if folder.authorized && (failed && update.isCurrent || folder.snapshot == nil) {
            Button(passageString("refresh"), systemImage: "arrow.clockwise") {
                failed = false
                folder.refresh()
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: item.question).font(.headline)
            Text(verbatim: item.askedBy + " · " + item.status).foregroundStyle(.secondary)
            if let latest = item.messages.last {
                if item.messages.count > 1 {
                    DisclosureGroup(assistantString("Earlier messages")) {
                        ForEach(item.messages.indices.dropLast(), id: \.self) { i in
                            message(item.messages[i])
                        }
                    }
                }
                message(latest)
            }
            Divider()
        }.textSelection(.enabled)
    }

    private func message(_ message: TeamQuestion.Message) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: teamString(message.action.rawValue) + " · " + message.author)
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            Text(verbatim: message.text).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lineInput(_ value: Binding<String>) -> Binding<String> {
        Binding(get: { value.wrappedValue }, set: { value.wrappedValue = TeamQuestion.inputLine($0) })
    }

    private func participant(_ key: String, value: Binding<String>) -> some View {
        let label = teamString(key)
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout.weight(.medium)).accessibilityHidden(true)
            TextField("", text: lineInput(value)).accessibilityLabel(label)
        }
    }

    private func composer(current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !fresh && item.actions.count > 1 {
                Picker(teamString("action"), selection: $action) {
                    ForEach(item.actions, id: \.self) { choice in
                        Text(teamString(choice.rawValue)).tag(choice)
                    }
                }.pickerStyle(.segmented).labelsHidden().disabled(!current)
                    .onChange(of: action) { _, _ in checked = false }
            } else if !fresh {
                Text(teamString(action.rawValue)).font(.headline).accessibilityAddTraits(.isHeader)
            }
            let label = teamString(fresh ? "question" : action == .resolve ? "reason" : "message")
            if fresh || action == .resolve { Text(label).font(.callout.weight(.medium)).accessibilityHidden(true) }
            TextField(label, text: lineInput($text), axis: .vertical)
                .lineLimit(2...5).accessibilityLabel(label).focused($composing)
            if !TeamQuestion.validText(text) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ReviewWarning(message: teamString("invalidText"))
            }
            if !privateNote {
                HStack(alignment: .bottom) {
                    participant("author", value: $author)
                    if fresh { participant("owner", value: $item.owner) }
                }
                if [author, item.owner].contains(where: {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !TeamQuestion.validName($0)
                }) {
                    ReviewWarning(message: teamString("invalidName"))
                }
                Toggle(maintenanceString("remember"), isOn: $remember).font(.callout)
            }
            if current && action == .resolve { Toggle(teamString("confirm"), isOn: $checked) }
        }.textFieldStyle(.roundedBorder)
    }

    private func perform(_ proposal: TeamQuestion?, to destination: QuestionDestination = .folder) {
        guard !busy else { return }
        failed = false
        let task = Task { @MainActor in
            let success = await finish(proposal, destination)
            if success, proposal != nil, case .folder = destination { savedAuthor = remember ? author : "" }
            failed = !Task.isCancelled && !success
            opening = nil
            saving = false
        }
        if case .open = destination { opening = task } else { saving = proposal != nil }
    }
}
