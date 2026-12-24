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

}

extension PassageChange {
    @MainActor
    func openDraft(
        _ draft: MarkdownDraft, from reader: ReaderWindow, root: URL, sessions: WritingSessions,
        topic: String? = nil, wording: String? = nil
    ) -> Bool {
        let url = source.url
        func available() -> Bool { sessions.existing(for: url) == nil && !sessions.isReserved(url) }
        func verified() -> Bool {
            guard let evidence = fix?.evidence else { return true }
            return sessions.existing(for: evidence.url) == nil && !sessions.isReserved(evidence.url) && evidence.current
        }
        guard let accepted = acceptance(wording ?? replacement),
            reader.knowledgeRoot == root, draft.fileURL == url, draft.savedBytes == source.bytes,
            let original = String(data: source.bytes, encoding: .utf8),
            let range = draft.selection(source.range, in: original), let span = Range(range, in: draft.text),
            draft.text[span].utf8.elementsEqual(source.quote.utf8), available(),
            source.current, verified(), let target = reader.onOpenSourceTab?(url),
            target.knowledgeRoot == root, reader.knowledgeRoot == root, target.canBeginEditing(url),
            MarkdownDraft.matches(source.bytes, source: target.readingSource ?? ""),
            available(), source.current, verified()
        else { return false }
        let writer = sessions.show(draft, selection: range, owner: target)
        guard target.writer === writer, writer.canPerformCommands, !writer.hasChanges,
            writer.editor.string.utf8.elementsEqual(draft.text.utf8), target.knowledgeRoot == root,
            source.current, verified()
        else { return false }
        writer.showEditor()
        target.window?.makeFirstResponder(writer.editor)
        writer.editor.breakUndoCoalescing()
        defer { writer.editor.breakUndoCoalescing() }
        guard writer.editor.insertLiteral(accepted.after, replacing: range) else { return false }
        writer.assistantCheckpoint = draft.text
        if let pull = reader.reviewDestination.pull {
            writer.reviewOrigin = reader
            writer.reviewPull = pull
        }
        if target !== reader { target.rememberPassageReturn(to: reader, assistant: reader.activeAssistant) {} }
        writer.guideAppliedEdit(at: range.location, replacement: accepted.after, fix: fix)
        do {
            let item = try CommentCollection.saveSuggestion(self, topic: topic ?? suggestedTopic, accepted: accepted)
            writer.guidance?.recorded(in: item.topic)
            target.review?.reload()
            if target !== reader, reader.documentURL == url { reader.review?.reload() }
        } catch {
            // The edit succeeded. Keep it undoable and report the independent
            // private-record failure without implying that the edit failed.
            if let host = target.window, host.attachedSheet == nil {
                let alert = NSAlert()
                alert.messageText = suggestionString("recordFailed")
                alert.beginSheetModal(for: host)
            }
        }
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
        inspectChange(fix.change, passage: passage, previewed: previewed, stillActive: stillActive)
    }

