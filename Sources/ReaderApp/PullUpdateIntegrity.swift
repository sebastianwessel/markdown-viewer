import Foundation
import ReaderRendering

/// Check the result of the commit plan. A saved page can contain unrelated,
/// unchecked work, so it cannot stand in for either side of this comparison.
struct PullUpdateIntegrity: Sendable {
    let report: KnowledgeIntegrity
    let matchesSavedPages: Bool

    /// A public title, focus change or visit to the PR composer cannot alter
    /// the material under review. An edit range or file selection can.
    enum Selection: Equatable {
        case changes(IndexSet, [[PullUpdateEdit]])
        case newPage
    }

    struct Companion: Sendable {
        let issue: String
        let index: Int
        let path: String
        let replacement: String
    }

    let companion: Companion?

    static func check(_ draft: PullUpdatePreview, scope: ReviewSources.Scope) throws -> Self {
        guard draft.root == scope.root else { throw PullUpdateError.updateChanged }
        return try check(
            head: draft.head, projected: PullUpdatePlan.project(draft.selectedFiles, steps: draft.topics.map(\.edits)),
            scope: scope,
            choices: draft.pendingCommit == nil ? draft : nil)
    }

    static func check(_ proposal: FileProposal, scope: ReviewSources.Scope) throws -> Self {
        try check(
            head: proposal.baseCommit,
            projected: [.init(path: proposal.path, original: nil, current: proposal.markdown)],
            scope: scope, choices: nil)
    }

    private static func check(
        head: String, projected: [PullUpdateFile], scope: ReviewSources.Scope, choices: PullUpdatePreview?
    ) throws -> Self {
        let root = scope.root
        guard let folder = scope.folder, AssistantProjectSearch.canSuggest(in: folder),
            GitInspection.isCommitID(head),
            GitInspection.root(containing: folder) == root,
            let policy = AssistantRelatedContext.Boundary(folder: folder, allowMermaid: false)
        else { throw PullUpdateError.updateChanged }

        func admitted(_ url: URL) -> Bool {
            var boundary = policy
            guard boundary.accept(url), GitInspection.root(containing: url.deletingLastPathComponent()) == root
            else { return false }
            var directory = url.deletingLastPathComponent()
            while directory.pathComponents.count > folder.pathComponents.count {
                guard !ProjectDocumentIndex.ignoredDirectories.contains(directory.lastPathComponent.lowercased()),
                    (try? directory.resourceValues(forKeys: [.isPackageKey]).isPackage) == false
                else { return false }
                directory.deleteLastPathComponent()
            }
            return true
        }

        var before = [URL: Data]()
        var after = [URL: Data]()
        var partial = false
        var remaining = RelatedPassageInventory.byteLimit
        var available = KnowledgeWindow.batchSize
        let fileLimit = RelatedPassageInventory.fileByteLimit
        // Preserve the selected material first, even deep in a large checkout.
        for file in projected {
            try Task.checkCancellation()
            guard CheckpointFile.valid(file.path) else { throw PullUpdateError.updateChanged }
            let url = root.appendingPathComponent(file.path, isDirectory: false)
            let size = max(file.current.utf8.count, file.original?.utf8.count ?? 0)
            guard available > 0, size <= min(remaining, fileLimit), admitted(url) else {
                partial = true
                continue
            }
            before[url] = file.original.map { Data($0.utf8) }
            after[url] = Data(file.current.utf8)
            remaining -= size
            available -= 1
        }

        // Restrict Git's inventory to the grant itself. In particular a
        // nested folder must not reveal neighboring documents in this repo.
        let paths = CheckpointFile.path(of: folder, in: root).map { [$0] } ?? []
        let inspection = GitInspection()
        let tree = try inspection.markdownBlobs(at: head, in: root, paths: paths)
        var support: [(file: URL, id: String)] = []
        for blob in tree {
            try Task.checkCancellation()
            guard CheckpointFile.valid(blob.path) else { throw PullUpdateError.updateChanged }
            let url = root.appendingPathComponent(blob.path, isDirectory: false)
            guard after[url] == nil else { continue }
            if blob.path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            guard support.count < available else {
                partial = true
                break
            }
            guard admitted(url) else {
                partial = true
                continue
            }
            support.append((url, blob.id))
        }
        guard scope.folder == folder else { throw PullUpdateError.updateChanged }
        let contents = try inspection.readMarkdownBlobs(
            support.map(\.id), root: root, byteLimit: remaining, fileLimit: fileLimit)
        for (file, id) in support {
            try Task.checkCancellation()
            guard let text = contents[id], text.utf8.count <= remaining else {
                partial = true
                continue
            }
            let data = Data(text.utf8)
            before[file] = data
            after[file] = data
            remaining -= data.count
        }
        let report = try KnowledgeIntegrity.compare(root: folder, before: before, after: after, partial: partial)
        guard scope.folder == folder else { throw PullUpdateError.updateChanged }
        // A projected passage can be displayed but must never become an
        // editable draft against a different version on disk.
        let cited = Set(report.issues.flatMap { [$0.source.url] + $0.related.map(\.url) })
        let current =
            !cited.isEmpty
            && cited.allSatisfy { file in
                guard let bytes = after[file] else { return false }
                return ReaderFileData.matchesSingleLink(file, bytes: bytes)
            }
        let companion = try choices.flatMap {
            try matchCorrection(in: $0, for: report, before: before, after: after)
        }
        try Task.checkCancellation()
        return Self(report: report, matchesSavedPages: current, companion: companion)
    }

    /// Offer an unchecked page only when the entire saved difference is
    /// exactly the matching sentence. A second comparison must remove the
    /// finding without introducing another one. Recheck after inclusion too.
    private static func matchCorrection(
        in draft: PullUpdatePreview, for report: KnowledgeIntegrity, before: [URL: Data], after: [URL: Data]
    ) throws -> Companion? {
        guard !report.partial else { return nil }
        for issue in report.issues where issue.kind == .changedCopy && issue.related.count == 1 {
            try Task.checkCancellation()
            let pair = [issue.source] + issue.related
            guard let changed = pair.first(where: report.changed),
                let other = pair.first(where: { $0.url != changed.url }),
                let path = CheckpointFile.path(of: other.url, in: draft.root),
                let index = draft.files.firstIndex(where: { $0.path.utf8.elementsEqual(path.utf8) }),
                !draft.selection.contains(index),
                let text = draft.files[index].original,
                Data(text.utf8) == other.bytes,
                let bounds = Range(other.range, in: text),
                text[bounds].utf8.elementsEqual(other.quote.utf8),
                let option = IntegrityRepair(issue: issue, report: report).options.first(where: {
                    $0.origin == .passage(.init(changed)) && $0.edits.count == 1
                }),
                let edit = option.edits.first, edit.source.sameSource(as: other)
            else { continue }
            let wording = edit.replacement
            let proposed = text.replacingCharacters(in: bounds, with: wording)
            guard proposed.utf8.elementsEqual(draft.files[index].current.utf8),
                ReaderFileData.matchesSingleLink(other.url, bytes: Data(proposed.utf8))
            else { continue }
            var alternative = after
            alternative[other.url] = Data(proposed.utf8)
            let matched = try KnowledgeIntegrity.compare(root: report.index.root, before: before, after: alternative)
            let retained = Set(report.issues.filter { $0.id != issue.id }.map(\.id))
            guard !matched.partial, matched.issues.allSatisfy({ retained.contains($0.id) }) else { return nil }
            return Companion(issue: issue.id, index: index, path: path, replacement: wording)
        }
        return nil
    }
}
