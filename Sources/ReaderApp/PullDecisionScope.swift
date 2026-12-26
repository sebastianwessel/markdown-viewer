import Foundation
import ReaderRendering

/// A team reply identifies a discussion, never a set of writable paths.
/// Only current, saved Markdown in the author's pinned checkout is eligible.
struct PullDecisionScope: Sendable {
    private let root: URL
    private let pull: GitHubReviewClient.Pull
    let files: [URL]
    let sizes: [URL: Int]
    let suggested: Set<URL>
    let related: Set<URL>
    let partial: Bool
    let outdated: Bool

    static func load(
        root: URL, pull: GitHubReviewClient.Pull, snapshot: GitSnapshot,
        reply: PullRequestComment, question: PullRequestComment, relatedRoot: URL? = nil
    ) async throws -> Self {
        guard snapshot.currentCommit == pull.head.sha, snapshot.targetCommit == pull.base.sha,
            question.inReplyTo == nil, reply.inReplyTo == question.id, question.id > 0, reply.id > 0,
            question.id != reply.id,
            reply.path.utf8.elementsEqual(question.path.utf8), CheckpointFile.valid(question.path),
            !reply.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            snapshot.changes.allSatisfy({ $0.root.path == root.path }),
            let boundary = AssistantRelatedContext.Boundary(folder: root, allowMermaid: false)
        else { throw PullUpdateError.updateChanged }
        try await checkCheckout(root, pull)

        // GitHub may retire a line after a push. Keep the discussion, but never
        // use its historic offset to target an edit in the current revision.
        let matches = snapshot.changes.filter { change in
            change.path.utf8.elementsEqual(question.path.utf8)
                || (change.status == .renamed && change.oldPath?.utf8.elementsEqual(question.path.utf8) == true)
        }
        guard matches.count == 1, let discussion = matches.first else { throw PullUpdateError.updateChanged }
        let primary = discussion.url

        func eligible(_ url: URL) -> Bool {
            var admission = boundary
            return admission.accept(url) && !TeamQuestions.hasRecordName(url)
                && !url.path.contains("\\")
                && !url.pathComponents.dropFirst(root.pathComponents.count).dropLast().contains {
                    ProjectDocumentIndex.ignoredDirectories.contains($0.lowercased())
                }
                && GitInspection.root(containing: url.deletingLastPathComponent())?.path == root.path
        }
        let changed = snapshot.changes.compactMap { change -> URL? in
            guard [.added, .modified, .renamed].contains(change.status), CheckpointFile.valid(change.path),
                eligible(change.url)
            else { return nil }
            return change.url
        }
        guard changed.contains(primary), let source = try? PullUpdateGit(root: root).savedFile(discussion.path)
        else { throw PullUpdateError.updateChanged }

        let folder = relatedRoot ?? root
        let canScan =
            relatedRoot != nil && folder.pathComponents.starts(with: root.pathComponents)
            && primary.pathComponents.starts(with: folder.pathComponents)
            && AssistantProjectSearch.canSuggest(in: folder)
            && GitInspection.root(containing: folder)?.path == root.path
        let context = AssistantRelatedContext(
            document: primary, source: source, root: canScan ? folder : root, included: [primary])
        let links = await context.suggestions()
        var candidates = [primary] + changed.filter { $0 != primary }
        let inPull = Set(candidates)
        var recommended = Set(links)
        var partial = changed.count != snapshot.changes.count || (relatedRoot != nil && !canScan)
        if canScan {
            var adjacent = links
            do {
                let search = try AssistantProjectSearch.scan(context, focus: question.body + "\n" + reply.body)
                partial = partial || search.partial
                for match in search.matches where match.suggested {
                    adjacent.append(match.id)
                    recommended.insert(match.id)
                }
            } catch {
                try Task.checkCancellation()
                partial = true
            }
            var seen = inPull
            for file in adjacent where seen.insert(file).inserted {
                if eligible(file) { candidates.append(file) } else { partial = true }
            }
        }

        try Task.checkCancellation()
        let sizes = try PullUpdateGit(root: root).unchangedMarkdown(candidates, at: pull.head.sha) {
            AssistantProject([$0])?.files.first?.bytes
        }
        guard sizes[primary] != nil, ReaderFileData.matchesSingleLink(primary, bytes: Data(source.utf8)) else {
            throw PullUpdateError.updateChanged
        }
        let files = candidates.filter { sizes[$0] != nil }
        var suggested: Set<URL> = [primary]
        var total = sizes[primary] ?? 0
        for file in files.dropFirst() where inPull.contains(file) && recommended.contains(file) {
            guard suggested.count < AssistantProject.maxItems, let size = sizes[file],
                size <= AssistantProject.maxBytes - total
            else {
                partial = true
                continue
            }
            suggested.insert(file)
            total += size
        }
        try await checkCheckout(root, pull)
        let currentLocation: Bool
        if question.kind == "file" {
            currentLocation = question.commit == pull.head.sha
        } else if let anchor = question.location(on: pull), !anchor.previous {
            // Count Git lines, including a final line without a trailing LF.
            let lines = source.utf8.count { $0 == 10 }
            currentLocation = anchor.line <= lines + (source.isEmpty || source.utf8.last == 10 ? 0 : 1)
        } else {
            currentLocation = false
        }
        // Put the pages already included in the decision together. Keep
        // that order while the reader checks or unchecks individual rows.
        let ordered = files.filter(suggested.contains) + files.filter { !suggested.contains($0) }
        return Self(
            root: root, pull: pull, files: ordered, sizes: sizes, suggested: suggested,
            related: Set(files).subtracting(inPull), partial: partial || files.count != candidates.count,
            outdated: !currentLocation || !discussion.path.utf8.elementsEqual(question.path.utf8))
    }

    func canSelect(_ selected: Set<URL>) -> Bool {
        guard let primary = files.first, selected.contains(primary), selected.count <= AssistantProject.maxItems else {
            return false
        }
        var remaining = AssistantProject.maxBytes
        for file in selected {
            guard let size = sizes[file], size <= remaining else { return false }
            remaining -= size
        }
        return true
    }

    func project(selecting selected: Set<URL>) async throws -> AssistantProject {
        try await Self.checkCheckout(root, pull)
        let urls = files.filter { selected.contains($0) }
        guard canSelect(selected), urls.count == selected.count,
            var admission = AssistantRelatedContext.Boundary(folder: root, allowMermaid: false),
            urls.allSatisfy({
                admission.accept($0)
                    && GitInspection.root(containing: $0.deletingLastPathComponent())?.path == root.path
            }),
            let project = AssistantProject(urls)
        else { throw PullUpdateError.updateChanged }
        let verified = try PullUpdateGit(root: root).unchangedMarkdown(urls, at: pull.head.sha) { url in
            project.files.first(where: { $0.url == url })?.bytes
        }
        try await Self.checkCheckout(root, pull)
        guard verified.count == selected.count, project.current else { throw PullUpdateError.updateChanged }
        return project
    }

    private static func checkCheckout(_ root: URL, _ pull: GitHubReviewClient.Pull) async throws {
        try Task.checkCancellation()
        guard GitInspection.root(containing: root)?.path == root.path,
            let checkout = try? await GitHubReviewClient(root: root).checkout(),
            pull.supportsCheckout(in: checkout.repository), checkout.head == pull.head.sha,
            try PullUpdateGit(root: root).branch().utf8.elementsEqual(pull.head.ref.utf8)
        else { throw PullUpdateError.checkoutRequired }
    }
}
