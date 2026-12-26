import CryptoKit
import Foundation

/// All ranges are UTF-16 offsets, as used by NSTextView. Markdown offsets and
/// display offsets are kept separately because markup disappears during rendering.
public struct PassageAnchor: Codable, Equatable, Sendable {
    public let quote: String
    public let sourceRange: NSRange?
    private let displayRange: NSRange
    private let digest: String
    private let before: String
    private let after: String
    private enum Match: String, Codable, Sendable { case unique, contextual, ambiguous }
    private var originalMatch: Match?  // Absent in legacy companions.

    public static let document = PassageAnchor()

    private init() {
        quote = ""
        before = ""
        after = ""
        digest = ""
        displayRange = NSRange(location: 0, length: 0)
        sourceRange = nil
        originalMatch = nil
    }

    public init?(text: String, selection: NSRange, sourceRange: NSRange?, digest: String) {
        let body = text as NSString
        guard selection.length > 0, selection.location >= 0, selection.location <= body.length,
            selection.length <= body.length - selection.location
        else { return nil }
        let start = selection.location
        let end = NSMaxRange(selection)
        let paragraph = body.paragraphRange(for: selection)
        // Capture immediate paragraph context. Include the adjacent paragraph
        // when a selection starts or ends exactly at a paragraph boundary.
        let left =
            start == paragraph.location && start > 0
            ? body.paragraphRange(for: NSRange(location: start - 1, length: 1)).location
            : paragraph.location
        let right =
            end == NSMaxRange(paragraph) && end < body.length
            ? NSMaxRange(body.paragraphRange(for: NSRange(location: end, length: 1)))
            : NSMaxRange(paragraph)
        quote = body.substring(with: selection)
        before = body.substring(with: NSRange(location: left, length: start - left))
        after = body.substring(with: NSRange(location: end, length: right - end))
        if body.uniqueRange(of: quote) != nil {
            originalMatch = .unique
        } else {
            let context = Self.context(before, quote, after)
            originalMatch = body.uniqueRange(of: context.text) == nil ? .ambiguous : .contextual
        }
        self.sourceRange = sourceRange
        self.displayRange = selection
        self.digest = digest
    }

    public static func fingerprint(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    mutating func prepareForImport() throws {
        func valid(_ range: NSRange) -> Bool {
            range.location >= 0 && range.length > 0 && range.location <= Int.max - range.length
        }
        guard valid(displayRange), displayRange.length == quote.utf16.count, sourceRange.map(valid) ?? true
        else { throw CocoaError(.fileReadCorruptFile) }
        // Companion files cannot vouch for which copy was originally selected.
        originalMatch = nil
    }

    public func resolve(in text: String, digest currentDigest: String) -> NSRange? {
        let body = text as NSString
        guard !quote.isEmpty else { return nil }
        if digest == currentDigest, displayRange.location >= 0, displayRange.length > 0,
            displayRange.location <= body.length, displayRange.length <= body.length - displayRange.location,
            body.substring(with: displayRange) == quote
        {
            return displayRange
        }

        // A single surviving occurrence is insufficient if the original
        // passage was repeated. Require distinctive context on both revisions.
        guard let originalMatch, originalMatch != .ambiguous else { return nil }
        if originalMatch == .unique, let range = body.uniqueRange(of: quote) {
            return range
        }
        let context = Self.context(before, quote, after)
        guard context.text != quote, let match = body.uniqueRange(of: context.text) else { return nil }
        return NSRange(location: match.location + context.offset, length: quote.utf16.count)
    }

    private static func context(_ before: String, _ quote: String, _ after: String) -> (text: String, offset: Int) {
        // A final newline or blank paragraph alone doesn't distinguish two copies.
        let left = before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : before
        let right = after.lastIndex(where: { !$0.isWhitespace }).map { String(after[...$0]) } ?? ""
        return (left + quote + right, left.utf16.count)
    }
}

extension NSString {
    /// Notes, review checkpoints and citations must all reject overlapping
    /// duplicates. Comparing the first and last literal matches catches them.
    package func uniqueRange(of phrase: String) -> NSRange? {
        let first = range(of: phrase, options: .literal)
        guard first.location != NSNotFound, first == range(of: phrase, options: [.literal, .backwards])
        else { return nil }
        return first
    }
}

public enum ReviewIntent: String, Codable, CaseIterable, Sendable {
    case note, question, change, preserve
}

/// Coordinates in the original UTF-16 Markdown, independent of the displayed text.
public struct ReviewSource: Codable, Equatable, Sendable {
    public let digest: String
    public let range: NSRange?
    public let side: String
    public let commit: String?
    public let path: String?
    public let heading: String?
    /// Two branches can share the same Previous commit. Keep the compared
    /// head locally so that requests for one branch stay out of the other.
    public let comparisonHead: String?

