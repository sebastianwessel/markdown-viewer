import AppKit
import ReaderRendering

func assistantDecisionString(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: localized(key, table: "AssistantDecision"), arguments: arguments)
}

/// An approval belongs to the exact text in the editors opened by one review.
/// Keep the editors weak. A subsequent tab with the same path cannot inherit it.
@MainActor
final class AssistantDraftGroup {
    private struct Member {
        weak var writer: WritingWindow?
        let approved: String
    }

    private let approved: [URL]
    private var replacements = [URL: [String]]()
    private let names: [URL: String]
    private var expected: [URL: Data]
    private var members = [URL: Member]()
    private var focusCheck: Task<Void, Never>?
    private(set) var busy = false
    private(set) var checked = Set<URL>()
    private(set) var conflicts = Set<URL>()

    init(approved: [URL], evidence: [URL: Data], root: URL) {
        self.approved = approved
        names = Dictionary(
            uniqueKeysWithValues: evidence.keys.map {
                ($0, $0.path(below: root))
            })
        expected = evidence
    }

    init(project: AssistantProject, approved: [(url: URL, edits: [String])]) {
        self.approved = approved.map(\.url)
        replacements = Dictionary(uniqueKeysWithValues: approved)
        names = Dictionary(
            project.files.map { ($0.url, project.displayName($0)) }, uniquingKeysWith: { first, _ in first })
        expected = Dictionary(project.files.map { ($0.url, $0.bytes) }, uniquingKeysWith: { first, _ in first })
    }

    func register(_ writer: WritingWindow) {
        guard let url = writer.draft.fileURL, approved.contains(url), members[url] == nil,
            writer.hasChanges, let bytes = expected[url], writer.draft.savedBytes == bytes
        else { return }
        members[url] = Member(writer: writer, approved: writer.editor.string)
        refresh()
    }

    private func writer(at url: URL) -> WritingWindow? {
        guard let member = members[url], let writer = member.writer,
            writer.guidance?.group === self, writer.readerOwner?.writer === writer,
            writer.draft.fileURL == url, writer.editor.string.utf8.elementsEqual(member.approved.utf8),
            writer.draft.savedBytes == expected[url]
        else { return nil }
        return writer
    }

    var pending: [URL] { approved.filter { writer(at: $0)?.hasChanges == true } }
    var skipped: [URL] { approved.filter { writer(at: $0) == nil } }

    func isApprovedSave(_ writer: WritingWindow) -> Bool {
        guard !writer.hasChanges, let url = writer.draft.fileURL else { return false }
        return self.writer(at: url) === writer
    }

    func matchesSavedProject(_ project: AssistantProject) -> Bool {
        !busy && conflicts.isEmpty && checked == Set(approved) && !project.excerptsOnly
            && expected.count == project.files.count && project.files.allSatisfy { expected[$0.url] == $0.bytes }
    }

    /// Only repeat approved wording still present in the verified saved files.
    /// Never send old text, reviewer comments, filenames or proposal rationales.
    func savedPassages(in project: AssistantProject) -> [String] {
        guard matchesSavedProject(project) else { return [] }
        return project.files.flatMap { file -> [String] in
            guard let edits = replacements[file.url], let range = Range(file.range, in: project.source)
            else { return [] }
            let body = project.source[range]
            return edits.filter { !$0.isEmpty && body.range(of: $0, options: .literal) != nil }
        }
    }

    func saved(_ writer: WritingWindow) {
        guard let url = writer.draft.fileURL, let member = members[url], member.writer === writer,
            !writer.hasChanges, writer.draft.text.utf8.elementsEqual(member.approved.utf8),
            let bytes = writer.draft.savedBytes
        else { return refresh() }
        expected[url] = bytes
        recheckSaved()
    }

    /// Saving one file or undoing back to its saved version only checks disk.
    /// Neither action authorizes writing any other pending draft.
    func recheckSaved() {
        guard !busy else { return refresh() }
        beginVerification()
        Task {
            _ = await verifyFiles()
            busy = false
            refresh()
        }
    }

    /// Keep the controls stable on a tab switch. A later focus event or
    /// explicit action supersedes this read without waiting for it.
    func revalidateOnFocus() {
        guard !busy, !checked.isEmpty || !conflicts.isEmpty else { return }
        focusCheck?.cancel()
        focusCheck = Task {
            let previous = (checked, conflicts)
            _ = await verifyFiles()
            guard !Task.isCancelled else { return }
            focusCheck = nil
            if previous != (checked, conflicts) { refresh() }
        }
    }

