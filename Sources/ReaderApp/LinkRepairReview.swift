import AppKit
import ReaderRendering

func repairString(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: localized(key, table: "LinkRepair"), arguments: arguments)
}

extension LinkRepair {
    @MainActor
    func review(writing: WritingSessions, previous: LinkRepair? = nil, selection: Set<Int> = [])
        -> AssistantProposalReview
    {
        let summary = repairString("moved", original.url.lastPathComponent, destination.lastPathComponent)
        var selected = Set<Int>()
        var busy = [String]()
        let groups = files.map { file in
            let url = file.document.file
            let name = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            let available = writing.existing(for: url) == nil && !writing.isReserved(url)
            if !available { busy.append(name) }
            let prior = previous?.files.first { $0.document.file == url }
            let hunks = file.changes.map { change in
                // After a stale preview, carry forward only choices against the same source revision.
                if available
                    && (previous == nil
                        || (prior?.document.data == file.document.data
                            && prior?.changes.contains { $0.range == change.range && selection.contains($0.id) } == true))
                {
                    selected.insert(change.id)
                }
                return AssistantProposalReview.Hunk(
                    id: change.id, heading: "", reason: proposalReviewString("line", change.line),
                    before: change.before, after: change.after)
            }
            return AssistantProposalReview.File(id: url, title: name, hunks: hunks, available: available)
        }
        var warnings = [String]()
        if previous != nil { warnings.append(repairString("stale")) }
        if partial { warnings.append(repairString("partial")) }
        if !busy.isEmpty {
            let key = busy.count == files.count ? "allBusy" : "busy"
            warnings.append(repairString(key, AssistantLanguage.fileList(busy)))
        }
        return AssistantProposalReview(
            files: groups, summary: summary, selected: selected,
            warning: warnings.isEmpty ? nil : warnings.joined(separator: "\n"))
    }

    @MainActor
    struct Opening {
        var remaining = [URL]()
        var busy = [URL]()
        var host: NSWindow?
        var needsReview = false
    }

    /// The batch has already been checked on a worker. Preflight busy editors together on the
    /// main actor, then revalidate bytes at the point of use. No write to disk occurs here.
    @MainActor
    func openDrafts(
        _ prepared: [(MarkdownDraft, AssistantFileEdit)], from reader: ReaderWindow, writing: WritingSessions
    ) -> Opening {
        let urls = prepared.compactMap { $0.0.fileURL }
        func busy(_ url: URL) -> Bool { writing.existing(for: url) != nil || writing.isReserved(url) }
        func current(_ draft: MarkdownDraft) -> Bool {
            guard let url = draft.fileURL, let bytes = draft.savedBytes else { return false }
            return ReaderFileData.matchesSingleLink(url, bytes: bytes)
        }
        let blocked = urls.filter(busy)
        guard reader.knowledgeRoot == root, urls.count == prepared.count, blocked.isEmpty,
            moveIsCurrent, prepared.allSatisfy({ current($0.0) })
        else { return Opening(remaining: urls, busy: blocked, host: reader.window, needsReview: true) }

        var result = Opening(host: reader.window)
        for (draft, edit) in prepared {
            guard let url = draft.fileURL else { continue }
            guard reader.knowledgeRoot == root, let bytes = draft.savedBytes,
                let text = String(data: bytes, encoding: .utf8),
                let range = draft.selection(edit.item.sourceRange, in: text),
                let span = Range(range, in: draft.text),
                draft.text[span].utf8.elementsEqual(MarkdownDraft.normalized(edit.item.quote).utf8),
                !busy(url), moveIsCurrent, current(draft), let owner = reader.onOpenSourceTab?(url)
            else {
                if busy(url) { result.busy.append(url) }
                result.remaining.append(url)
                continue
            }
            // Opening a sibling selects that tab and hides the original host. Keep feedback
            // on a visible editor from this operation even if a later file cannot open.
            if let window = owner.window, window.isVisible { result.host = window }
            guard owner.canBeginEditing(url), reader.knowledgeRoot == root, owner.knowledgeRoot == root,
                MarkdownDraft.matches(bytes, source: owner.readingSource ?? ""), !busy(url),
                moveIsCurrent, current(draft)
            else {
                if busy(url) { result.busy.append(url) }
                result.remaining.append(url)
                continue
            }
            let writer = writing.show(draft, selection: range, owner: owner)
            guard owner.writer === writer, writer.canPerformCommands, !writer.hasChanges,
                writer.editor.string.utf8.elementsEqual(draft.text.utf8), moveIsCurrent, current(draft)
            else {
                result.remaining.append(url)
                continue
            }
            writer.showEditor()
            owner.window?.makeFirstResponder(writer.editor)
            writer.editor.breakUndoCoalescing()
            if !writer.editor.insertLiteral(edit.replacement, replacing: range) { result.remaining.append(url) }
            writer.editor.breakUndoCoalescing()
        }
        return result
    }
}

