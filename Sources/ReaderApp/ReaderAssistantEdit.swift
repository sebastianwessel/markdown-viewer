import AppKit
import ReaderRendering

/// An immutable proposal bound to one source. The UI can outlive the analysis
/// that supplied it, and opening an editor can outlive the approval sheet.
@MainActor
struct ReaderAssistantEdit {
    private let edit: AssistantFileEdit
    private let source: String
    private let scope: ReviewAssistant.Scope
    private let projectEdit: Bool
    private let stillCurrent: () -> Bool
    private weak var decisionOrigin: ReaderWindow?
    private var decisionPull: GitHubReviewClient.Pull?
    private var comments: [CommentItem] = []
    private var topic: String?
    private var group: AssistantDraftGroup?

    static func propose(
        _ passage: AssistantEvidence, replacement value: String, scope: ReviewAssistant.Scope,
        source: String, assistant: ReviewAssistant, in origin: ReaderWindow
    ) {
        let review = assistant.analysis
        let revision = review.revision
        let proposals = review.proposals(for: passage)
        guard
            let edit = AssistantFileEdit(
                passage: passage, replacement: value, proposals: proposals, source: source,
                project: scope == .project ? assistant.project : nil)
        else { return }
        let valid = { [weak origin, weak assistant] in
            (origin?.activeAssistant === assistant || assistant?.explorationIsCurrent == true)
                && assistant?.analysis === review && review.revision == revision
                && assistant?.canEditExploration?() != false
                && !review.stale && proposals == review.proposals(for: passage)
        }
        if scope == .project {
            guard let project = assistant.project, let (url, _) = project.resolve(passage),
                let file = project.files.first(where: { $0.url == url }),
                let text = String(data: file.bytes, encoding: .utf8)
            else { return }
            let approved = assistant.approvedSelection(at: url, item: edit.item, replacement: edit.replacement)
            let decision = proposals.first?.proposalBatch.flatMap { review.decisionChecks[$0] }
            // Decisions require the grouped approval and its fresh thread check.
            guard decision == nil || approved else { return }
            // A worktree draft always lives in its own tab, including when
            // this file is the one currently shown in the pinned comparison.
            guard let target = origin.onOpenSourceTab?(url), target !== origin, target.documentURL == url else {
                return
            }
            if origin.reviewContent != nil { target.rememberPassageReturn(to: origin, assistant: assistant) {} }
            var proposal = Self(
                edit: edit, source: text, scope: .document, projectEdit: true,
                stillCurrent: { [weak assistant, weak target] in
                    target?.documentURL == url && valid()
                        && assistant?.project?.files.map(\.url) == project.files.map(\.url)
                        && project.current
                })
            if approved { proposal.group = assistant.openingDraftGroup }
            if decision?.requiresPull == true {
                guard let pull = origin.activePull else { return }
                proposal.decisionOrigin = origin
                proposal.decisionPull = pull
            } else if let decision {
                proposal.comments = decision.comments.filter { $0.url == url }
                proposal.topic = review.chosenTopic
            }
            proposal.offer(to: target, assistant: assistant, approved: approved)
        } else {
            let proposal = Self(edit: edit, source: source, scope: scope, projectEdit: false, stillCurrent: valid)
            proposal.offer(to: origin, assistant: assistant)
        }
    }