    func inspectChange(
        _ change: PassageChange, passage: RelatedPassage? = nil, previewed: Bool = true,
        topic: String? = nil, wording: String? = nil, saveForLater: ((CommentItem) -> Void)? = nil,
        stillActive: @escaping () -> Bool
    ) {
        guard let host = window, host.attachedSheet == nil, let sessions = writingSessions,
            let root = knowledgeRoot, let identity = ProjectFolderIdentity(root)
        else { return }
        let session = knowledgeSession
        let origin = documentURL
        let snapshot = comparison.summaryInput?.id
        let destination = reviewDestination
        let compared = comparison.summaryInput?.snapshot
        guard destination != .history,
            !destination.isReview || (compared != nil && saveForLater == nil && wording == nil)
        else { return }
        let activity = self.activity
        let pane = comparison.view
        Task { [weak self] in
            @MainActor func current() -> Bool {
                !Task.isCancelled && stillActive() && self?.window === host && host.isVisible
                    && host.attachedSheet == nil
                    && self?.documentURL == origin && self?.comparison.summaryInput?.id == snapshot
                    && self?.reviewDestination == destination && self?.knowledgeRoot == root
                    && self?.knowledgeSession === session
            }
            @MainActor func valid() async -> Bool {
                guard let fix = change.fix else {
                    guard current(), let compared, compared.change.url == origin else { return false }
                    let safe = await Task.detached(priority: .userInitiated) {
                        change.supports(compared, destination: destination)
                    }.value
                    return safe && current()
                        && (destination.isReview
                            || (change.source.current
                                && sessions.existing(for: change.source.url) == nil
                                && !sessions.isReserved(change.source.url)))
                }
                guard current(), fix.available(in: sessions),
                    let index = try? await session.reconcile(root, authorizedBy: identity)
                else { return false }
                let validated = await Task.detached(priority: .userInitiated) {
                    guard let candidates = try? index.corrections(for: compared),
                        candidates.contains(where: fix.matches)
                    else { return false }
                    return fix.supports(compared, destination: destination)
                }.value
                return validated && current() && fix.available(in: sessions)
                    && (destination.isReview || fix.source.current) && fix.evidence.current
            }
            @MainActor func changed() {
                guard current() else { return }
                let alert = NSAlert()
                alert.messageText = knowledgeFixString("unavailable")
                alert.beginSheetModal(for: host)
            }
            @MainActor func ready() async -> Bool {
                guard current() else { return false }
                let checked = await activity.check(knowledgeFixString("checking"), on: pane) { [weak self] in
                    if passage == nil, saveForLater == nil, let pull = destination.pull,
                        let repository = compared?.change.root
                    {
                        guard current(), let verify = self?.verifyReviewAuthor else { return false }
                        do { try await verify(repository, pull) } catch {
                            guard current() else { return false }
                            let alert = NSAlert()
                            alert.messageText = ((error as? GitHubReviewError) ?? .stale).message
                            self?.acceptPullComments(nil, for: pull)
                            alert.beginSheetModal(for: host, completionHandler: nil)
                            return false
                        }
                    }
                    return await valid()
                }
                guard let checked, current() else { return false }
                if !checked { changed() }
                return checked
            }
            guard await ready() else { return }
            if let passage {
                guard let self, let fix = change.fix, fix.evidence.sameSource(as: passage),
                    let target = self.onOpenSourceTab?(fix.evidence.url),
                    target !== self, target.knowledgeRoot == root,
                    target.showKnowledgeSource(fix.evidence, explore: false, related: [])
                else { return changed() }
                target.rememberPassageReturn(to: self, assistant: self.activeAssistant) {}
                return
            }
            if destination.isReview {
                guard let self, let text = String(data: change.source.bytes, encoding: .utf8),
                    let comment = change.proposedComment,
                    self.composePassageReview(
                        source: text, range: change.source.range, previous: false, suggestion: comment)
                else { return changed() }
                return
            }
            if let saveForLater {
                guard let self, let topic else { return }
                do {
                    saveForLater(try self.saveSuggestionForLater(change, topic: topic))
                } catch {
                    let alert = NSAlert()
                    alert.messageText = localized("updateFailed", table: "CommentCollection")
                    alert.beginSheetModal(for: host, completionHandler: nil)
                }
                return
            }
            // The full page canvas already showed the exact before/after pair.
            // Only a direct list action still needs a proposal preview.
            if !previewed, let fix = change.fix {
                let review = fix.review(in: root)
                let accepted = await withCheckedContinuation { continuation in
                    review.present(on: host) { continuation.resume(returning: $0) }
                }
                guard accepted, review.selected == [0] else { return }
                guard await ready() else { return }
            }
            let draft = await Task.detached(priority: .userInitiated) {
                try? MarkdownDraft(contentsOf: change.source.url)
            }.value
            guard let draft, let self, current(),
                change.openDraft(draft, from: self, root: root, sessions: sessions, topic: topic, wording: wording)
            else { return changed() }
        }
    }
}
