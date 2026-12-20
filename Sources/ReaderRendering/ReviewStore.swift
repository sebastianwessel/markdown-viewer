import CryptoKit
import Darwin
import Foundation

/// One atomic record per canonical document. Its path doubles as the folder
/// index entry, so a save cannot commit notes without updating the index.
public struct ReviewStore: Sendable {
    private struct Record: Codable {
        let path: String
        let notes: [ReviewNote]
    }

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

    public let url: URL
    public let companionURL: URL
    private let document: URL

    public init(document: URL) {
        self.init(document: document, directory: Self.directory)
    }

    init(document: URL, directory: URL) {
        self.init(pinnedDocument: document.standardizedFileURL.resolvingSymlinksInPath(), directory: directory)
    }

    /// Reader navigation has already resolved explicit aliases. A path in a
    /// committed tree may now be a symlink to a different person's document.
    package init(pinnedDocument: URL, directory: URL = Self.directory) {
        self.document = pinnedDocument
        companionURL = self.document.appendingPathExtension("review.json")
        url = Self.recordURL(path: self.document.path, directory: directory)
    }

    private static func recordURL(path: String, directory: URL) -> URL {
        let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key + ".json", isDirectory: false)
    }

    public static func documents(in root: URL) throws -> [URL] {
        try documents(in: root, directory: directory)
    }

    static func documents(in root: URL, directory: URL) throws -> [URL] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        let folder = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        var results: [URL] = []
        for file in files where file.pathExtension == "json" {
            try Task.checkCancellation()
            // Discovery is best effort. One damaged or concurrently removed
            // record must not block other files. Direct loads still report damage.
            guard let record = try? read(file), !record.notes.isEmpty else { continue }
            let candidate = URL(fileURLWithPath: record.path, isDirectory: false)
            guard candidate.pathComponents.starts(with: folder), candidate.pathComponents.count > folder.count,
                candidate.standardizedFileURL.resolvingSymlinksInPath().path == record.path
            else { continue }
            results.append(candidate)
        }
        return results.sorted { $0.path < $1.path }
    }

    private static func read(_ file: URL) throws -> Record? {
        do {
            let data = try ReaderFileData.read(file, maximumBytes: recordLimit, requireSingleLink: true)
            let record = try JSONDecoder().decode(Record.self, from: data)
            guard
                recordURL(path: record.path, directory: file.deletingLastPathComponent()).lastPathComponent
                    == file.lastPathComponent,
                Set(record.notes.map(\.id)).count == record.notes.count
            else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return record
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public func load() throws -> [ReviewNote] {
        guard let record = try Self.read(url) else { return [] }
        guard record.path == document.path else { throw CocoaError(.fileReadCorruptFile) }
        return record.notes
    }

    private static let recordLimit = 64 * 1024 * 1024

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
                note.intent = .note
                note.source = nil
                note.resolved = false
                note.isDocument = false
                note.relatedID = nil
                notes.append(note)
            }
        }
    }

    /// Run conflict checks against the latest notes under the same lock as
    /// the write. A throwing change leaves the previous record intact.
    @discardableResult
    public func update(_ change: (inout [ReviewNote]) throws -> Void) throws -> [ReviewNote] {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        // Atomic replacement changes the inode of the record, so coordinate on its parent.
        let fd = open(folder.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Self.ioError() }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0 else { throw Self.ioError() }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw Self.ioError()
        }
        var notes = try load()
        try change(&notes)
        guard Set(notes.map(\.id)).count == notes.count else { throw CocoaError(.fileWriteUnknown) }
        if notes.isEmpty {
            if unlink(url.path) != 0, errno != ENOENT { throw Self.ioError() }
        } else {
            let record = Record(path: document.path, notes: notes)
            let data = try JSONEncoder().encode(record)
            guard data.count <= Self.recordLimit else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        }
        return notes
    }

    private static func ioError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