    public init(
        digest: String, range: NSRange?, side: String = "current", commit: String? = nil,
        path: String? = nil, heading: String? = nil, comparisonHead: String? = nil
    ) {
        self.digest = digest
        self.range = range
        self.side = side
        self.commit = commit
        self.path = path
        self.heading = heading
        self.comparisonHead = comparisonHead
    }
}

/// A choice in a draft, not proof that the replacement was saved. The
/// original Markdown range belongs only to the revision identified by digest.
public struct AcceptedSuggestion: Codable, Equatable, Sendable {
    public let before: String
    public let after: String
    public let adjusted: Bool
    public let digest: String
    public let range: NSRange

    public init(before: String, after: String, adjusted: Bool, digest: String, range: NSRange) {
        self.before = before
        self.after = after
        self.adjusted = adjusted
        self.digest = digest
        self.range = range
    }
}

public struct ReviewNote: Identifiable, Codable, Equatable, Sendable {
    /// Attribution on this Mac only. An absent value preserves the unknown
    /// origin of earlier records. A GitHub sender comes from the signed-in account.
    public enum Author: String, Codable, Sendable { case local, assistant, imported }

    public let id: UUID
    public var author: Author?
    public var anchor: PassageAnchor
    public var comment: String
    public var intent: ReviewIntent
    public var resolved: Bool
    public var source: ReviewSource?
    public var isDocument: Bool
    public var relatedID: UUID?
    public var topic: String?
    /// Local fingerprint of the saved source and the page that supports a deferred correction.
    public var evidenceID: String?
    public var acceptedSuggestion: AcceptedSuggestion? {
        didSet { additionalEdits = nil }
    }
    private var additionalEdits: [AcceptedSuggestion]?
    public var acceptedEdits: [AcceptedSuggestion] {
        get { acceptedSuggestion.map { [$0] + (additionalEdits ?? []) } ?? [] }
        set {
            acceptedSuggestion = newValue.first
            additionalEdits = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }

    public init(
        anchor: PassageAnchor, comment: String = "", intent: ReviewIntent = .note,
        resolved: Bool = false, source: ReviewSource? = nil, isDocument: Bool = false,
        relatedID: UUID? = nil, topic: String? = nil, acceptedSuggestion: AcceptedSuggestion? = nil
    ) {
        self.id = UUID()
        self.anchor = anchor
        self.comment = comment
        self.intent = intent
        self.resolved = resolved
        self.source = source
        self.isDocument = isDocument
        self.relatedID = relatedID
        self.topic = topic
        self.acceptedSuggestion = acceptedSuggestion
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        author = try fields.decodeIfPresent(Author.self, forKey: .author)
        anchor = try fields.decode(PassageAnchor.self, forKey: .anchor)
        comment = try fields.decode(String.self, forKey: .comment)
        intent = try fields.decodeIfPresent(ReviewIntent.self, forKey: .intent) ?? .note
        resolved = try fields.decodeIfPresent(Bool.self, forKey: .resolved) ?? false
        source = try fields.decodeIfPresent(ReviewSource.self, forKey: .source)
        isDocument = try fields.decodeIfPresent(Bool.self, forKey: .isDocument) ?? false
        relatedID = try fields.decodeIfPresent(UUID.self, forKey: .relatedID)
        topic = try fields.decodeIfPresent(String.self, forKey: .topic)
        evidenceID = try fields.decodeIfPresent(String.self, forKey: .evidenceID)
        acceptedSuggestion = try fields.decodeIfPresent(AcceptedSuggestion.self, forKey: .acceptedSuggestion)
        additionalEdits = try fields.decodeIfPresent([AcceptedSuggestion].self, forKey: .additionalEdits)
    }
}
