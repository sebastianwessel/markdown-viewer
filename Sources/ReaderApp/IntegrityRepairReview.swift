import AppKit
import ReaderRendering

@MainActor
extension ReaderWindow {
    func reviewIntegrityFix(_ preview: IntegrityRepairPreview) {
        let plan = preview.plan
        let issue = plan.issue
        let report = plan.report
        guard let host = window, host.attachedSheet == nil, let root = knowledgeRoot, root == report.index.root,
            let grant = ProjectFolderIdentity(root), let sessions = writingSessions,
            let folder = relatedPassages.folder, folder.isSelected(issue), folder.decision(for: issue) === preview,
            preview.canApply, let index = preview.choice
        else { return }
        let session = knowledgeSession
        let destination = reviewDestination
        let edits = preview.selected
        preview.checking = true
        preview.unavailable = false
        Task { [weak self] in
            defer { preview.checking = false }
            guard let self else { return }
            @MainActor func current() -> Bool {
                !Task.isCancelled && self.window === host && host.isVisible && host.attachedSheet == nil
                    && self.reviewDestination == destination && self.knowledgeSession === session
                    && self.knowledgeRoot == root && ProjectFolderIdentity(root) == grant
                    && self.relatedPassages.folder === folder && folder.isSelected(issue)
                    && folder.decision(for: issue) === preview
            }
            guard current() else { return }
            let checked = await activity.check(knowledgeFixString("checking"), on: comparison.view) {
                guard let latest = try? await session.reconcile(root, authorizedBy: grant), current() else {
                    return nil as [IntegrityRepair.Prepared]?
                }
                return await Task.detached(priority: .userInitiated) {
                    guard let fresh = try? report.rechecking(index: latest), plan.stillOffered(in: fresh, option: index)
                    else { return nil as [IntegrityRepair.Prepared]? }
                    return try? plan.prepare(index, wording: edits)
                }.value
            }
            guard current(), let checked, preview.choice == index, preview.selected == edits else { return }
            do {
                guard let prepared = checked else { throw MarkdownDraft.Failure.conflict }
                try plan.open(prepared, from: self, sessions: sessions)
            } catch {
                preview.unavailable = true
                folder.refresh(background: true)
            }
        }
    }
}

extension IntegrityRepair {
    /// Mount every target before the first edit. A clean existing editor is
    /// eligible, including the tab where the user just saved the new rule.
    @MainActor
    func open(_ prepared: [Prepared], from reader: ReaderWindow, sessions: WritingSessions) throws {
        try Self.open(prepared, from: reader, sessions: sessions, root: report.index.root, passages: passages)
    }

    @MainActor
    static func open(
        _ prepared: [Prepared], from reader: ReaderWindow, sessions: WritingSessions,
        root: URL, passages: [RelatedPassage]
    ) throws {
        let destination = reader.reviewDestination
        guard !prepared.isEmpty, reader.knowledgeRoot == root, !destination.isReview, destination != .history
        else { throw MarkdownDraft.Failure.conflict }
        var evidence = Dictionary(passages.map { ($0.url, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        for item in prepared {
            guard let url = item.draft.fileURL, let data = item.draft.savedBytes else {
                throw MarkdownDraft.Failure.conflict
            }
            evidence[url] = data
            evidence.merge(item.support) { prior, _ in prior }
        }
        @MainActor func verified() -> Bool {
            reader.knowledgeRoot == root && reader.reviewDestination == destination
                && evidence.allSatisfy { url, bytes in
                    guard !sessions.isReserved(url), ReaderFileData.matchesSingleLink(url, bytes: bytes) else {
                        return false
                    }
                    guard let writer = sessions.existing(for: url) else { return true }
                    return writer.canPerformCommands && !writer.hasChanges && writer.draft.savedBytes == bytes
                        && writer.editor.string.utf8.elementsEqual(writer.draft.text.utf8)
                        && writer.readerOwner?.knowledgeRoot == root
                        && writer.readerOwner?.knowledgeSession === reader.knowledgeSession
                }
        }
        guard verified() else { throw MarkdownDraft.Failure.conflict }
        var targets = [(WritingWindow, Prepared)]()
        for item in prepared {
            guard let url = item.draft.fileURL, let bytes = item.draft.savedBytes else {
                throw MarkdownDraft.Failure.conflict
            }
            let writer: WritingWindow
            if let existing = sessions.existing(for: url) {
                writer = existing
                writer.activate()
            } else {
                guard let target = reader.onOpenSourceTab?(url), target.knowledgeRoot == root,
                    target.knowledgeSession === reader.knowledgeSession, target.canBeginEditing(url),
                    MarkdownDraft.matches(bytes, source: target.readingSource ?? "")
                else { throw MarkdownDraft.Failure.conflict }
                writer = sessions.show(item.draft, selection: item.range, owner: target)
            }
            guard let owner = writer.readerOwner, owner.writer === writer,
                owner.reviewDestination == destination, writer.reviewComment == nil
            else {
                throw MarkdownDraft.Failure.conflict
            }
            writer.showEditor()
            targets.append((writer, item))
        }
        guard verified(),
            targets.allSatisfy({ writer, item in
                writer.editor.isEditable && writer.canPerformCommands
                    && writer.draft.savedBytes == item.draft.savedBytes
                    && writer.editor.string.utf8.elementsEqual(item.draft.text.utf8)
            })
        else { throw MarkdownDraft.Failure.conflict }
        let urls = prepared.compactMap { $0.draft.fileURL }
        let group = AssistantDraftGroup(approved: urls, evidence: evidence, root: root)
        var applied = [WritingWindow]()
        for (writer, item) in targets {
            writer.editor.breakUndoCoalescing()
            guard writer.editor.insertLiteral(item.replacement, replacing: item.range),
                writer.editor.string.utf8.elementsEqual(item.expected.utf8)
            else {
                for prior in applied.reversed() { prior.editor.undoManager?.undo() }
                throw MarkdownDraft.Failure.conflict
            }
            writer.editor.breakUndoCoalescing()
            applied.append(writer)
        }
        for (writer, item) in targets {
            writer.assistantCheckpoint = item.draft.text
            writer.guideAppliedEdit(at: item.range.location, replacement: item.replacement)
            writer.guidance?.join(group)
        }
        group.refresh()
        targets.last?.0.activate()
    }
}
