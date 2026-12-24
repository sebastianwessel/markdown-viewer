import AppKit
import ReaderRendering
import SwiftUI

@MainActor
extension ReaderWindow {
    func reviewIntegrityFix(_ issue: KnowledgeIndex.Issue, report: KnowledgeIntegrity) {
        guard let host = window, host.attachedSheet == nil, let root = knowledgeRoot, root == report.index.root,
            let grant = ProjectFolderIdentity(root), let sessions = writingSessions,
            report.issues.contains(where: { $0.fingerprint == issue.fingerprint }),
            reviewDestination != .history, !reviewDestination.isReview
        else { return }
        let session = knowledgeSession
        let destination = reviewDestination
        let folder = relatedPassages.folder
        Task { [weak self] in
            guard let self else { return }
            @MainActor func current() -> Bool {
                !Task.isCancelled && self.window === host && host.isVisible && host.attachedSheet == nil
                    && self.reviewDestination == destination && self.knowledgeSession === session
                    && self.knowledgeRoot == root && ProjectFolderIdentity(root) == grant
                    && self.relatedPassages.folder === folder
            }
            let plan: IntegrityRepair
            if let prepared = folder?.preparedRepair(for: issue, matching: report) {
                plan = prepared
            } else {
                plan = await Task.detached(priority: .userInitiated) {
                    IntegrityRepair(issue: issue, report: report)
                }.value
            }
            guard current(), folder?.isSelected(issue) == true else { return }
            guard !plan.options.isEmpty else {
                reviewTeamQuestion(issue)
                return
            }
            let preview = IntegrityRepairPreview(plan: plan)
            let response = await preview.present(in: host)
            guard current() else { return }
            if response == .alertThirdButtonReturn, folder?.isSelected(issue) == true {
                reviewTeamQuestion(issue)
                return
            }
            guard response == .OK, let index = preview.choice else { return }
            let edits = preview.selected
            var prepared: [IntegrityRepair.Prepared]?
            let checked = await activity.check(knowledgeFixString("checking"), on: comparison.view) {
                guard let latest = try? await session.reconcile(root, authorizedBy: grant), current() else {
                    return false
                }
                prepared = await Task.detached(priority: .userInitiated) {
                    guard let fresh = try? report.rechecking(index: latest), plan.stillOffered(in: fresh, option: index)
                    else { return nil as [IntegrityRepair.Prepared]? }
                    return try? plan.prepare(index, wording: edits)
                }.value
                return prepared != nil
            }
            guard current(), checked != nil else { return }
            do {
                guard let prepared else { throw MarkdownDraft.Failure.conflict }
                try plan.open(prepared, from: self, sessions: sessions)
            } catch {
                folder?.refresh()
                let alert = NSAlert()
                alert.messageText = knowledgeFixString("unavailable")
                if let visible = host.tabGroup?.selectedWindow ?? self.window, visible.attachedSheet == nil {
                    await alert.beginSheetModal(for: visible)
                }
            }
        }
    }
}

extension IntegrityRepair {
    /// Mount every target before the first edit. A clean existing editor is
    /// eligible, including the tab where the user just saved the new rule.
    @MainActor
    func open(_ prepared: [Prepared], from reader: ReaderWindow, sessions: WritingSessions) throws {
        let root = report.index.root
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