    private func offer(to target: ReaderWindow, assistant: ReviewAssistant, approved: Bool = false) {
        let item = edit.item
        let replacement = edit.replacement
        guard let window = target.window, window.attachedSheet == nil, scope == .draft || scope == .document,
            let span = Range(item.sourceRange, in: source),
            source[span].utf8.elementsEqual(item.quote.utf8), !item.quote.isEmpty,
            replacement.utf8.count <= ReaderFileData.markdownLimit
        else { return }
        let applyApproved: () -> Void = { [weak target, weak assistant] in
            guard let target, let assistant, stillCurrent() else { return }
            // AppKit runs the sheet completion before detaching its window.
            Task { @MainActor [weak target, weak assistant] in
                guard let target, let assistant, stillCurrent() else { return }
                self.beginEditing(in: target, assistant: assistant)
            }
        }
        if approved {
            applyApproved()
            return
        }
        let alert = NSAlert()
        alert.messageText = assistantString("Apply to the draft?")
        let name =
            target.documentURL.map { url in
                if let files = assistant.project?.files,
                    files.contains(where: { $0.url != url && $0.url.lastPathComponent == url.lastPathComponent })
                {
                    return url.path
                }
                return url.lastPathComponent
            } ?? writingString("untitled")
        alert.informativeText = name + "\n" + assistantString("Review the replacement. You can undo it before saving.")
        alert.accessoryView = ReaderPassageSheet.passageView(edit.review)
        alert.addButton(withTitle: assistantString("Apply Edit"))
        alert.addButton(withTitle: assistantString("Cancel"))
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { applyApproved() }
        }
    }

    private func beginEditing(in target: ReaderWindow, assistant: ReviewAssistant) {
        guard target.matchesAssistantEdit(scope, source: source) else {
            assistant.sourceChanged()
            return
        }
        let apply: (WritingWindow) -> Void = { [weak target] writer in
            guard let target, target.writer === writer, writer.canPerformCommands else { return }
            self.apply(to: writer, in: target, assistant: assistant)
        }
        if scope == .document {
            guard let url = target.documentURL, target.canBeginEditing(url), let sessions = target.writingSessions,
                sessions.existing(for: url) == nil,
                (try? ReaderFileData.read(url, maximumBytes: source.utf8.count)) == Data(source.utf8)
            else {
                NSSound.beep()
                return
            }
            sessions.edit(url, selection: edit.item.sourceRange, source: source, owner: target, afterOpening: apply)
        } else if let writer = target.writer {
            apply(writer)
        }
    }

    private func apply(to writer: WritingWindow, in target: ReaderWindow, assistant: ReviewAssistant) {
        let item = edit.item
        let replacement = edit.replacement
        // A different member can change while the editor opens asynchronously.
        if projectEdit, !stillCurrent() {
            assistant.revalidateSources()
            return
        }
        let match =
            scope == .draft ? item.sourceRange : writer.draft.selection(item.sourceRange, in: source)
        let before = writer.editor.string
        guard let match, let span = Range(match, in: before),
            before[span].utf8.elementsEqual(MarkdownDraft.normalized(item.quote).utf8),
            scope == .draft
                || (writer.draft.savedBytes == Data(source.utf8)
                    && before.utf8.elementsEqual(writer.draft.text.utf8))
        else {
            NSSound.beep()
            return
        }
        if let decisionPull, decisionOrigin?.activePull?.matches(decisionPull) != true { return }
        writer.showEditor()
        target.window?.makeFirstResponder(writer.editor)
        writer.editor.breakUndoCoalescing()
        guard writer.editor.insertLiteral(replacement, replacing: match) else { return }
        writer.editor.breakUndoCoalescing()
        let applied = NSRange(
            location: match.location, length: MarkdownDraft.normalized(replacement).utf16.count)
        if projectEdit {
            if let decisionPull {
                writer.reviewOrigin = decisionOrigin
                writer.reviewPull = decisionPull
            }
            assistant.registerApprovedDraft(url: target.documentURL, writer: writer)
            if !comments.isEmpty, let url = target.documentURL {
                do {
                    try CommentCollection.recordApprovals(
                        edit, in: source, at: url, selected: comments, topic: topic)
                    target.review?.reload()
                } catch {
                    assistant.commentRecordingFailed()
                }
            }
        }
        writer.guideAppliedEdit(at: match.location, replacement: replacement)
        if let group { writer.guidance?.join(group) }
        if let active = target.activeAssistant {
            active.appliedEdit(before: before, after: writer.editor.string, range: applied)
        } else {
            writer.assistantCheckpoint = before
        }
    }
}
