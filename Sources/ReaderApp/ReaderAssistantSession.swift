import AppKit
import CryptoKit
import ReaderRendering

/// Owns the live conversation and the tab's unsent questions across mode
/// changes. Reading and draft sessions never share selected text or approvals.
@MainActor
final class ReaderAssistantSession {
    typealias Version = WorkspaceFile.Version

    private let inspector: ReaderInspector
    private var drafts = AssistantDrafts()
    private var version: Version?
    private var editing = false
    private(set) var citations: ReaderAssistantCitations?
    var active: ReviewAssistant? { citations?.assistant }
    private let draftIdentity = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        .appendingPathComponent("Untitled.md")

    init(inspector: ReaderInspector) {
        self.inspector = inspector
    }

    /// Keep only a fingerprint of a visible reading scope during editing.
    struct ReadingScope {
        fileprivate let url: URL
        fileprivate let version: Version
        fileprivate let selection: (range: NSRange, digest: SHA256.Digest)?
        var automatic: Bool { selection == nil }

        @MainActor
        func matches(url: URL?, version: Version?, text: NSTextView, focused: NSTextView?) -> Bool {
            guard self.url == url, self.version == version else { return false }
            guard let selection else { return true }
            guard focused === text, selection.range == text.selectedRange(),
                let span = Range(selection.range, in: text.string)
            else { return false }
            return SHA256.hash(data: Data(text.string[span].utf8)) == selection.digest
        }
    }

    func leaveReading(at url: URL?) -> ReadingScope? {
        defer { retire() }
        guard let citations, inspector.sidebar.showsChat, !inspector.item.isCollapsed,
            let url, citations.assistant.sourceURL == url, let version
        else { return nil }
        switch citations.assistant.resumeReadingScope {
        case .document:
            return ReadingScope(url: url, version: version, selection: nil)
        case .selection:
            guard let selection = citations.selection else { return nil }
            let digest = SHA256.hash(data: Data(selection.text.utf8))
            return ReadingScope(url: url, version: version, selection: (selection.range, digest))
        default: return nil
        }
    }

    func open(
        in owner: ReaderWindow, target: NSTextView?, readingVersion: Version?, pull: Bool,
        configure: (ReviewAssistant) -> Void, didClose: @escaping () -> Void
    ) {
        guard let window = owner.window else { return }
        let comparison = owner.comparison
        let writer = owner.writer
        let documentURL = owner.documentURL ?? draftIdentity
        let input = comparison.summaryInput
        let snapshot = input?.snapshot
        let selection = ReaderAssistantCitations.Selection(target)
        if let citations, citations.revision == input?.id {
            citations.updateSelection(selection)
            citations.reveal()
            return
        }
        guard
            let assistant = ReviewAssistant(
                document: documentURL, markdown: comparison.isActive || writer != nil ? nil : owner.readingSource,
                diff: snapshot?.diff, selection: selection?.text,
                current: snapshot?.new.flatMap { String(data: $0, encoding: .utf8) },
                previous: snapshot?.old.flatMap { String(data: $0, encoding: .utf8) }, draft: writer?.editor.string)
        else { return }
        retire()
        version = readingVersion
        editing = writer != nil
        let citations = ReaderAssistantCitations(
            owner: owner, inspector: inspector, assistant: assistant, revision: input?.id, selection: selection)
        self.citations = citations
        assistant.knowledgeOwner = owner
        assistant.onRevealChat = { [weak citations] in citations?.reveal() }
        var keptSource = false
        assistant.panel.onPresentBrief = { [weak owner, weak assistant] view, onClose in
            guard let owner, let assistant, owner.activeAssistant === assistant else { return }
            let pairSource = assistant.hasSummary && !keptSource
            if pairSource { keptSource = true }
            owner.presentAnalysis(view, pairSource: pairSource, onClose: onClose)
            owner.findingsSource?.refreshSummaryButton()
        }
        assistant.panel.onDismissBrief = { [weak owner] view in
            owner?.dismissReviewBrief(view)
        }
        if pull, let id = input?.id {
            assistant.panel.onReviewPull = { [weak owner] in owner?.presentPullReport(id) }
        }
        assistant.onClearHighlights = { [weak comparison, weak citations] in
            guard citations != nil else { return }
            comparison?.clearAssistantHighlights()
        }
        assistant.onEvidence = { [weak citations] scope, items, selected, scroll in
            citations?.follow(scope, items: items, selected: selected, scroll: scroll) ?? false
        }
        assistant.onAction = { [weak owner, weak assistant] scope, action, source in
            guard let assistant, owner?.activeAssistant === assistant else { return }
            owner?.assistantAction(scope, action: action, source: source, from: assistant)
        }
        assistant.timeline =
            comparison.timeline.available && !comparison.isActive && writer == nil ? comparison.timeline : nil
        configure(assistant)
        let revision = [snapshot?.baseCommit, snapshot?.currentCommit].compactMap { $0 }.joined(separator: "/")
        assistant.configure(
            summary: input == nil ? nil : inspector.sidebar.summary, revision: revision, pull: pull,
            writer: writer != nil)
        if let before = writer?.assistantCheckpoint { assistant.restoreCheckpoint(before) }
        assistant.onClose = { [weak self, weak assistant] in
            guard let self, let assistant, self.active === assistant else { return }
            self.citations = nil
            didClose()
            self.inspector.detachChat()
        }
        if writer == nil,
            let draft = drafts.take(
                at: documentURL, version: readingVersion, revisions: assistant.questionRevisions)
        {
            assistant.restoreQuestion(draft)
        }
        inspector.present(assistant, in: window, comparing: comparison.isActive)
    }

    func retire() {
        guard let active else { return }
        if !editing, let version, let question = active.unsentQuestion {
            drafts.save(question, at: active.sourceURL, version: version, revisions: active.questionRevisions)
        }
        active.close()
    }

    func didSave(_ url: URL, replacing prior: Version?, with saved: Version?) {
        drafts.didSave(url, replacing: prior, with: saved)
        version = saved
    }

    func didReloadUnchanged(_ newVersion: Version?) {
        if version?.file != newVersion?.file { retire() }
    }

    func display(reloading source: String?, version: Version?) {
        guard let source, active?.reloadProjectDocument(source) == true else { return retire() }
        self.version = version
        citations?.forgetSelection()
    }

    func move(_ source: URL, to destination: URL?) { drafts.move(source, to: destination) }
    func forget(_ url: URL) { drafts.forget(url) }

    func close() {
        active?.close()
        drafts = AssistantDrafts()
    }
}
