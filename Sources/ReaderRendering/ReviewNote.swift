import CryptoKit
import Darwin
import Foundation

/// All ranges are UTF-16 offsets, as used by NSTextView. Markdown offsets and
/// display offsets are kept separately because markup disappears during rendering.
public struct PassageAnchor: Codable, Equatable {
    public let quote: String
    public let sourceRange: NSRange?
    private let displayRange: NSRange
    private let digest: String
    private let before: String
    private let after: String

    public init?(text: String, selection: NSRange, sourceRange: NSRange?, digest: String) {
        let body = text as NSString
        guard selection.length > 0, selection.location >= 0, selection.location <= body.length,
              selection.length <= body.length - selection.location else { return nil }
        let start = selection.location
        let end = NSMaxRange(selection)
        let paragraph = body.paragraphRange(for: selection)
        // Capture immediate paragraph context. Include the adjacent paragraph
        // when a selection starts or ends exactly at a paragraph boundary.
        let left = start == paragraph.location && start > 0
            ? body.paragraphRange(for: NSRange(location: start - 1, length: 1)).location
            : paragraph.location
        let right = end == NSMaxRange(paragraph) && end < body.length
            ? NSMaxRange(body.paragraphRange(for: NSRange(location: end, length: 1)))
            : NSMaxRange(paragraph)
        quote = body.substring(with: selection)
        before = body.substring(with: NSRange(location: left, length: start - left))
        after = body.substring(with: NSRange(location: end, length: right - end))
        self.sourceRange = sourceRange
        self.displayRange = selection
        self.digest = digest
    }

    public static func fingerprint(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    public func resolve(in text: String, digest currentDigest: String) -> NSRange? {
        let body = text as NSString
        guard !quote.isEmpty else { return nil }
        if digest == currentDigest, displayRange.location >= 0, displayRange.length > 0,
           displayRange.location <= body.length, displayRange.length <= body.length - displayRange.location,
           body.substring(with: displayRange) == quote {
            return displayRange
        }

        var cursor = 0
        var count = 0
        var lastMatch: NSRange?
        var bestScore = 0
        var bestMatch: NSRange?
        let prefixLength = before.utf16.count
        let suffixLength = after.utf16.count
        let hasLeftContext = !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasRightContext = !after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        while cursor < body.length {
            let range = body.range(of: quote, options: .literal,
                                   range: NSRange(location: cursor, length: body.length - cursor))
            guard range.location != NSNotFound else { break }
            count += 1
            lastMatch = range
            let hasPrefix = hasLeftContext
                && prefixLength <= range.location
                && body.substring(with: NSRange(location: range.location - prefixLength, length: prefixLength)) == before
            let end = NSMaxRange(range)
            let hasSuffix = hasRightContext
                && suffixLength <= body.length - end
                && body.substring(with: NSRange(location: end, length: suffixLength)) == after
            let score = (hasPrefix ? 1 : 0) + (hasSuffix ? 1 : 0)
            if score > bestScore {
                bestScore = score
                bestMatch = range
            } else if score == bestScore {
                bestMatch = nil
            }
            cursor = range.location + 1
        }
        return count == 1 ? lastMatch : bestMatch
    }
}

public struct ReviewNote: Identifiable, Codable, Equatable {
    public let id: UUID
    public var anchor: PassageAnchor
    public var comment: String

    public init(anchor: PassageAnchor, comment: String = "") {
        self.id = UUID()
        self.anchor = anchor
        self.comment = comment
    }
}

/// Read the latest companion file for each mutation, including concurrent edits
/// from another coordinated reader. A failed write never modifies the Markdown.
public struct ReviewStore {
    public let url: URL

    public init(document: URL) {
        url = document.appendingPathExtension("review.json")
    }

    public func load() throws -> [ReviewNote] {
        do {
            return try JSONDecoder().decode([ReviewNote].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    @discardableResult
    public func update(_ change: (inout [ReviewNote]) -> Void) throws -> [ReviewNote] {
        // Atomic replacement changes the sidecar inode. Lock the containing
        // directory so competing reader instances use the same persistent inode.
        let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        while flock(directory, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var notes = try load()
        change(&notes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(notes).write(to: url, options: .atomic)
        return notes
    }
}
