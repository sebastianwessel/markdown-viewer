import AppKit
import ReaderRendering

func knowledgeFixString(_ key: String) -> String { localized(key, table: "KnowledgeFix") }

extension KnowledgeFix {
    @MainActor
    func review(in root: URL) -> AssistantProposalReview {
        func path(_ passage: RelatedPassage) -> String {
            passage.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
        }
        let hunk = AssistantProposalReview.Hunk(
            id: 0, heading: source.heading ?? "", reason: proposalReviewString("line", source.sourceLine ?? 1),
            before: source.quote, after: replacement)
        let file = AssistantProposalReview.File(id: source.url, title: path(source), hunks: [hunk])
        let summary = [
            knowledgeFixString("check"),
            path(evidence) + " · " + proposalReviewString("line", evidence.sourceLine ?? 1),
            evidence.quote,
        ].joined(separator: "\n")
        return AssistantProposalReview(files: [file], summary: summary, selected: [0])
    }

    /// Keep a newer draft of either source out of a saved-file decision.
    @MainActor
    func available(in sessions: WritingSessions) -> Bool {
        [source.url, evidence.url].allSatisfy { !sessions.isReserved($0) && sessions.existing(for: $0) == nil }
    }

    @MainActor
    func openDraft(_ draft: MarkdownDraft, from reader: ReaderWindow, root: URL, sessions: WritingSessions) -> Bool {
        let url = source.url
        guard reader.knowledgeRoot == root, draft.fileURL == url, draft.savedBytes == source.bytes,
            let original = String(data: source.bytes, encoding: .utf8),
            let range = draft.selection(source.range, in: original), let span = Range(range, in: draft.text),
            draft.text[span].utf8.elementsEqual(source.quote.utf8), available(in: sessions),
            source.current, evidence.current, let target = reader.onOpenSourceTab?(url),
            target.knowledgeRoot == root, reader.knowledgeRoot == root, target.canBeginEditing(url),
            MarkdownDraft.matches(source.bytes, source: target.readingSource ?? ""),
            available(in: sessions), source.current, evidence.current
        else { return false }
        let writer = sessions.show(draft, selection: range, owner: target)
        guard target.writer === writer, writer.canPerformCommands, !writer.hasChanges,
            writer.editor.string.utf8.elementsEqual(draft.text.utf8), target.knowledgeRoot == root,
            sessions.existing(for: evidence.url) == nil, !sessions.isReserved(evidence.url),
            source.current, evidence.current
        else { return false }
        target.window?.makeFirstResponder(writer.editor)
        writer.editor.breakUndoCoalescing()
        defer { writer.editor.breakUndoCoalescing() }
        guard writer.editor.insertLiteral(replacement, replacing: range) else { return false }
        writer.assistantCheckpoint = draft.text
        return true
    }
}

@MainActor
extension ReaderWindow {
    /// Use the same review sheet as multi-file proposals and rename repairs.
    /// Reconcile again after approval in case a new conflicting definition,
    /// ignore rule or ambiguous link appeared while the sheet was open.
    func reviewKnowledgeFix(_ fix: KnowledgeFix, previewed: Bool = false) {
        inspectKnowledgeFix(fix, passage: nil, previewed: previewed, stillActive: { true })
    }

    func inspectKnowledgeFix(
        _ fix: KnowledgeFix, passage: RelatedPassage?, previewed: Bool = false, stillActive: @escaping () -> Bool
    ) {
        guard let host = window, host.attachedSheet == nil, let sessions = writingSessions,
            let root = knowledgeRoot, let identity = ProjectFolderIdentity(root)
        else { return }
        let session = knowledgeSession
        let origin = documentURL
        let snapshot = comparison.summaryInput?.id
        Task { [weak self] in
            @MainActor func current() -> Bool {
                stillActive() && self?.window === host && host.isVisible && host.attachedSheet == nil
                    && self?.documentURL == origin && self?.comparison.summaryInput?.id == snapshot
                    && self?.knowledgeRoot == root && self?.knowledgeSession === session
            }
            @MainActor func valid() async -> Bool {
                guard current(), fix.available(in: sessions),
                    let index = try? await session.reconcile(root, authorizedBy: identity)
                else { return false }
                return current() && index.fixes.contains(where: fix.matches) && fix.available(in: sessions)
                    && fix.source.current && fix.evidence.current
            }
            @MainActor func changed() {
                guard current() else { return }
                let alert = NSAlert()
                alert.messageText = knowledgeFixString("unavailable")
                alert.beginSheetModal(for: host)
            }
            guard await valid() else { return changed() }
            if let passage {
                guard let self, fix.evidence.sameSource(as: passage),
                    let target = self.onOpenSourceTab?(fix.evidence.url),
                    target !== self, target.knowledgeRoot == root,
                    target.showKnowledgeSource(fix.evidence, explore: false, related: [])
                else { return changed() }
                target.rememberPassageReturn(to: self, assistant: self.activeAssistant) {}
                return
            }
            // The full page canvas already showed the exact before/after pair.
            // Only a direct list action still needs a proposal preview.
            if !previewed {
                let review = fix.review(in: root)
                let accepted = await withCheckedContinuation { continuation in
                    review.present(on: host) { continuation.resume(returning: $0) }
                }
                guard accepted, review.selected == [0] else { return }
                guard await valid() else { return changed() }
            }
            let draft = await Task.detached(priority: .userInitiated) {
                try? MarkdownDraft(contentsOf: fix.source.url)
            }.value
            guard let draft, let self, current(),
                fix.openDraft(draft, from: self, root: root, sessions: sessions)
            else { return changed() }
        }
    }
}
