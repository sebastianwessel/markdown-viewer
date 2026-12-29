import AppKit

/// Owns the lifetime of a grouped proposal preview and the exact edits the
/// reader chose. A sheet and its writer approvals belong to one chat only.
@MainActor
final class AssistantProposalSession {
    private(set) var sheet: AssistantProposalReview?

    func reset() {
        choices.removeAll()
        approvedDrafts.removeAll()
        lastGroup = nil
        lastProvider = nil
    }

    private weak var lastGroup: AssistantDraftGroup?
    private var lastProvider: AssistantModel?

    // Cancel keeps checkboxes only, never an approval or a discarded topic.
    // An index is reusable only for the same batch, revision and open edits.
    private struct Choices {
        let revision: UUID
        let available: Set<Int>
        let selected: Set<Int>
    }
    private var choices = [UUID: Choices]()

    func canRecheck(_ project: AssistantProject, provider: AssistantModel) -> Bool {
        provider == lastProvider && lastGroup?.matchesSavedProject(project) == true
    }

    func savedPassages(in project: AssistantProject, provider: AssistantModel) -> [String] {
        guard provider == lastProvider else { return [] }
        return lastGroup?.savedPassages(in: project) ?? []
    }

    func present(_ review: AssistantProposalReview, on host: NSWindow, completed: @escaping (Bool) -> Void) {
        guard sheet == nil, host.attachedSheet == nil else { return }
        sheet = review
        review.present(on: host) { [weak self] confirmed in
            guard let self, self.sheet === review else { return }
            self.sheet = nil
            completed(confirmed)
        }
    }

    func review(
        model: AssistantOverview, index: Int, project: AssistantProject?, document: URL, source: String,
        provider: AssistantModel?, fromCard: Bool = false,
        on host: NSWindow, validate: @escaping (AssistantOverview) -> Bool
    ) {
        guard
            let review = AssistantProposalReview(
                model: model, index: index, project: project, document: document, source: source),
            let batch = model.findings.items[index].proposalBatch
        else { return }
        let available = review.selected
        choices = choices.filter { $0.value.revision == review.revision }
        if let prior = choices[batch], prior.available == available {
            review.selected = prior.selected
        }
        let finish: (Bool) -> Void = { [weak self, weak model] confirmed in
            guard let self, let model, model.revision == review.revision, !model.stale else { return }
            guard confirmed else {
                if review.allowsSelection {
                    self.choices[batch] = Choices(
                        revision: review.revision, available: available, selected: review.selected)
                }
                return
            }
            self.choices[batch] = nil
            Task { @MainActor [weak self] in
                guard let self, model.revision == review.revision, validate(model) else { return }
                if let project {
                    let included = review.files.compactMap { file -> (URL, [String])? in
                        let edits = file.hunks.filter { review.selected.contains($0.id) }.map(\.after)
                        return edits.isEmpty ? nil : (file.id, edits)
                    }
                    if included.count > 1 {
                        openingGroup = AssistantDraftGroup(project: project, approved: included)
                    }
                }
                lastGroup = openingGroup
                lastProvider = provider
                defer { openingGroup = nil }
                model.approveSelection(review) { index in
                    let item = model.findings.items[index]
                    guard let passage = item.evidence.first, let replacement = item.replacement,
                        let file = review.files.first(where: { $0.hunks.contains { $0.id == index } })
                    else { return }
                    let group = model.proposals(for: passage)
                    guard !group.isEmpty,
                        let edit = AssistantFileEdit(
                            passage: passage, replacement: replacement, proposals: group, source: source,
                            project: project)
                    else { return }
                    self.approvedSelection = (file.id, edit.item, edit.replacement)
                    defer { self.approvedSelection = nil }
                    model.perform(.propose, at: index, revision: review.revision)
                }
            }
        }
        if fromCard {
            guard project == nil, model.canOpenDraft(at: index), review.canConfirm, review.selected == [index],
                !review.allowsSelection, review.unmatchedNotice == nil, sheet == nil, host.attachedSheet == nil
            else { return }
            finish(true)
        } else {
            present(review, on: host, completed: finish)
        }
    }

    private struct ApprovedDraft {
        weak var writer: WritingWindow?
        let original: Data
        let text: String
        let revision: UUID
    }

    private var approvedDrafts = [URL: ApprovedDraft]()
    private(set) var openingGroup: AssistantDraftGroup?
    private var approvedSelection: (url: URL, item: AssistantEvidence, replacement: String)?

    /// Valid only during synchronous dispatch from the confirmed grouped preview.
    /// Other commands still go through the ordinary per-file confirmation.
    func approvedSelection(at url: URL?, item: AssistantEvidence, replacement: String) -> Bool {
        guard let approval = approvedSelection, url == approval.url, item == approval.item,
            item.quote.utf8.elementsEqual(approval.item.quote.utf8),
            replacement.utf8.elementsEqual(approval.replacement.utf8)
        else { return false }
        approvedSelection = nil
        return true
    }

    func register(_ writer: WritingWindow, at url: URL, project: AssistantProject, revision: UUID) {
        guard writer.draft.fileURL == url,
            let original = project.files.first(where: { $0.url == url })?.bytes, writer.draft.savedBytes == original,
            writer.hasChanges
        else { return }
        approvedDrafts[url] = ApprovedDraft(
            writer: writer, original: original, text: writer.editor.string,
            revision: revision)
    }

    /// Accept only a save from the same writer with the approved text. Undo,
    /// intervening edits, external writes and changes to other files invalidate.
    func remaining(
        afterSaving url: URL, in old: AssistantProject, analysis: AssistantOverview
    ) -> (AssistantProject, AssistantFindings)? {
        guard sheet == nil,
            !old.excerptsOnly, let approved = approvedDrafts.removeValue(forKey: url),
            approved.revision == analysis.revision, let writer = approved.writer,
            writer.draft.fileURL == url, writer.draft.text.utf8.elementsEqual(approved.text.utf8),
            writer.editor.string.utf8.elementsEqual(approved.text.utf8),
            let next = AssistantProject(resuming: old),
            zip(old.files, next.files).allSatisfy({ before, after in
                before.url == url
                    ? before.bytes == approved.original && after.bytes == writer.draft.savedBytes
                    : before.bytes == after.bytes
            })
        else { return nil }
        let opened = Set(
            approvedDrafts.compactMap { path, draft in
                draft.revision == analysis.revision && draft.writer?.hasChanges == true ? path : nil
            })
        var remaining = AssistantFindings()
        for (index, item) in analysis.findings.items.enumerated() where analysis.status[index] == nil {
            remaining.appendRemaining(item, previous: old, current: next, excluding: opened.union([url]))
        }
        guard !remaining.items.isEmpty else { return nil }
        remaining.partial = true
        return (next, remaining)
    }
}
