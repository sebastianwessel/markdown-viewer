import Foundation
import ReaderRendering
import Synchronization

enum ReviewDecision: String, CaseIterable, Sendable {
    case pending, accepted, reopen, dismissed
}

struct ReviewItem: Sendable {
    let path: String
    let note: ReviewNote
    /// Verified Markdown coordinates in the actual file handed off, which
    /// may differ from the earlier Git version on which this note was made.
    let range: NSRange?
}

struct ReviewCheckpoint: Sendable {
    fileprivate struct Snapshot: Sendable {
        let id: UUID
        let created: Date
        let root: String
        let folder: ProjectFolderIdentity
        let items: [ReviewItem]
        let instructions: String?
        let files: [String: CheckpointFile]
    }

    fileprivate struct State: Sendable {
        var revision: UUID?
        var decisions: [UUID: ReviewDecision] = [:]
        var fingerprints: [UUID: String] = [:]
        var responses: [UUID: String] = [:]
    }

    fileprivate let snapshot: Snapshot
    fileprivate var state = State()
    fileprivate(set) var sources = ReviewSources()
    fileprivate var outdated = Set<UUID>()
    var id: UUID { snapshot.id }
    var reviewRoot: URL { URL(fileURLWithPath: snapshot.root, isDirectory: true) }
    var created: Date { snapshot.created }
    var items: [ReviewItem] { snapshot.items }
    var instructions: String? { snapshot.instructions }
    var decisions: [UUID: ReviewDecision] {
        get { outdated.isEmpty ? state.decisions : state.decisions.filter { !outdated.contains($0.key) } }
        set {
            let previous = state.decisions.filter { outdated.contains($0.key) }
            outdated.subtract(newValue.keys)
            state.decisions = previous.merging(newValue) { _, latest in latest }
        }
    }
    var responses: [UUID: String] {
        get { state.responses }
        set { state.responses = newValue }
    }

    func baseline(for path: String) -> String? { snapshot.files[path]?.text }

    /// Replies are evidence from the sender. They carry no authority to
    /// close requests, supply paths, or modify the captured instructions.
    mutating func importResponses(_ text: String) throws {
        guard text.utf8.count <= 1_048_576,
            let replies = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)),
            !replies.isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        let known = Set(items.map { $0.note.id })
        var validated: [UUID: String] = [:]
        for (key, reply) in replies {
            guard let id = UUID(uuidString: key), known.contains(id) || decisions[id] == .reopen,
                validated[id] == nil,
                !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw CocoaError(.fileReadCorruptFile) }
            validated[id] = reply
        }
        state.responses.merge(validated) { _, reply in reply }
    }

    func openDrafts(_ evidence: [ReviewEvidence] = []) -> [ReviewDraft] {
        let root = reviewRoot
        return items.compactMap { item -> ReviewDraft? in
            let decision = decisions[item.note.id] ?? .pending
            guard decision == .pending || decision == .reopen else { return nil }
            let path = evidence.first { $0.id == item.note.id }?.path ?? item.path
            // The handoff line may no longer locate this passage.
            return ReviewDraft(url: root.appendingPathComponent(path), note: item.note, source: nil)
        }
    }

    func followUp(_ evidence: [ReviewEvidence] = []) -> String {
        let drafts = openDrafts(evidence)
        var body = ReviewDraft.markdown(drafts, root: reviewRoot)
        for row in evidence where row.item == nil && decisions[row.id] == .reopen {
            if body.isEmpty { body = "# Review requests" }
            body += "\n\n## Recheck additional edit · \(row.path)\nID: \(row.id.uuidString)"
            body += "\n\nPlease explain the change at this location before making further edits."
            if let line = row.line { body += " Check line \(line)." }
        }
        guard !body.isEmpty, let instructions, !instructions.isEmpty else { return body }
        return body + "\n\n" + instructions
    }
}

struct ReviewCheckpointStore: Sendable {
    private static let snapshotLimit = 128 * 1024 * 1024
    private static let stateLimit = 4 * 1024 * 1024
    private let root: URL
    let sourceScope: ReviewSources.Scope
    // A handoff is a baseline for this run, never an authoritative record
    // of what is in the checkout. All windows compare against the same copy.
    final class Session: Sendable {
        static let current = Session()
        fileprivate let history = Mutex<[ProjectFolderIdentity: [UUID: ReviewCheckpoint]]>([:])
    }
    private let session: Session
    private let identity: ProjectFolderIdentity?

    private func currentFolder() throws -> ProjectFolderIdentity {
        guard let identity, ProjectFolderIdentity(root) == identity else { throw CocoaError(.fileReadNoPermission) }
        return identity
    }

