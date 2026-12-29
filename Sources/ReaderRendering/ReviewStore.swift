import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Private comments are shared by the reader's windows for this process only.
/// The app never writes them to the project or to the previous notes directory.
public struct ReviewStore: Sendable {
    fileprivate struct Record: Decodable, Sendable {
        let path: String
        let notes: [ReviewNote]
    }

    /// Atomic saves replace the file inode. Bind the session to its containing
    /// directory instead, so a different checkout cannot inherit these notes.
    fileprivate struct Key: Hashable, Sendable {
        let url: URL
        let folder: ReaderDirectoryIdentity?

        static func folder(containing document: URL) -> ReaderDirectoryIdentity? {
            var parent = document.deletingLastPathComponent()
            // A historical comparison can refer to a removed directory.
            var info = stat()
            while lstat(parent.path, &info) == -1, errno == ENOENT, parent.pathComponents.count > 1 {
                parent.deleteLastPathComponent()
            }
            return ReaderDirectoryIdentity.forDocumentParent(parent)
        }
    }

    final class Session: Sendable {
        static let current = Session()
        // Serialize read-modify-write operations separately from snapshot reads.
        // A file move can consult the current collection before it commits.
        fileprivate let writer = NSLock()
        fileprivate let records = Mutex<[Key: Record]>([:])
    }

    private let session: Session

    public static let directory: URL = {
        // App integration tests instantiate the same controllers as the reader.
        // Keep their notes out of the signed-in user's review collection.
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appending(
            path: "dev.sebastianwessel.MarkdownViewer/Reviews",
            directoryHint: .isDirectory)
    }()

    /// Stable, path-derived identity. Only explicit import reads this legacy URL.
    public var url: URL { key.url }
    private let key: Key
    public let companionURL: URL
    private let document: URL

    public init(document: URL) {
        self.init(document: document, directory: Self.directory)
    }

    init(document: URL, directory: URL, session: Session = .current) {
        self.init(
            pinnedDocument: document.standardizedFileURL.resolvingSymlinksInPath(),
            directory: directory, session: session)
    }

    /// Reader navigation has already resolved explicit aliases. A path in a
    /// committed tree may now be a symlink to a different person's document.
    package init(pinnedDocument: URL, directory: URL = Self.directory) {
        self.init(pinnedDocument: pinnedDocument, directory: directory, session: .current)
    }

    private init(pinnedDocument: URL, directory: URL, session: Session) {
        self.session = session
        self.document = pinnedDocument
        companionURL = self.document.appendingPathExtension("review.json")
        key = Key(
            url: Self.recordURL(path: pinnedDocument.path, directory: directory),
            folder: Key.folder(containing: pinnedDocument))
    }

    private static func recordURL(path: String, directory: URL) -> URL {
        let key = SHA256.hash(data: Data(path.utf8)).hex
        return directory.appendingPathComponent(key + ".json", isDirectory: false)
    }

    public static func documents(in root: URL) throws -> [URL] {
        try documents(in: root, directory: directory)
    }

    /// A removed document can still own private comments. URL resolution
    /// alone can miss a newly linked ancestor when the leaf is missing.
    /// Walk up through missing components to verify the nearest existing
    /// ancestor. lstat also catches a dangling final link.
    package static func isPinned(_ url: URL) -> Bool {
        guard url.isFileURL, url.standardizedFileURL.path == url.path else { return false }
        var candidate = url
        var info = stat()
        while lstat(candidate.path, &info) == -1 {
            guard errno == ENOENT, candidate.pathComponents.count > 1 else { return false }
            candidate.deleteLastPathComponent()
        }
        return info.st_mode & S_IFMT != S_IFLNK && candidate.resolvingSymlinksInPath().path == candidate.path
    }

    static func documents(in root: URL, directory: URL) throws -> [URL] {
        var results: [URL] = []
        try forEachDocument(in: root, directory: directory) { url, _ in results.append(url) }
        return results.sorted { $0.path < $1.path }
    }

    /// Take one consistent snapshot before calling into collection or UI code.
    package static func forEachDocument(
        in root: URL, directory: URL = Self.directory, _ visit: (URL, [ReviewNote]) -> Void
    ) throws {
        let folder = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let snapshot = Session.current.records.withLock { $0 }
        for (key, record) in snapshot {
            try Task.checkCancellation()
            guard key.url.deletingLastPathComponent().path == directory.path else { continue }
            let candidate = URL(fileURLWithPath: record.path, isDirectory: false)
            guard candidate.pathComponents.starts(with: folder), candidate.pathComponents.count > folder.count,
                candidate.path == record.path, isPinned(candidate),
                let folder = key.folder, Key.folder(containing: candidate) == folder
            else { continue }
            visit(candidate, record.notes)
        }
    }

