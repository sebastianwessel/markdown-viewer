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
    private var didApply: (() -> Void)?
    private var editingSibling = false

    static func propose(
        _ passage: AssistantEvidence, replacement value: String, scope: ReviewAssistant.Scope,
        source: String, assistant: ReviewAssistant, in origin: ReaderWindow
    ) {
        let review = assistant.analysis
        let revision = review.revision
        let proposals = review.proposals(for: passage)
        let decision = proposals.first?.proposalBatch.flatMap { review.decisionChecks[$0] }
        let authorized = { [weak assistant] in
            guard let assistant else { return false }
            return decision?.requiresPull == true ? assistant.allowsPullDecisionReview : assistant.allowsProposals
        }
        guard authorized() else { return }
        guard
            let edit = AssistantFileEdit(
                passage: passage, replacement: value, proposals: proposals, source: source,
                project: scope == .project ? assistant.project : nil)
        else { return }
        let valid = { [weak origin, weak assistant] in
            (origin?.activeAssistant === assistant || assistant?.explorationIsCurrent == true)
                && authorized() && assistant?.analysis === review && review.revision == revision
                && assistant?.canEditExploration?() != false
                && !review.stale && proposals == review.proposals(for: passage)
        }
        let indices = review.chosenIndices(for: passage)
        let target: ReaderWindow
        let url: URL
        let text: String
        let project = scope == .project ? assistant.project : nil
        if let project, let (file, _) = project.resolve(passage),
            let bytes = project.files.first(where: { $0.url == file })?.bytes,
            let original = String(data: bytes, encoding: .utf8)
        {
            url = file
            text = original
        } else {
            guard scope == .document || scope == .draft else { return }
            url = assistant.sourceURL
            text = source
        }
        let approved = assistant.approvedSelection(at: url, item: edit.item, replacement: edit.replacement)
        // Decisions require the grouped approval and its fresh thread check.
        guard decision == nil || approved else { return }
        let separate =
            project != nil || (scope == .document && origin.reviewContent != nil && origin.onOpenSourceTab != nil)
        if separate {
            if let writer = origin.writingSessions?.existing(for: url) {
                guard let sibling = origin.siblingTab(writer.readerOwner), sibling.sharesProject(with: origin),
                    sibling.documentURL == url, sibling.writer === writer, writer.draft.fileURL == url,
                    sibling.canVisitPassage(from: origin), sibling.reviewContent == nil,
                    writer.canPerformCommands, writer.reviewPull == nil, writer.reviewComment == nil,
                    writer.guidance?.group == nil, decision == nil, assistant.openingDraftGroup == nil,
                    writer.draft.savedBytes == Data(text.utf8),
                    ReviewedDraftEdits.match(edit.item, source: text, writer: writer, review: review) != nil
                else { return assistant.draftUnavailable() }
                target = sibling
                sibling.window?.makeKeyAndOrderFront(nil)
            } else {
                guard
                    let sibling = origin.openReadingTab(
                        for: url,
                        matching: {
                            $0.readingSource?.utf8.elementsEqual(text.utf8) == true
                        }), sibling.documentURL == url
                else { return assistant.draftUnavailable() }
                target = sibling
            }
            if origin.reviewContent != nil { target.rememberPassageReturn(to: origin, assistant: assistant) {} }
        } else {
            target = origin
        }
        var proposal = Self(
            edit: edit, source: text, scope: project == nil ? scope : .document,
            projectEdit: project != nil,
            stillCurrent: { [weak assistant, weak target] in
                guard valid(), let target, let assistant else { return false }
                if let project { return target.documentURL == url && assistant.isCurrentProject(project) }
                return scope == .draft || target.documentURL == url
            })
        proposal.editingSibling = separate
        proposal.didApply = { [weak review] in review?.markDraftOpened(indices, revision: revision) }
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
    }

    private func offer(to target: ReaderWindow, assistant: ReviewAssistant, approved: Bool = false) {
        let item = edit.item
        let replacement = edit.replacement
        guard let window = target.window, window.attachedSheet == nil, scope == .draft || scope == .document,
            let span = Range(item.sourceRange, in: source),
            source[span].utf8.elementsEqual(item.quote.utf8), !item.quote.isEmpty,
            replacement.utf8.count <= ReaderFileData.markdownLimit
        else { return }
        let expectedURL = target.documentURL
        let validate: () -> Bool = { [weak target, weak assistant] in
            guard let target, let assistant else { return false }
            guard target.documentURL == expectedURL, stillCurrent() else {
                assistant.revalidateSources()
                return false
            }
            if editingSibling, let writer = target.writer {
                guard writer.draft.savedBytes == Data(source.utf8),
                    ReviewedDraftEdits.match(item, source: source, writer: writer, review: assistant.analysis) != nil
                else {
                    assistant.draftUnavailable()
                    return false
                }
                return true
            }
            guard target.matchesAssistantEdit(scope, source: source) else {
                assistant.revalidateSources()
                return false
            }
            return true
        }
        let applyApproved: () -> Void = { [weak target, weak assistant] in
            // AppKit runs the sheet completion before detaching its window.
            Task { @MainActor [weak target, weak assistant] in
                guard let target, let assistant, validate() else { return }
                self.beginEditing(in: target, assistant: assistant)
            }
        }
        if approved {
            applyApproved()
            return
        }
        let name =
            target.documentURL.map { url in
                assistant.project?.displayName(for: url) ?? url.lastPathComponent
            } ?? writingString("untitled")
        ReaderPassageSheet.confirm(edit, name: name, in: window, validate: validate, apply: applyApproved)
    }

    private func beginEditing(in target: ReaderWindow, assistant: ReviewAssistant) {
        let expectedURL = target.documentURL
        let apply: (WritingWindow) -> Void = { [weak target] writer in
            guard let target, target.writer === writer, writer.canPerformCommands,
                target.documentURL == expectedURL, scope == .draft || writer.draft.fileURL == expectedURL
            else { return }
            self.apply(to: writer, in: target, assistant: assistant)
        }
        if editingSibling, let writer = target.writer {
            apply(writer)
        } else if scope == .document {
            guard let url = target.documentURL, target.canBeginEditing(url), let sessions = target.writingSessions,
                sessions.existing(for: url) == nil,
                (try? ReaderFileData.read(url, maximumBytes: source.utf8.count)) == Data(source.utf8)
            else {
                assistant.revalidateSources()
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
        if projectEdit || editingSibling, !stillCurrent() {
            assistant.revalidateSources()
            return
        }
        let original = writer.draft.selection(item.sourceRange, in: source)
        let match =
            scope == .draft
            ? item.sourceRange
            : ReviewedDraftEdits.match(item, source: source, writer: writer, review: assistant.analysis)
        let before = writer.editor.string
        guard let match, let span = Range(match, in: before),
            before[span].utf8.elementsEqual(MarkdownDraft.normalized(item.quote).utf8),
            scope == .draft
                || (writer.draft.savedBytes == Data(source.utf8)
                    && writer.draft.fileURL.flatMap {
                        try? ReaderFileData.read($0, maximumBytes: source.utf8.count)
                    } == writer.draft.savedBytes)
        else { return assistant.draftUnavailable() }
        let previous = writer.hasChanges ? writer.reviewEdits : nil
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
        if editingSibling, let original, group == nil, decisionPull == nil, comments.isEmpty {
            writer.reviewEdits = ReviewedDraftEdits(
                review: assistant.analysis, previous: previous, original: original, applied: applied,
                text: writer.editor.string)
        }
        didApply?()
        writer.guideAppliedEdit(at: match.location, replacement: replacement)
        if let group { writer.guidance?.join(group) }
        if let active = target.activeAssistant {
            active.appliedEdit(before: before, after: writer.editor.string, range: applied)
        } else {
            writer.assistantCheckpoint = before
        }
    }
}

/// A second approval can share an editor only while its entire content still
/// equals the result of earlier approvals from this review. Track adjustments
/// in saved (normalized UTF-16) coordinates, never by searching for the quote.
@MainActor
final class ReviewedDraftEdits {
    private weak var review: AssistantOverview?
    private let expected: String
    private let shifts: [(NSRange, Int)]

    init(review: AssistantOverview, previous: ReviewedDraftEdits?, original: NSRange, applied: NSRange, text: String) {
        self.review = review
        expected = text
        shifts = (previous?.shifts ?? []) + [(original, applied.length - original.length)]
    }

    static func match(_ item: AssistantEvidence, source: String, writer: WritingWindow, review: AssistantOverview)
        -> NSRange?
    {
        guard let original = writer.draft.selection(item.sourceRange, in: source) else { return nil }
        if writer.editor.string.utf8.elementsEqual(writer.draft.text.utf8) { return original }
        guard let edits = writer.reviewEdits, edits.review === review,
            edits.expected.utf8.elementsEqual(writer.editor.string.utf8)
        else { return nil }
        var result = original
        for (range, delta) in edits.shifts {
            guard NSIntersectionRange(range, original).length == 0 else { return nil }
            if NSMaxRange(range) <= original.location { result.location += delta }
        }
        return result
    }
}
