import CryptoKit
import Darwin
import Foundation
import ReaderRendering

enum ReviewStatus: String, Sendable {
    case changed, unchanged, removed, uncertain, missing, other
}

struct ReviewEvidence: Identifiable, Sendable {
    let id: UUID
    let item: ReviewItem?
    let path: String
    let previousPath: String?
    let status: ReviewStatus
    let line: Int?
    let before: String
    let after: String
    let original: String?
    let current: String?

    /// Scope a human decision to exactly the evidence shown, even if the
    /// request ID survives a later revision. Preserve byte-level differences.
    var fingerprint: String {
        Self.key([
            path, previousPath ?? "", status.rawValue, before, after,
            status == .uncertain ? current ?? "" : "",
        ])
    }

    func matches(_ text: String?) -> Bool {
        guard let text, let current else { return text == nil && current == nil }
        return text.utf8.elementsEqual(current.utf8)
    }

    static func key(_ parts: [String]) -> String {
        PassageAnchor.fingerprint(parts.map { "\($0.utf8.count):\($0)" }.joined())
    }
}

/// A bookmark is only a rename hint. Never search the folder for similar
/// content or follow a reference outside the user's original review root.
struct CheckpointFile: Codable, Sendable {
    let text: String?
    private let bookmark: Data?

    static func valid(_ path: String) -> Bool {
        !path.utf8.contains(0)
            && path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func path(of url: URL, in root: URL) -> String? {
        guard url.isFileURL, root.isFileURL, url.pathComponents.starts(with: root.pathComponents) else { return nil }
        let path = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
        return valid(path) ? path : nil
    }

    static func read(_ path: String, in root: URL, captureBookmark: Bool = true) throws -> Self {
        guard valid(path), root.resolvingSymlinksInPath().path == root.path else {
            throw CocoaError(.fileReadNoPermission)
        }
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directory >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(directory) }
        let url = root.appendingPathComponent(path, isDirectory: false)
        let fd = openat(directory, path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return Self(text: nil, bookmark: nil) }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let data = try handle.readToEnd() ?? Data()
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let bookmark =
            captureBookmark ? try? url.bookmarkData(options: [.minimalBookmark, .withoutImplicitSecurityScope]) : nil
        return Self(text: text, bookmark: bookmark)
    }

    func current(path: String, root: URL) throws -> (String, String?) {
        if let source = try Self.read(path, in: root, captureBookmark: false).text { return (path, source) }
        var stale = false
        guard let bookmark,
            let moved = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale),
            let destination = Self.path(of: moved.standardizedFileURL, in: root),
            destination != path
        else { return (path, nil) }
        return (destination, try Self.read(destination, in: root, captureBookmark: false).text)
    }

    func range(for draft: ReviewDraft) -> NSRange? {
        guard let text, let source = draft.source, let info = draft.note.source,
            PassageAnchor.fingerprint(source) == info.digest,
            let range = info.range, range.length > 0, Range(range, in: source) != nil
        else { return nil }
        if source.utf8.elementsEqual(text.utf8) { return range }
        // Earlier Git notes can only claim a location at handoff when the
        // complete raw passage and its line context survive uniquely.
        let original = source as NSString
        let span = original.lineRange(for: range)
        let context = original.substring(with: span)
        guard original.unique(context) == span, let location = (text as NSString).unique(context),
            (text as NSString).lineRange(for: location) == location
        else { return nil }
        return NSRange(location: location.location + range.location - span.location, length: range.length)
    }
}

extension NSString {
    fileprivate func unique(_ passage: String) -> NSRange? {
        let first = range(of: passage, options: .literal)
        guard first.location != NSNotFound, first == range(of: passage, options: [.backwards, .literal]) else {
            return nil
        }
        return first
    }
}

/// Classify raw Markdown lines, never the meaning or author of an edit.
/// One comparison per file supplies both requested and additional edits.
final class CheckpointComparison {
    private let original: String?
    private let current: String?
    private let path: String
    private let previousPath: String?
    private let unavailable: Bool
    private let edits: [SnapshotEdit]
    private var covered = IndexSet()