    private func validateFolder() throws {
        guard let folder = key.folder, Key.folder(containing: document) == folder else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    public func load() throws -> [ReviewNote] {
        try validateFolder()
        guard let record = session.records.withLock({ $0[key] }) else { return [] }
        guard record.path == document.path else { throw CocoaError(.fileReadCorruptFile) }
        return record.notes
    }

    /// Older releases stored this document's private comments in Application
    /// Support. Import only on request, leaving that original untouched.
    @discardableResult
    package func importEarlierNotes() throws -> [ReviewNote] {
        let data = try ReaderFileData.read(url, maximumBytes: 64 * 1024 * 1024, requireSingleLink: true)
        let record = try JSONDecoder().decode(Record.self, from: data)
        guard record.path == document.path, Set(record.notes.map(\.id)).count == record.notes.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try update { notes in
            let known = Set(notes.map(\.id))
            notes.append(contentsOf: record.notes.filter { !known.contains($0.id) })
        }
    }

    /// Only an explicit import reads the neighboring file. A companion may be
    /// part of an untrusted checkout. Never import request or revision metadata.
    @discardableResult
    public func importCompanion() throws -> [ReviewNote] {
        let data = try ReaderFileData.read(
            companionURL, maximumBytes: ReaderFileData.markdownLimit, requireSingleLink: true)
        let imported = try JSONDecoder().decode([ReviewNote].self, from: data)
        guard Set(imported.map(\.id)).count == imported.count else { throw CocoaError(.fileReadCorruptFile) }
        return try update { notes in
            var known = Set(notes.map(\.id))
            for var note in imported where known.insert(note.id).inserted {
                try note.anchor.prepareForImport()
                note.author = .imported
                note.intent = .note
                note.source = nil
                note.resolved = false
                note.isDocument = false
                note.relatedID = nil
                note.topic = nil
                note.evidenceID = nil
                note.acceptedSuggestion = nil
                notes.append(note)
            }
        }
    }

    /// Run conflict checks against the latest notes under the same lock as
    /// the write. A throwing change leaves the previous record intact.
    @discardableResult
    public func update(_ change: (inout [ReviewNote]) throws -> Void) throws -> [ReviewNote] {
        try session.writer.withLock {
            var notes = try load()
            try change(&notes)
            try validateFolder()
            guard Set(notes.map(\.id)).count == notes.count else { throw CocoaError(.fileWriteUnknown) }
            session.records.withLock { records in
                records[key] = notes.isEmpty ? nil : Record(path: document.path, notes: notes)
            }
            return notes
        }
    }

    /// Publish all topic edits together after every selected note still matches.
    package static func setTopic(_ topic: String?, for selected: [URL: [ReviewNote]]) throws {
        guard !selected.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try Session.current.writer.withLock {
            var pending: [Key: Record] = [:]
            for (document, expected) in selected {
                guard isPinned(document) else { throw CocoaError(.fileReadNoPermission) }
                let store = ReviewStore(pinnedDocument: document)
                var notes = try store.load()
                let positions = Dictionary(uniqueKeysWithValues: notes.indices.map { (notes[$0].id, $0) })
                for original in expected {
                    guard let index = positions[original.id], notes[index] == original else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    notes[index].topic = topic
                }
                pending[store.key] = Record(path: document.path, notes: notes)
            }
            Session.current.records.withLock { $0.merge(pending) { _, next in next } }
        }
    }

    package enum MoveFailure: Error { case occupied }

    /// Only working-copy comments follow a successful rename. Historical
    /// anchors continue to use their original revision path.
    package func moveDocument(to target: URL, move: () throws -> Void) throws {
        let next = ReviewStore(
            pinnedDocument: target, directory: url.deletingLastPathComponent(), session: session)
        try session.writer.withLock {
            guard try next.load().isEmpty else { throw MoveFailure.occupied }
            var local: [ReviewNote] = []
            var historical: [ReviewNote] = []
            for var note in try load() {
                if let source = note.source {
                    guard source.side == "current", source.commit == nil, source.comparisonHead == nil else {
                        historical.append(note)
                        continue
                    }
                    // A working-tree comparison records the repository-relative
                    // path, while a note made in Read has no path to change.
                    if let path = source.path {
                        let prefix = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
                        note.source = ReviewSource(
                            digest: source.digest, range: source.range, path: prefix + target.lastPathComponent,
                            heading: source.heading)
                    }
                }
                local.append(note)
            }
            try move()
            guard !local.isEmpty else { return }
            session.records.withLock { records in
                records[key] = historical.isEmpty ? nil : Record(path: document.path, notes: historical)
                records[next.key] = Record(path: target.path, notes: local)
            }
        }
    }
}
