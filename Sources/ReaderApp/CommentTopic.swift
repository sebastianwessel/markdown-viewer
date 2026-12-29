import CryptoKit
import Foundation
import ReaderRendering

extension KnowledgeFix {
    var decisionID: String {
        var hash = SHA256()
        for item in [source, evidence] {
            hash.update(data: Data(item.url.path.utf8))
            hash.update(data: Data([0]))
            hash.update(data: Data(NSStringFromRange(item.range).utf8))
            hash.update(data: Data(SHA256.hash(data: item.bytes)))
        }
        hash.update(data: Data(replacement.utf8))
        return Data(hash.finalize()).base64EncodedString()
    }
}

func commentTopicString(_ key: String) -> String {
    localized(key, table: "CommentTopic")
}

extension CommentItem {
    /// Resolve the same subject for a single saved document as for a folder.
    /// No discovery, model request, or write is needed for an unnamed note.
    var topic: String {
        if let name = Self.topicName(note.topic) { return name }
        for text in [note.source?.heading, note.comment, note.anchor.quote] {
            guard let text, let first = text.split(whereSeparator: \.isNewline).first,
                let name = Self.topicName(String(first))
            else { continue }
            return name
        }
        return localized("reference", table: "CommentCollection")
    }

    static func topicName(_ text: String?) -> String? {
        guard let text else { return nil }
        let name = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name.isEmpty ? nil : name
    }
}

extension CommentCollection {
    static func setTopic(_ name: String?, for items: [CommentItem]) throws {
        let selection = Dictionary(grouping: items, by: \.url).mapValues { $0.map(\.note) }
        try ReviewStore.setTopic(CommentItem.topicName(name), for: selection)
    }

    /// One draft can contain several approved replacements. Keep their exact
    /// ranges, never the unchanged text between them. A whole-file question
    /// can own a replacement only if it is the sole applicable comment.
    static func recordApprovals(
        _ edit: AssistantFileEdit, in original: String, at url: URL, selected: [CommentItem], topic: String?
    ) throws {
        let digest = PassageAnchor.fingerprint(original)
        let candidates = selected.filter { item in
            let note = item.note
            return item.url == url && !item.isReference && !note.resolved
                && (note.author == .local || note.author == .assistant)
                && note.source?.side == "current" && note.source?.digest == digest
        }
        var matches: [UUID: [AcceptedSuggestion]] = [:]
        for (evidence, after) in edit.passages {
            let range = evidence.sourceRange
            guard !after.isEmpty, !after.utf8.elementsEqual(evidence.quote.utf8),
                (original as NSString).uniqueRange(of: evidence.quote) == range
            else { continue }
            let owners = candidates.filter { item in
                if item.note.isDocument { return true }
                guard let anchor = item.note.source?.range, Range(anchor, in: original) != nil else { return false }
                return NSIntersectionRange(anchor, range).length > 0
            }
            guard owners.count == 1, let owner = owners.first else { continue }
            matches[owner.note.id, default: []].append(
                AcceptedSuggestion(before: evidence.quote, after: after, adjusted: false, digest: digest, range: range))
        }
        guard !matches.isEmpty else { return }
        try ReviewStore(pinnedDocument: url).update { notes in
            guard ReviewStore.isPinned(url), ReaderFileData.matchesSingleLink(url, bytes: Data(original.utf8)) else {
                throw CocoaError(.fileReadUnknown)
            }
            for item in candidates {
                guard let index = notes.firstIndex(of: item.note) else { throw CocoaError(.fileWriteFileExists) }
                guard let approved = matches[item.note.id] else { continue }
                if let topic { notes[index].topic = topic }
                let remaining = item.note.acceptedEdits.filter { old in
                    !approved.contains { NSIntersectionRange($0.range, old.range).length > 0 }
                }
                notes[index].acceptedEdits = remaining + approved
            }
        }
    }

    /// Keep a private suggestion attached to the original Markdown. Reusing an
    /// unchanged deferred note avoids duplicates when the reader accepts later.
    @discardableResult
    static func saveSuggestion(
        _ change: PassageChange, topic: String, accepted: AcceptedSuggestion? = nil
    ) throws -> CommentItem {
        let source = change.source
        guard ReviewStore.isPinned(source.url), !source.quote.isEmpty,
            let original = String(data: source.bytes, encoding: .utf8),
            let range = Range(source.range, in: original),
            original[range].utf8.elementsEqual(source.quote.utf8),
            !change.replacement.utf8.elementsEqual(source.quote.utf8),
            !change.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        let digest = PassageAnchor.fingerprint(original)
        guard
            let anchor = PassageAnchor(
                text: original, selection: source.range, sourceRange: source.range, digest: digest)
        else { throw CocoaError(.fileReadCorruptFile) }
        let location = ReviewSource(digest: digest, range: source.range, heading: source.heading)
        var note = ReviewNote(
            anchor: anchor, comment: change.replacement, source: location, topic: CommentItem.topicName(topic))
        note.author = .assistant
        note.evidenceID = change.fix?.decisionID
        if let accepted {
            try validate(accepted, for: note)
            note.acceptedSuggestion = accepted
        }
        try ReviewStore(pinnedDocument: source.url).update { notes in
            guard ReviewStore.isPinned(source.url), source.current else { throw CocoaError(.fileReadUnknown) }
            let matches = notes.indices.filter { index in
                let other = notes[index]
                return !other.resolved && other.author == .assistant && other.intent == .note
                    && other.source == location && other.topic == note.topic
                    && other.comment.utf8.elementsEqual(note.comment.utf8)
                    && other.anchor.quote.utf8.elementsEqual(source.quote.utf8)
            }
            guard matches.count <= 1 else { throw CocoaError(.fileWriteFileExists) }
            if let index = matches.first {
                if let id = note.evidenceID { notes[index].evidenceID = id }
                if let accepted { notes[index].acceptedSuggestion = accepted }
                note = notes[index]
            } else {
                notes.append(note)
            }
        }
        return CommentItem(url: source.url, note: note, path: source.url.lastPathComponent)
    }

    private static func validate(_ suggestion: AcceptedSuggestion, for note: ReviewNote) throws {
        guard !note.resolved, let source = note.source, source.side == "current",
            source.digest == suggestion.digest, source.range == suggestion.range,
            suggestion.range.location >= 0, suggestion.range.length > 0,
            suggestion.range.location <= Int.max - suggestion.range.length,
            suggestion.range.length == suggestion.before.utf16.count,
            !suggestion.before.utf8.elementsEqual(suggestion.after.utf8),
            suggestion.before.utf8.elementsEqual(note.anchor.quote.utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
    }
}

@MainActor
extension ReaderWindow {
    @discardableResult
    func saveSuggestionForLater(_ change: PassageChange, topic: String) throws -> CommentItem {
        guard documentURL == change.source.url, writer == nil, !reviewDestination.isReview,
            reviewDestination != .history
        else { throw CocoaError(.fileReadNoPermission) }
        let item = try CommentCollection.saveSuggestion(change, topic: topic)
        review?.reload()
        return item
    }
}
