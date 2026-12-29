import CryptoKit
import Darwin
import Foundation
import ReaderRendering

enum ReviewDecision: String, Codable, CaseIterable, Sendable {
    case pending, accepted, reopen, dismissed
}

struct ReviewItem: Codable, Sendable {
    let path: String
    let note: ReviewNote
    /// Verified Markdown coordinates in the actual file handed off, which
    /// may differ from the earlier Git version on which this note was made.
    let range: NSRange?
}

struct ReviewCheckpoint: Sendable {
    fileprivate struct Snapshot: Codable, Sendable {
        let id: UUID
        let created: Date
        let root: String
        let items: [ReviewItem]
        let instructions: String?
        let files: [String: CheckpointFile]
    }

    fileprivate struct State: Codable, Sendable {
        var revision: UUID?
        var decisions: [UUID: ReviewDecision] = [:]
        var fingerprints: [UUID: String] = [:]
        var responses: [UUID: String] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            revision = try fields.decodeIfPresent(UUID.self, forKey: .revision)
            decisions = try fields.decode([UUID: ReviewDecision].self, forKey: .decisions)
            responses = try fields.decode([UUID: String].self, forKey: .responses)
            // Preserve readable history and replies. A decision without its
            // evidence must be checked again, even if the request ID matches.
            fingerprints =
                try fields.decodeIfPresent([UUID: String].self, forKey: .fingerprints)
                ?? decisions.mapValues { _ in "" }
        }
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
    private let directory: URL
    let sourceScope: ReviewSources.Scope