    private func beginVerification() {
        focusCheck?.cancel()
        focusCheck = nil
        busy = true
        refresh()
    }

    func refresh() {
        checked = checked.filter { writer(at: $0)?.hasChanges == false }
        let pending = self.pending
        let skipped = self.skipped
        let label: String
        let action: String?
        if busy {
            label = knowledgeFixString("checking")
            action = nil
        } else if !conflicts.isEmpty {
            let saved = checked.subtracting(conflicts)
            let prefix = saved.isEmpty ? "" : assistantDecisionString("checked", saved.count) + " · "
            label = prefix + assistantDecisionString("changed", list(conflicts))
            action = decisionString("retry")
        } else if !pending.isEmpty {
            label = assistantDecisionString("pending", list(pending))
            action = assistantDecisionString("save", pending.count)
        } else {
            label = assistantDecisionString("checked", checked.count)
            action = nil
        }
        let notice = skipped.isEmpty ? label : assistantDecisionString("skipped", list(skipped)) + " · " + label
        for url in approved {
            guard let writer = members[url]?.writer, let guidance = writer.guidance, guidance.group === self else {
                continue
            }
            let eligible = self.writer(at: url) === writer
            let review =
                eligible && !busy && conflicts.isEmpty && pending.isEmpty && checked.contains(url)
                && canReview(from: writer)
            guidance.showGroup(
                notice, action: eligible ? (review ? proposalReviewString("title") : action) : nil,
                busy: busy, review: review)
        }
    }

    private func list(_ urls: some Sequence<URL>) -> String {
        AssistantLanguage.fileList(urls.map { names[$0] ?? $0.lastPathComponent }.sorted())
    }

    private func canReview(from writer: WritingWindow) -> Bool {
        guard let owner = writer.readerOwner, let root = owner.repositoryRoot,
            checked.allSatisfy({ self.writer(at: $0)?.readerOwner?.repositoryRoot == root })
        else { return false }
        return writer.reviewPull == nil ? owner.canCreatePullFromFiles : owner.canUpdatePullRequest
    }

    @concurrent
    private static func changedFiles(in snapshot: [URL: Data]) async -> Set<URL> {
        Set(snapshot.compactMap { url, bytes in ReaderFileData.matchesSingleLink(url, bytes: bytes) ? nil : url })
    }

    /// Recheck both the selected files and the definitions the review relied on.
    /// No network request or model invocation is part of saving.
    private func verifyFiles() async -> Bool {
        let initial = expected
        while !Task.isCancelled {
            let snapshot = expected
            let changed = await Self.changedFiles(in: snapshot)
            guard !Task.isCancelled else { return false }
            // A second manual save may have finished during the file read.
            // Refresh the displayed result but don't continue an older action.
            guard snapshot == expected else { continue }
            conflicts = changed
            checked = Set(approved.filter { !changed.contains($0) && self.writer(at: $0)?.hasChanges == false })
            return changed.isEmpty && initial == snapshot
        }
        return false
    }

    func advance(from writer: WritingWindow, review: Bool) {
        guard !busy, let current = writer.draft.fileURL, self.writer(at: current) === writer else { return }
        let targets = pending
        let selection = checked
        guard !review || (targets.isEmpty && checked.contains(current)) else { return }
        beginVerification()
        Task {
            var presentReview = false
            defer {
                busy = false
                refresh()
                if presentReview {
                    writer.readerOwner?.reviewPullChanges(creating: writer.reviewPull == nil, includedFiles: checked)
                }
            }
            guard await verifyFiles() else { return }
            if review {
                guard self.writer(at: current) === writer, writer.readerOwner?.reviewContent == nil,
                    writer.host?.isKeyWindow == true, canReview(from: writer), checked == selection,
                    checked.contains(current),
                    self.pending.isEmpty, !writer.hasChanges
                else { return }
                presentReview = true
                return
            }
            for (index, url) in targets.enumerated() {
                // A save can present a sheet or await coordination. Recheck
                // supporting pages before committing another draft to disk.
                if index > 0, !(await verifyFiles()) { return }
                guard let target = self.writer(at: url), target.hasChanges, target.canPerformCommands else { break }
                let success = await withCheckedContinuation { result in
                    target.save(asCopy: false) { result.resume(returning: $0) }
                }
                if !success { break }
            }
            _ = await verifyFiles()
        }
    }
}
