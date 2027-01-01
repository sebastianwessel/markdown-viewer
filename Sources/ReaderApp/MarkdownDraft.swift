import Darwin
import Foundation
import ReaderRendering

/// The last successfully loaded or saved version. The editor owns any unsaved text.
struct MarkdownDraft: Sendable {
    enum Failure: String, LocalizedError {
        case invalidFile, invalidEncoding, tooLarge, conflict

        var errorDescription: String? {
            localized(rawValue, table: "MarkdownDraft")
        }
    }

    private(set) var fileURL: URL?
    private(set) var text = ""
    private(set) var savedBytes: Data?
    private var lineEnding = "\n"
    private var hasBOM = false
    private static let bom: [UInt8] = [0xef, 0xbb, 0xbf]

    init() {}

    init(contentsOf url: URL) throws {
        try Self.validate(url)
        let data = try Self.read(url)
        hasBOM = data.starts(with: Self.bom)
        guard let source = String(bytes: data.dropFirst(hasBOM ? Self.bom.count : 0), encoding: .utf8) else {
            throw Failure.invalidEncoding
        }
        if let index = data.firstIndex(where: { $0 == 10 || $0 == 13 }), data[index] == 13 {
            lineEnding = data.dropFirst(index + 1).first == 10 ? "\r\n" : "\r"
        }
        text = Self.normalized(source)
        fileURL = url
        savedBytes = data
    }

    /// Match the reader's spelling of system directories without resolving
    /// user symlinks or changing the destination used for saving.
    func displays(_ documentURL: URL?) -> Bool {
        guard let fileURL, let documentURL else { return false }
        if fileURL == documentURL { return true }
        guard let path = try? ReaderFileData.physicalPath(fileURL) else { return false }
        return path == (try? ReaderFileData.physicalPath(documentURL))
    }

    static func key(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent()
        let sensitive = try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
        return sensitive?.volumeSupportsCaseSensitiveNames == false ? path.lowercased() : path
    }

    // Foundation's UTF-8 decoder consumes a leading BOM. Reader positions
    // are relative to that decoded string, while a draft retains the bytes.
    static func matches(_ bytes: Data?, source: String) -> Bool {
        guard let bytes else { return false }
        if bytes.count == source.utf8.count { return bytes.elementsEqual(source.utf8) }
        return bytes.starts(with: bom) && bytes.dropFirst(bom.count).elementsEqual(source.utf8)
    }

    private func sourcePrefix(_ source: String) -> Int {
        hasBOM && savedBytes?.count == source.utf8.count ? 1 : 0
    }

    // Only reuse a passage selected in the same version of the file.
    func selection(_ range: NSRange?, in source: String?) -> NSRange? {
        guard let source, let range, Self.matches(savedBytes, source: source),
            let selected = Range(range, in: source)
        else { return nil }
        let prefix = source[..<selected.lowerBound].dropFirst(sourcePrefix(source))
        return NSRange(
            location: Self.normalized(String(prefix)).utf16.count,
            length: Self.normalized(String(source[selected])).utf16.count)
    }

    func sourceSelection(_ range: NSRange, in source: String) -> NSRange? {
        guard Self.matches(savedBytes, source: source), let selected = Range(range, in: text) else {
            return nil
        }
        // CRLF and LF each form a single Character. Map both endpoints back to
        // the original UTF-16 offsets, including a possible byte-order mark.
        let body = source.dropFirst(sourcePrefix(source))
        let start = body.index(body.startIndex, offsetBy: text[..<selected.lowerBound].count)
        let end = body.index(start, offsetBy: text[selected].count)
        return NSRange(start..<end, in: source)
    }

    static func normalized(_ source: String) -> String {
        guard source.utf8.contains(13) else { return source }
        return source.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    }

    /// Return the exact version displaced by this write, including Save As.
    @discardableResult
    mutating func save(_ text: String, to url: URL, replacingExisting: Bool = false) throws -> Data? {
        try Self.validate(url)
        guard text.utf8.count <= ReaderFileData.markdownLimit else { throw Failure.tooLarge }
        let normalized = Self.normalized(text)
        let data: Data
        if let savedBytes, normalized.utf8.elementsEqual(self.text.utf8) {
            data = savedBytes
        } else {
            let encoded =
                lineEnding == "\n"
                ? normalized
                : normalized.replacingOccurrences(
                    of: "\n", with: lineEnding, options: .literal)
            var bytes = Data(hasBOM ? Self.bom : [])
            bytes.append(contentsOf: encoded.utf8)
            guard bytes.count <= ReaderFileData.markdownLimit else { throw Failure.tooLarge }
            data = bytes
        }
        let previous = try write(data, to: url, replacingExisting: replacingExisting)
        fileURL = url
        self.text = normalized
        savedBytes = data
        return previous
    }

    private static func validate(_ url: URL) throws {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
            url.query == nil, url.fragment == nil, !url.path.utf8.contains(0),
            !url.pathComponents.contains(".."), ReaderView.isMarkdownFile(url)
        else { throw Failure.invalidFile }
    }

    private static func read(_ url: URL) throws -> Data {
        do {
            return try ReaderFileData.read(url, maximumBytes: ReaderFileData.markdownLimit, requireSingleLink: true)
        } catch CocoaError.fileReadTooLarge {
            throw Failure.tooLarge
        }
    }

    private static func existingBytes(at url: URL) throws -> Data? {
        do {
            return try read(url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func write(_ data: Data, to url: URL, replacingExisting: Bool) throws -> Data? {
        // The Save As panel can authorize replacement of a different document only.
        // Pin that version before staging in case another writer gets there first.
        let expected: Data?
        if let fileURL,
            Self.key(fileURL) == Self.key(url)
        {
            expected = savedBytes
        } else {
            expected = replacingExisting ? try Self.existingBytes(at: url) : nil
        }
        let manager = FileManager.default
        let parent = url.deletingLastPathComponent()
        // The system replacement directory can touch a missing target or require
        // access above a selected folder. Stage privately beside the destination.
        func stage(in directory: URL) throws -> URL {
            let folder = directory.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
            try manager.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return folder
        }
        let folder: URL
        do {
            folder = try stage(in: parent)
        } catch CocoaError.fileWriteNoPermission {
            // A Save panel can grant access to the selected file alone.
            folder = try stage(in: manager.temporaryDirectory)
        }
        defer { try? manager.removeItem(at: folder) }
        let staged = folder.appendingPathComponent(url.lastPathComponent)
        try data.write(to: staged, options: .withoutOverwriting)

        func commit(_ target: URL) throws {
            // Check the original path even if coordination resolves a link or redirects a moved file.
            guard target.standardizedFileURL.path == url.standardizedFileURL.path,
                try Self.existingBytes(at: url) == expected
            else { throw Failure.conflict }
            try Task.checkCancellation()
            if expected != nil {
                _ = try manager.replaceItemAt(target, withItemAt: staged)
            } else {
                // A concurrently created file must survive even after the existence check.
                guard renamex_np(staged.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EEXIST { throw Failure.conflict }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        // Coordinate iCloud writes with other presenters. Local documents use
        // a staged atomic replacement even when the coordination daemon is unavailable.
        guard manager.isUbiquitousItem(at: url) || manager.isUbiquitousItem(at: parent) else {
            try commit(url)
            return expected
        }
        var coordinationError: NSError?
        var result: Result<Void, Error> = .failure(Failure.conflict)
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) {
            target in result = Result { try commit(target) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
        return expected
    }
}