extension WorkspaceFileActions {
    /// Only a completed in-app rename can offer this review. A cancelled sheet leaves the move
    /// intact. A failed freshness check offers a new preview, never an automatic retry of edits.
    func reviewIncomingLinks(
        from original: WorkspaceFile, to destination: URL, in root: URL, reader: ReaderWindow,
        writing: WritingSessions
    ) async {
        guard let window = reader.window, reader.knowledgeRoot == root, let grant = reader.projectIdentity else {
            return
        }
        func current() -> Bool {
            !Task.isCancelled && reader.window === window && window.isVisible && window.attachedSheet == nil
                && reader.knowledgeRoot == root && reader.projectIdentity == grant
        }
        func check<Value: Sendable>(_ title: String, _ operation: @escaping @Sendable () throws -> Value)
            async -> Result<Value, Error>?
        {
            guard current() else { return nil }
            let result = await reader.activity.check(title, on: reader.comparison.view) {
                let work = Task.detached(priority: .userInitiated, operation: operation)
                return await withTaskCancellationHandler(
                    operation: { await work.result }, onCancel: { work.cancel() })
            }
            return current() ? result : nil
        }
        var previous: LinkRepair?
        var selected = Set<Int>()
        while current() {
            let result = await check(knowledgeFixString("checking")) {
                try LinkRepair.scan(root: root, original: original, destination: destination)
            }
            guard let result else { return }
            guard case .success(let plan?) = result else {
                let alert = NSAlert()
                if case .success(nil) = result {
                    guard previous != nil else { return }
                    alert.messageText = repairString("noPreview")
                    alert.addButton(withTitle: sidebarString("Done")).keyEquivalent = "\u{1b}"
                    await alert.beginSheetModal(for: window)
                    return
                }
                alert.messageText = repairString("unavailable")
                alert.addButton(withTitle: pullRequestString("retry"))
                alert.addButton(withTitle: writingString("cancel")).keyEquivalent = "\u{1b}"
                guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
                continue
            }
            let review = plan.review(writing: writing, previous: previous, selection: selected)
            if !review.files.contains(where: \.available), let reason = review.unmatchedNotice {
                let alert = NSAlert()
                alert.messageText = review.summary
                alert.informativeText = reason
                alert.addButton(withTitle: sidebarString("Done")).keyEquivalent = "\u{1b}"
                await alert.beginSheetModal(for: window)
                return
            }
            let accepted = await withCheckedContinuation { continuation in
                review.present(on: window) { continuation.resume(returning: $0) }
            }
            guard accepted else { return }
            let chosen = review.selected
            let batch = await check(integrityAction("checking")) { try plan.prepare(selected: chosen) }
            guard let batch else { return }
            guard case .success(let edits) = batch else {
                previous = plan
                selected = chosen
                continue
            }
            let opened = plan.openDrafts(edits, from: reader, writing: writing)
            if opened.needsReview {
                previous = plan
                selected = chosen
                continue
            }
            if !opened.remaining.isEmpty {
                func paths(_ urls: [URL]) -> String {
                    urls.map { $0.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/") }
                        .joined(separator: "\n")
                }
                let alert = NSAlert()
                alert.messageText = repairString("unavailable")
                var detail = paths(opened.remaining.filter { !opened.busy.contains($0) })
                if !opened.busy.isEmpty {
                    if !detail.isEmpty { detail += "\n" }
                    detail += repairString("busy", paths(opened.busy))
                }
                alert.informativeText = detail
                if let host = opened.host, host.isVisible {
                    await alert.beginSheetModal(for: host)
                } else if window.isVisible {
                    await alert.beginSheetModal(for: window)
                }
            }
            return
        }
    }
}
