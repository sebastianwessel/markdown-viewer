import ReaderRendering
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
    private(set) var discussion: (title: String, text: String)?
    private var requiresPull = false
    private(set) var noEdits = [String]()
    private(set) var unmatchedNotice: String?
    private var validateDecision: PullDecisionReview.Check?
    private var verification: Task<Void, Never>?
    enum Verification { case ready, checking, stopped, outdated }
    @Published private(set) var verificationState = Verification.ready
    private var checking: Bool { verificationState == .checking }
    private var outdated: Bool { verificationState == .outdated }
    private var verificationTitle: String {
        requiresPull ? pullUpdateString("checking") : relatedString("localProgress")
    }
    private var guidance: String {
        if outdated { return requiresPull ? decisionString("stale") : workspaceAction("changed") }
        let hint = proposalReviewString(isCheckpoint ? "scope" : "hint")
        return verificationState == .stopped ? assistantString("Stopped.") + " " + hint : hint
    }
    var isCheckpoint: Bool { checkpoint != nil }
    var allowsSelection: Bool { files.count > 1 || files.first?.hunks.count != 1 }

    init(files: [File], summary: String, selected: Set<Int>, warning: String? = nil) {
        revision = UUID()
        self.files = files
        reviewingLinks = true
        self.summary = summary
        self.selected = selected
        unmatchedNotice = warning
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
    @Published var commentTopic: String?
    private let sizing = ReviewSheetSize()
    private let window = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)

    init?(model: AssistantOverview, index: Int, project: AssistantProject?, document: URL, source: String) {
        guard !model.stale, model.canReviewEdit(at: index),
            let batch = model.findings.items[index].proposalBatch, project?.current != false
        else { return nil }
        if let check = model.decisionChecks[batch] {
            requiresPull = check.requiresPull
            let revision = model.revision
            validateDecision = { [weak model] in
                guard let model, model.revision == revision, !model.stale else { return false }
                let current = await check.validate()
                guard !Task.isCancelled, model.revision == revision else { return false }
                if !current { model.stale = true }
                return current && !model.stale
            }
        }
        revision = model.revision
        let context = model.findings.items[index].question
        if let check = model.decisionChecks[batch] {
            let title = check.requiresPull ? decisionString("title") : ReaderWorkspaceDestination.comments.title
            discussion = context.map { (title, $0) }
            summary = model.findings.summary
            if !check.comments.isEmpty {
                let groups = CommentCollection.topicSections(check.comments)
                commentTopic = groups.count == 1 ? groups.first?.topic : ""
            }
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
                groups.append(File(id: url, title: project?.displayName(for: url) ?? url.lastPathComponent))
            }
            guard let position = groups.firstIndex(where: { $0.id == url }) else { return nil }
            groups[position].hunks.append(
                Hunk(id: i, heading: heading, reason: item.text, before: quote.quote, after: replacement))
            included.insert(i)
        }
        guard included.contains(index) else { return nil }
        files = groups
        let unmatched = model.findings.items[index].unmatchedEdits
        let skipped = Set(unmatched)
        if !unmatched.isEmpty {
            let names = skipped.sorted().map { ordinal -> String in
                guard ordinal > 0 else { return assistantDecisionString("unknown") }
                guard let project else { return document.lastPathComponent }
                guard ordinal <= project.files.count else { return assistantDecisionString("unknown") }
                return project.displayName(project.files[ordinal - 1])
            }
            unmatchedNotice = assistantDecisionString(
                "unmatched", unmatched.count, AssistantLanguage.fileList(names))
        }
        if validateDecision != nil, let project {
            let covered = Set(groups.map(\.id))
            noEdits = project.files.enumerated().compactMap { offset, file in
                covered.contains(file.url) || skipped.contains(offset + 1) ? nil : project.displayName(file)
            }
        }
        selected = included
    }

    var anchors: [Int] {
        files.filter(\.available).compactMap { file in file.hunks.first(where: { selected.contains($0.id) })?.id }
    }

    var canConfirm: Bool {
        !checking && !outdated && !selected.isEmpty
            && selected.isSubset(of: files.filter(\.available).flatMap { $0.hunks.map(\.id) })
    }

    func present(on host: NSWindow, done: @escaping (Bool) -> Void) {
        window.title = isCheckpoint ? assistantString("Review Since Checkpoint") : proposalReviewString("title")
        sizing.install(
            Preview(model: self), in: window, minimum: NSSize(width: 350, height: 295),
            preferred: NSSize(
                width: min(files.count > 1 ? 960 : 660, max(390, host.frame.width - 56)),
                height: min(565, max(335, host.frame.height - 96))))
        host.beginSheet(window) { [weak self] result in
            self?.verification?.cancel()
            self?.verification = nil
            self?.window.contentViewController = nil
            done(result == .OK)
        }
    }

    func stopChecking() {
        guard checking else { return }
        verification?.cancel()
        verification = nil
        verificationState = .stopped
    }

    func close(_ result: NSApplication.ModalResponse = .cancel) {
        guard result != .OK || canConfirm else { return }
        guard result == .OK, let validateDecision else {
            stopChecking()
            window.sheetParent?.endSheet(window, returnCode: result)
            return
        }
        let selection = selected
        let topic = commentTopic
        verificationState = .checking
        verification = Task {
            guard !Task.isCancelled else { return }
            let current = await validateDecision()
            guard !Task.isCancelled else { return }
            verification = nil
            guard current else {
                verificationState = .outdated
                return
            }
            guard selection == selected, topic == commentTopic else {
                verificationState = .stopped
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
                if model.files.count == 1, let file = model.files.first {
                    fileLabel(file).lineLimit(1).truncationMode(.middle).help(file.title)
                }
                if model.allowsSelection {
                    Picker(proposalReviewString("title"), selection: $selectedOnly) {
                        Text(proposalReviewString("all")).tag(false)
                        Text(proposalReviewString("selected", model.selected.count)).tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                        .disabled(model.selected.isEmpty)
                        .onChange(of: model.selected.isEmpty) { _, empty in
                            if empty { selectedOnly = false }
                        }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let warning = model.unmatchedNotice {
                            ReviewWarning(message: warning).accessibilityIdentifier("ProposalUnmatched")
                        }
                        if !model.summary.isEmpty && (model.reviewingLinks || model.discussion != nil) {
                            Text(verbatim: model.summary).textSelection(.enabled).fixedSize(
                                horizontal: false, vertical: true)
                        }
                        if let discussion = model.discussion {
                            ReviewDisclosure(title: discussion.title) {
                                Text(verbatim: discussion.text).textSelection(.enabled).frame(
                                    maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if model.commentTopic != nil {
                            let title = commentTopicString("shared")
                            LabeledContent(title) {
                                TextField(
                                    title,
                                    text: Binding(get: { model.commentTopic ?? "" }, set: { model.commentTopic = $0 }),
                                    prompt: Text(commentTopicString("keep"))
                                )
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("ProposalCommentTopic")
                                .help(commentTopicString("keep"))
                            }
                        }
                        if !model.noEdits.isEmpty {
                            Text(verbatim: decisionString("noEdits") + " · " + model.noEdits.joined(separator: ", "))
                                .foregroundStyle(.secondary)
                        }
                        let files = model.files.filter { file in
                            !selectedOnly || file.hunks.contains { model.selected.contains($0.id) }
                        }
                        if files.count == 1, let file = files.first {
                            page(file)
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)],
                                alignment: .leading, spacing: 16
                            ) {
                                ForEach(files) { file in page(file) }
                            }
                        }
                        if !model.summary.isEmpty && !model.reviewingLinks && model.discussion == nil {
                            ReviewDisclosure(title: evidenceString("context")) {
                                Text(verbatim: model.summary).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .font(.system(size: 15)).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .fitReviewSheet(model.sizing)
                .disabled(model.checking || model.outdated)
                if model.checking {
                    ReviewActivityLine(model.verificationTitle)
                } else if model.outdated {
                    ReviewWarning(message: model.guidance).font(.callout)
                } else {
                    Text(verbatim: model.guidance).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                HStack(spacing: ReaderChrome.gap) {
                    Spacer()
                    Button(assistantString(model.checking ? "Stop" : "Cancel")) {
                        if model.checking { model.stopChecking() } else { model.close() }
                    }.keyboardShortcut(.cancelAction)
                    Button(confirmationTitle) { model.close(.OK) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(model.isCheckpoint || model.commentTopic != nil ? nil : .defaultAction)
                        .disabled(!model.canConfirm)
                }
            }.padding(16)
        }

        private var confirmationTitle: String {
            if model.isCheckpoint { return proposalReviewString("include") }
            let count = model.anchors.count
            return count == 1 ? proposalReviewString("draft") : proposalReviewString("apply", count)
        }

        private func fileLabel(_ file: File) -> some View {
            Label {
                Text(verbatim: file.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "doc.text").foregroundStyle(Color.accentColor)
            }
        }

        private func page(_ file: File) -> some View {
            let hunks = file.hunks.filter { !selectedOnly || model.selected.contains($0.id) }
            return VStack(alignment: .leading, spacing: 12) {
                if model.files.count > 1 {
                    fileLabel(file).fixedSize(horizontal: false, vertical: true).padding(.trailing, 12)
                }
                ForEach(hunks) { hunk in
                    if model.files.count > 1 || hunk.id != hunks.first?.id { Divider() }
                    let reason = Text(verbatim: hunk.reason).fontWeight(.medium)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.allowsSelection || model.reviewingLinks || model.isCheckpoint {
                        Toggle(
                            isOn: Binding(
                                get: { model.selected.contains(hunk.id) },
                                set: { include in
                                    if include {
                                        model.selected.insert(hunk.id)
                                    } else {
                                        model.selected.remove(hunk.id)
                                    }
                                }
                            )
                        ) {
                            reason.frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
                                .contentShape(Rectangle())
                        }.toggleStyle(.checkbox).reviewHover().disabled(!file.available)
                            .accessibilityHint(file.title)
                    } else {
                        reason.textSelection(.enabled)
                    }
                    if !hunk.heading.isEmpty {
                        Text(verbatim: hunk.heading).font(.callout).foregroundStyle(.secondary)
                    }
                    if !model.isCheckpoint && !hunk.before.isEmpty && !hunk.after.isEmpty {
                        ComparedInstructions(
                            firstLabel: suggestionString("before"), first: hunk.before,
                            secondLabel: suggestionString("after"), second: hunk.after
                        ).equatable().textSelection(.enabled)
                    } else {
                        if !hunk.before.isEmpty { ReviewPassage(text: hunk.before, added: false) }
                        if !hunk.after.isEmpty { ReviewPassage(text: hunk.after, added: true) }
                    }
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