    init(root: URL, directory: URL = ReviewStore.directory, projectGrant: URL? = nil) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        sourceScope = .init(root: self.root, grant: projectGrant?.standardizedFileURL)
        let key = SHA256.hash(data: Data(self.root.path.utf8)).map { String(format: "%02x", $0) }.joined()
        self.directory = directory.appending(path: "Checkpoints/\(key)", directoryHint: .isDirectory)
    }

    func capture(_ drafts: [ReviewDraft], instructions: String? = nil) throws -> ReviewCheckpoint {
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
                id: UUID(), created: Date(), root: root.path, items: items, instructions: instructions, files: files))
        let data = try JSONEncoder().encode(checkpoint.snapshot)
        guard data.count <= Self.snapshotLimit else { throw CocoaError(.fileReadTooLarge) }
        try locked {
            try data.write(to: snapshotURL(checkpoint.id), options: .atomic)
        }
        return checkpoint
    }

    func history(onUnreadable: () -> Void = {}) throws -> [ReviewCheckpoint] {
        try readHistory(latestOnly: false, onUnreadable: onUnreadable)
    }

    /// The immutable snapshot's timestamp is independent of later decisions.
    /// On activation avoid loading all earlier document contents.
    func latest(onUnreadable: () -> Void = {}) throws -> ReviewCheckpoint? {
        try readHistory(latestOnly: true, onUnreadable: onUnreadable).first
    }

    private func readHistory(latestOnly: Bool, onUnreadable: () -> Void) throws -> [ReviewCheckpoint] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try locked {
            func timestamp(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
            }
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
            )
            .filter { $0.pathExtension == "json" }
            .sorted { timestamp($0) > timestamp($1) }
            var result: [ReviewCheckpoint] = []
            for url in urls {
                try Task.checkCancellation()
                do {
                    result.append(try load(url))
                    if latestOnly { return result }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Preserve damaged records for recovery. Never load a
                    // snapshot without its decisions if the state is corrupt.
                    onUnreadable()
                }
            }
            if !urls.isEmpty && result.isEmpty { throw CocoaError(.fileReadCorruptFile) }
            return result.sorted { $0.created > $1.created }
        }
    }

    func needsReview(_ checkpoint: ReviewCheckpoint) -> Bool {
        guard checkpoint.snapshot.root == root.path else { return false }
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

    private func load(_ url: URL) throws -> ReviewCheckpoint {
        let data = try ReaderFileData.read(url, maximumBytes: Self.snapshotLimit, requireSingleLink: true)
        let saved = try JSONDecoder().decode(ReviewCheckpoint.Snapshot.self, from: data)
        guard saved.root == root.path, snapshotURL(saved.id).lastPathComponent == url.lastPathComponent,
            Set(saved.items.map { $0.note.id }).count == saved.items.count,
            saved.items.allSatisfy({
                saved.files[$0.path] != nil && CheckpointFile.valid($0.path) && ReviewDraft.shareable($0.note)
            })
        else { throw CocoaError(.fileReadCorruptFile) }
        var checkpoint = ReviewCheckpoint(snapshot: saved)
        if let state = try state(saved.id) { checkpoint.state = state }
        if let tracked = try sources(saved.id) {
            try tracked.validate(for: checkpoint)
            checkpoint.sources = tracked
        }
        return checkpoint
    }

    private func requireCurrent(_ checkpoint: ReviewCheckpoint) throws {
        guard checkpoint.snapshot.root == root.path,
            FileManager.default.fileExists(atPath: snapshotURL(checkpoint.id).path),
            try state(checkpoint.id)?.revision == checkpoint.state.revision,
            try sources(checkpoint.id)?.revision == checkpoint.sources.revision
        else { throw CocoaError(.fileWriteFileExists) }
    }

    // An open follow-up can outlive a deletion or a decision in another
    // window, even if the underlying comments themselves haven't changed.
    func staleRequests(in checkpoint: ReviewCheckpoint) throws -> Set<UUID> {
        try locked { try requireCurrent(checkpoint) }
        return ReviewDraft.staleIDs(in: checkpoint.openDrafts())
    }

    // The full documents are immutable. Only write the small decision record
    // on a click and reject stale edits from another window.
    func save(_ checkpoint: inout ReviewCheckpoint, deciding row: ReviewEvidence? = nil) throws {
        var next = checkpoint.state
        if let row {
            // Reject a decision on an outdated preview, including a file
            // replaced or moved while the sheet was open.
            let path = row.previousPath ?? row.path
            guard checkpoint.snapshot.root == root.path, let file = checkpoint.snapshot.files[path],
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
        try locked {
            try Task.checkCancellation()
            try requireCurrent(checkpoint)
            next.revision = UUID()
            let data = try JSONEncoder().encode(next)
            guard data.count <= Self.stateLimit else { throw CocoaError(.fileReadTooLarge) }
            try data.write(to: stateURL(checkpoint.id), options: .atomic)
            checkpoint.state = next
        }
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
        try locked {
            try requireCurrent(checkpoint)
            let sources = sourceURL(checkpoint.id)
            if FileManager.default.fileExists(atPath: sources.path) { try FileManager.default.removeItem(at: sources) }
            let state = stateURL(checkpoint.id)
            if FileManager.default.fileExists(atPath: state.path) { try FileManager.default.removeItem(at: state) }
            try FileManager.default.removeItem(at: snapshotURL(checkpoint.id))
        }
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
        guard checkpoint.snapshot.root == root.path else { return [] }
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

    /// A separate versioned record survives writes by older readers.
    /// Both revisions participate in the same cross-window lock.
    func track(_ change: ReviewSources.Change, for id: UUID, in checkpoint: ReviewCheckpoint) throws {
        guard checkpoint.reviewRoot.path == root.path,
            let item = checkpoint.items.first(where: { $0.note.id == id })
        else { throw CocoaError(.fileReadNoPermission) }
        var tracked = checkpoint.sources
        try tracked.update(change, item: item, scope: sourceScope)
        try tracked.validate(for: checkpoint)
        let data = try JSONEncoder().encode(tracked)
        guard data.count <= Self.stateLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        try locked {
            try Task.checkCancellation()
            try requireCurrent(checkpoint)
            try data.write(to: sourceURL(checkpoint.id), options: .atomic)
        }
    }

    private func sourceURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".sources") }

    private func sources(_ id: UUID) throws -> ReviewSources? {
        do {
            let data = try ReaderFileData.read(sourceURL(id), maximumBytes: Self.stateLimit, requireSingleLink: true)
            return try JSONDecoder().decode(ReviewSources.self, from: data)
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func snapshotURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    private func stateURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".state") }

    private func state(_ id: UUID) throws -> ReviewCheckpoint.State? {
        let url = stateURL(id)
        do {
            let data = try ReaderFileData.read(url, maximumBytes: Self.stateLimit, requireSingleLink: true)
            return try JSONDecoder().decode(ReviewCheckpoint.State.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0, flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        return try action()
    }
}