    var hasChanges: Bool {
        unavailable || previousPath != nil || (original == nil) != (current == nil) || !edits.isEmpty
    }

    init(file: CheckpointFile, path: String, root: URL) {
        let result = try? file.current(path: path, root: root)
        unavailable = result == nil
        self.path = result?.0 ?? path
        previousPath = self.path == path ? nil : path
        original = file.text
        current = result?.1
        if let current, !current.utf8.elementsEqual((original ?? "").utf8) {
            edits = SnapshotEdit.markdown(before: original ?? "", current: current)
        } else {
            edits = []
        }
    }

    func verify(_ item: ReviewItem) -> ReviewEvidence {
        func row(_ status: ReviewStatus, _ before: String? = nil, _ after: String = "") -> ReviewEvidence {
            ReviewEvidence(
                id: item.note.id, item: item, path: path, previousPath: previousPath, status: status,
                line: nil, before: before ?? item.note.anchor.quote, after: after,
                original: original, current: current)
        }
        guard !unavailable else { return row(.uncertain) }
        guard let current else { return row(.missing) }
        guard let original else { return row(.uncertain) }
        if item.note.isDocument {
            // A broad question or request is no evidence about the scope
            // of any individual edit. Keep the edits independently visible.
            return row(edits.isEmpty ? .unchanged : .changed, original, current)
        }
        guard let selection = item.range, selection.length > 0, Range(selection, in: original) != nil else {
            return row(.uncertain)
        }
        let old = original as NSString
        let span = old.lineRange(for: selection)
        let before = old.substring(with: span)
        if edits.isEmpty { return row(.unchanged, before, before) }
        let new = current as NSString
        guard old.unique(before) == span else { return row(.uncertain, before) }
        let hits = edits.indices.filter { index in
            let change = edits[index].before
            if change.length == 0 { return span.location < change.location && change.location < span.upperBound }
            return NSIntersectionRange(change, span).length > 0
        }
        guard let first = hits.first, let last = hits.last else {
            guard new.unique(before) != nil else { return row(.uncertain, before) }
            return row(.unchanged, before, before)
        }
        // An intact line that moved or was duplicated is not a deletion.
        let match = new.range(of: before, options: .literal)
        if match.location != NSNotFound, new.lineRange(for: match) == match { return row(.uncertain, before) }
        // Preserve unchanged lines within a multi-line selection. The first
        // and last edits bound its corresponding range in the new Markdown.
        let left = edits[first]
        let right = edits[last]
        let start = left.current.location - max(0, left.before.location - span.location)
        let end = right.current.upperBound + max(0, span.upperBound - right.before.upperBound)
        guard start >= 0, end >= start, end <= new.length else { return row(.uncertain, before) }
        let replacement = new.substring(with: NSRange(start..<end))
        for index in hits {
            let edit = edits[index]
            // An edit extending beyond the requested lines may also include
            // unrequested changes. Keep it in the additional list for review.
            if NSLocationInRange(edit.before.location, span) && edit.before.upperBound <= span.upperBound {
                covered.insert(index)
            }
        }
        return row(replacement.isEmpty ? .removed : .changed, before, replacement)
    }

    func otherChanges() -> [ReviewEvidence] {
        let old = (original ?? "") as NSString
        let new = (current ?? "") as NSString
        return edits.indices.filter { !covered.contains($0) }.map { index in
            let edit = edits[index]
            let before = old.substring(with: edit.before)
            let after = new.substring(with: edit.current)
            // A changed excerpt requires a fresh decision even at the same offset.
            let key = ReviewEvidence.key([path, String(edit.before.location), before, after])
            let digest = SHA256.hash(data: Data(key.utf8))
            let id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            return ReviewEvidence(
                id: id, item: nil, path: path, previousPath: previousPath, status: .other,
                line: edit.sourceLine, before: before, after: after,
                original: original, current: current)
        }
    }
}