    private func owns(_ checkpoint: ReviewCheckpoint) -> Bool {
        checkpoint.snapshot.root == root.path && checkpoint.snapshot.folder == (try? currentFolder())
    }

    init(root: URL, projectGrant: URL? = nil, session: Session = .current) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        sourceScope = .init(root: self.root, grant: projectGrant?.standardizedFileURL)
        self.session = session
        identity = ProjectFolderIdentity(self.root)
    }

    func capture(_ drafts: [ReviewDraft], instructions: String? = nil) throws -> ReviewCheckpoint {
        let folder = try currentFolder()
        guard !drafts.isEmpty, Set(drafts.map(\.id)).count == drafts.count,
            drafts.allSatisfy({ ReviewDraft.shareable($0.note) })
        else { throw CocoaError(.fileWriteUnknown) }
        var files: [String: CheckpointFile] = [:]
        var remaining = Self.snapshotLimit
        let items = try drafts.map { draft in
            try Task.checkCancellation()
            let url = draft.url.standardizedFileURL
            guard let path = CheckpointFile.path(of: url, in: root) else { throw CocoaError(.fileReadNoPermission) }
            let file = try files[path] ?? CheckpointFile.read(path, in: root)
            if files[path] == nil {
                remaining -= file.text?.utf8.count ?? 0
                guard remaining >= 0 else { throw CocoaError(.fileReadTooLarge) }
                files[path] = file
            }
            return ReviewItem(path: path, note: draft.note, range: file.range(for: draft))
        }
        let checkpoint = ReviewCheckpoint(
            snapshot: .init(
                id: UUID(), created: Date(), root: root.path, folder: folder,
                items: items, instructions: instructions, files: files))
        try Task.checkCancellation()
        _ = try currentFolder()
        session.history.withLock { $0[folder, default: [:]][checkpoint.id] = checkpoint }
        return checkpoint
    }

    func history() throws -> [ReviewCheckpoint] {
        try Task.checkCancellation()
        let folder = try currentFolder()
        let snapshots = session.history.withLock { $0[folder] ?? [:] }
        return snapshots.values.filter { $0.snapshot.root == root.path }.sorted { $0.created > $1.created }
    }

    func latest() throws -> ReviewCheckpoint? {
        try Task.checkCancellation()
        let folder = try currentFolder()
        return session.history.withLock {
            $0[folder]?.values.lazy.filter { $0.snapshot.root == root.path }.max { $0.created < $1.created }
        }
    }

    func needsReview(_ checkpoint: ReviewCheckpoint) -> Bool {
        guard owns(checkpoint) else { return false }
        if !checkpoint.sources.watches.isEmpty || checkpoint.items.contains(where: { $0.note.relatedID != nil }) {
            return verify(checkpoint, discover: false).contains { row in
                if let key = checkpoint.state.fingerprints[row.id], key != row.fingerprint { return true }
                let choice = checkpoint.decisions[row.id] ?? .pending
                return (choice == .pending || choice == .reopen)
                    && (row.status != .unchanged || row.previousPath != nil || row.sources.changed
                        || row.linkedSourceChanged)
            }
        }
        let byPath = Dictionary(grouping: checkpoint.items, by: \.path)
        for (path, items) in byPath {
            guard !Task.isCancelled, let file = checkpoint.snapshot.files[path] else { return false }
            let comparison = CheckpointComparison(file: file, path: path, root: root)
            guard comparison.hasChanges || items.contains(where: { checkpoint.state.fingerprints[$0.note.id] != nil })
            else { continue }
            let rows = items.map(comparison.verify) + comparison.otherChanges()
            if rows.contains(where: { row in
                if let key = checkpoint.state.fingerprints[row.id], key != row.fingerprint { return true }
                let choice = checkpoint.decisions[row.id] ?? .pending
                return comparison.hasChanges && (choice == .pending || choice == .reopen)
                    && (row.status != .unchanged || row.previousPath != nil)
            }) {
                return true
            }
        }
        return false
    }

    /// Compare both revisions under the same lock so an older window cannot
    /// overwrite a decision or a change to the files being watched.
    private func update(
        _ checkpoint: ReviewCheckpoint, _ change: (inout ReviewCheckpoint?) -> Void
    ) throws {
        let folder = try currentFolder()
        try session.history.withLock { history in
            guard checkpoint.snapshot.root == root.path,
                let saved = history[folder]?[checkpoint.id],
                saved.state.revision == checkpoint.state.revision,
                saved.sources.revision == checkpoint.sources.revision
            else { throw CocoaError(.fileWriteFileExists) }
            change(&history[folder, default: [:]][checkpoint.id])
            if history[folder]?.isEmpty == true { history[folder] = nil }
        }
    }

    // An open follow-up can outlive a deletion or a decision in another
    // window, even if the underlying comments themselves haven't changed.
    func staleRequests(in checkpoint: ReviewCheckpoint, evidence: [ReviewEvidence] = []) throws -> Set<UUID> {
        try Task.checkCancellation()
        try update(checkpoint) { _ in }
        return ReviewDraft.staleIDs(in: checkpoint.openDrafts(evidence))
    }

    // The full documents are immutable. Only write the small decision record
    // on a click and reject stale edits from another window.
    func save(_ checkpoint: inout ReviewCheckpoint, deciding row: ReviewEvidence? = nil) throws {
        try Task.checkCancellation()
        guard owns(checkpoint) else { throw CocoaError(.fileWriteFileExists) }
        var next = checkpoint.state
        if let row {
            // Reject a decision on an outdated preview, including a file
            // replaced or moved while the sheet was open.
            let path = row.previousPath ?? row.path
            guard let file = checkpoint.snapshot.files[path],
                let (currentPath, current) = try? file.current(path: path, root: root),
                currentPath == row.path, row.matches(current)
            else { throw CocoaError(.fileWriteFileExists) }
            if row.discussion != nil || !checkpoint.sources.watches.isEmpty {
                guard let fresh = verify(checkpoint, discover: false).first(where: { $0.id == row.id }),
                    fresh.fingerprint == row.fingerprint,
                    next.decisions[row.id] != .accepted
                        || (!fresh.sources.unavailable && !fresh.linkedSourceUnavailable)
                else { throw CocoaError(.fileWriteFileExists) }
            }
            next.fingerprints[row.id] = row.fingerprint
        }
        next.fingerprints = next.fingerprints.filter { next.decisions[$0.key] != nil }
        var remaining = Self.stateLimit
        for response in next.responses.values {
            remaining -= response.utf8.count
            guard remaining >= 0 else { throw CocoaError(.fileReadTooLarge) }
        }
        next.revision = UUID()
        try update(checkpoint) { $0?.state = next }
        checkpoint.state = next
    }

    /// Roll back both the judgment and its evidence if updating Notes failed.
    func restore(_ saved: inout ReviewCheckpoint, from previous: ReviewCheckpoint) throws {
        guard saved.id == previous.id else { throw CocoaError(.fileWriteUnknown) }
        var restored = previous
        restored.state.revision = saved.state.revision
        try save(&restored)
        saved = restored
    }

    func delete(_ checkpoint: ReviewCheckpoint) throws {
        try update(checkpoint) { $0 = nil }
    }

    func verify(_ checkpoint: inout ReviewCheckpoint) -> [ReviewEvidence] {
        let rows = verify(checkpoint)
        // Show stale judgments as pending without erasing them when a
        // different request is decided or a response is imported.
        checkpoint.outdated = Set(
            rows.compactMap { row in
                guard let key = checkpoint.state.fingerprints[row.id], key != row.fingerprint else { return nil }
                return row.id
            })
        return rows
    }

    func verify(_ checkpoint: ReviewCheckpoint, discover: Bool = true) -> [ReviewEvidence] {
        guard owns(checkpoint) else { return [] }
        var results: [UUID: ReviewEvidence] = [:]
        var others: [ReviewEvidence] = []
        let byPath = Dictionary(grouping: checkpoint.items, by: \.path)
        for path in byPath.keys.sorted() {
            if Task.isCancelled { return [] }
            guard let file = checkpoint.snapshot.files[path], let items = byPath[path] else { continue }
            let comparison = CheckpointComparison(file: file, path: path, root: root)
            for item in items { results[item.note.id] = comparison.verify(item) }
            others += comparison.otherChanges()
        }
        var rows = checkpoint.items.compactMap { results[$0.note.id] }
        checkpoint.sources.apply(to: &rows, scope: sourceScope, discover: discover)
        ReviewDiscussion.connect(&rows)
        for i in rows.indices {
            if let key = checkpoint.state.fingerprints[rows[i].id], key != rows[i].fingerprint {
                rows[i].earlierDecision = checkpoint.state.decisions[rows[i].id]
            }
        }
        return rows + others
    }

    func track(_ change: ReviewSources.Change, for id: UUID, in checkpoint: ReviewCheckpoint) throws {
        try Task.checkCancellation()
        guard owns(checkpoint),
            let item = checkpoint.items.first(where: { $0.note.id == id })
        else { throw CocoaError(.fileReadNoPermission) }
        var tracked = checkpoint.sources
        try tracked.update(change, item: item, scope: sourceScope)
        try tracked.validate(for: checkpoint)
        try Task.checkCancellation()
        try update(checkpoint) { $0?.sources = tracked }
    }
}
