import Foundation
import ReaderRendering

func gitHubReviewString(_ key: String) -> String {
    localized(key, table: "GitHubReview")
}

/// Keep line numbers in document order within a right-to-left label.
/// This is only for display. GitHub receives the original numeric fields.
func reviewLineNumbers(from start: Int?, to end: Int) -> String {
    guard let start, start < end else { return String(end) }
    return "\u{2066}\(start)–\(end)\u{2069}"
}

struct GitHubReviewPreview {
    struct File: Decodable {
        enum CodingKeys: String, CodingKey {
            case filename, patch
            case previousFilename = "previous_filename"
        }
        let filename: String
        let previousFilename: String?
        let patch: String?
    }

    // GitHub saves a pending review when the event is omitted.
    struct Payload: Encodable {
        struct Comment: Encodable {
            enum CodingKeys: String, CodingKey {
                case path, body, side, line
                case startLine = "start_line"
                case startSide = "start_side"
            }
            let path: String
            var body: String
            let side: String
            let line: Int
            let startLine: Int?
            let startSide: String?

            var location: String {
                let revision = gitHubReviewString(side == "LEFT" ? "Previous" : "Current")
                let lines = reviewLineNumbers(from: startLine, to: line)
                return "\u{2068}\(path)\u{2069} · \(revision) · \(lines)"
            }
        }
        enum CodingKeys: String, CodingKey {
            case comments, body, event
            case commitID = "commit_id"
        }
        enum Event: String, Encodable { case comment = "COMMENT" }
        let event: Event?
        let commitID: String
        let comments: [Comment]
        let body: String?

        var text: String {
            var blocks = comments.map { $0.location + "\n" + $0.body }
            if let body { blocks.insert(gitHubReviewString("Review summary") + "\n" + body, at: 0) }
            return blocks.joined(separator: "\n\n")
        }
    }

    let head: String
    private(set) var comments: [Payload.Comment] = []
    private(set) var unmatched: [String] = []
    private var matchedDrafts: [ReviewDraft] = []
    private var summaryDrafts: [ReviewDraft] = []

    func selectedDrafts(includeSummary: Bool) -> [ReviewDraft] {
        includeSummary ? matchedDrafts + summaryDrafts : matchedDrafts
    }

    init(
        root: URL, drafts: [ReviewDraft], files: [File], head: String, mergeBase: String?, verbatim: Bool = false,
        readBlob: (String, String) -> Data?
    ) {
        self.head = head
        var fingerprints: [Data: String] = [:]
        // Git paths are byte sequences. Swift String equality would collapse distinct
        // filenames that use different Unicode normalization forms.
        let byPath = Dictionary(grouping: files, by: { Data($0.filename.utf8) })
        for draft in drafts where ReviewDraft.shareable(draft.note) {
            let note = draft.note
            guard let path = CheckpointFile.path(of: draft.url.standardizedFileURL, in: root) else { continue }
            let body: String
            if verbatim {
                body = note.comment
            } else {
                switch note.intent {
                case .note: continue
                case .change:
                    let separator = note.comment.hasPrefix("```") ? "\n\n" : " — "
                    body = gitHubReviewString("Suggested change") + separator + note.comment
                case .question: body = gitHubReviewString("Question") + " — " + note.comment
                case .preserve: body = gitHubReviewString("Keep") + " — " + note.comment
                }
            }

            func location() -> Payload.Comment? {
                guard let anchor = note.source, let range = anchor.range, let text = draft.source,
                    anchor.side == "previous" || anchor.side == "current"
                else { return nil }
                let previous = anchor.side == "previous"
                guard let commit = previous ? mergeBase : head,
                    anchor.comparisonHead == head || (!previous && anchor.comparisonHead == nil),
                    anchor.commit == commit || (!previous && anchor.commit == nil),
                    let candidates = byPath[Data(path.utf8)], candidates.count == 1,
                    let file = candidates.first, let patch = file.patch
                else { return nil }
                let original = previous ? file.previousFilename ?? path : path
                if let path = anchor.path, !path.utf8.elementsEqual(original.utf8) { return nil }
                let key = Data((commit + ":" + original).utf8)
                if fingerprints[key] == nil, let bytes = readBlob(commit, original),
                    let source = String(data: bytes, encoding: .utf8)
                {
                    fingerprints[key] = PassageAnchor.fingerprint(source)
                }
                guard fingerprints[key] == anchor.digest, PassageAnchor.fingerprint(text) == anchor.digest,
                    let lines = Self.lines(for: range, in: text, patch: patch, previous: previous)
                else { return nil }
                let single = lines.lowerBound == lines.upperBound
                let side = previous ? "LEFT" : "RIGHT"
                return Payload.Comment(
                    path: path, body: body, side: side, line: lines.upperBound,
                    startLine: single ? nil : lines.lowerBound, startSide: single ? nil : side)
            }
            if let comment = location() {
                comments.append(comment)
                matchedDrafts.append(draft)
            } else {
                summaryDrafts.append(draft)
                unmatched.append("**\(path)**\n\n\(body)")
            }
        }
    }

    // A reloaded diff can reorder the comments or move a draft into the summary.
    // Restore replacements only for the same verified message and source lines.
    struct Suggestion {
        fileprivate let head: String
        fileprivate let draft: UUID
        fileprivate let comment: Payload.Comment
        fileprivate let original: String
        fileprivate let replacement: String
    }

    var suggestions: [Suggestion] {
        replacements.compactMap { index, replacement in
            guard let original = originalLines(at: index) else { return nil }
            return Suggestion(
                head: head, draft: matchedDrafts[index].id, comment: comments[index],
                original: original, replacement: replacement)
        }
    }

    mutating func restore(_ saved: [Suggestion]) {
        for item in saved where item.head == head {
            let matches = matchedDrafts.indices.filter { matchedDrafts[$0].id == item.draft }
            guard matches.count == 1, let index = matches.first,
                comments[index].path.utf8.elementsEqual(item.comment.path.utf8),
                comments[index].line == item.comment.line, comments[index].startLine == item.comment.startLine,
                comments[index].body.utf8.elementsEqual(item.comment.body.utf8),
                let source = originalLines(at: index), source.utf8.elementsEqual(item.original.utf8)
            else { continue }
            _ = suggest(item.replacement, at: index)
        }
    }

    private(set) var replacements: [Int: String] = [:]

    func originalLines(at index: Int) -> String? {
        guard comments.indices.contains(index), comments[index].side == "RIGHT",
            let text = matchedDrafts[index].source, let range = matchedDrafts[index].note.source?.range
        else { return nil }
        // GitHub replaces entire lines, even when the reviewer selected just one word.
        let source = text as NSString
        let prefix = NSRange(location: 0, length: range.location)
        let previous = source.range(of: "\n", options: [.literal, .backwards], range: prefix)
        let start = previous.location == NSNotFound ? 0 : NSMaxRange(previous)
        let last = NSMaxRange(range) - 1
        let next = source.range(of: "\n", options: .literal, range: NSRange(last..<source.length))
        let end = next.location == NSNotFound ? source.length : next.location
        guard end >= start, end - start <= 65_536 else { return nil }
        var original = source.substring(with: NSRange(start..<end))
        if original.hasSuffix("\r") { original.removeLast() }
        return original.replacingOccurrences(of: "\r\n", with: "\n")
    }

    mutating func suggest(_ replacement: String?, at index: Int) -> Bool {
        guard let original = originalLines(at: index) else { return false }
        guard let replacement else {
            replacements[index] = nil
            return true
        }
        let value = replacement.replacingOccurrences(of: "\r\n", with: "\n")
        guard !value.utf8.elementsEqual(original.utf8), !value.contains("\r"),
            !value.contains("\0"), value.utf8.count + comments[index].body.utf8.count < 65_000
        else { return false }
        replacements[index] = value
        return true
    }

    static func suggestionBlock(_ replacement: String) -> String {
        // A Markdown example may contain its own closing backticks.
        let longest = replacement.utf8.split { $0 != 96 }.map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        let lines = replacement.isEmpty ? "" : replacement + "\n"
        return fence + "suggestion\n" + lines + fence
    }

    private func outgoingComments() -> [Payload.Comment] {
        var result = comments
        for (index, replacement) in replacements {
            result[index].body += "\n\n" + Self.suggestionBlock(replacement)
        }
        return result
    }

    func payload(includeSummary: Bool, submit: Bool = false, introduction: String = "") -> Payload? {
        let summary = includeSummary && !unmatched.isEmpty ? unmatched.joined(separator: "\n\n") : nil
        guard !comments.isEmpty || summary != nil else { return nil }
        let message = introduction.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = [message.isEmpty ? nil : message, summary].compactMap { $0 }.joined(separator: "\n\n")
        return Payload(
            event: submit ? .comment : nil, commitID: head, comments: outgoingComments(),
            body: body.isEmpty ? (submit ? gitHubReviewString("defaultSummary") : nil) : body)
    }

    // Git and the GitHub patch use LF line numbers. NSString offsets count UTF-16,
    // including the CR in CRLF and both code units of a supplementary character.
    static func lines(for range: NSRange, in source: String, patch: String, previous: Bool) -> ClosedRange<Int>? {
        let units = source.utf16
        guard range.location >= 0, range.length > 0, range.location <= units.count,
            range.length <= units.count - range.location
        else { return nil }
        let start = 1 + units.prefix(range.location).count { $0 == 10 }
        let end = start + units.dropFirst(range.location).prefix(range.length - 1).count { $0 == 10 }
        let sourceLines = (source as NSString).components(separatedBy: "\n")
        let cr = CharacterSet(charactersIn: "\r")
        // The diff prefix is one ASCII byte, even before a combining mark.
        let space = UInt8(ascii: " ")
        let deletion = UInt8(ascii: "-")
        let change = previous ? deletion : UInt8(ascii: "+")
        var cursor = 0
        var matched = 0
        for line in (patch as NSString).components(separatedBy: "\n") {
            if line.hasPrefix("@@ ") {
                let header = line.split(separator: " ")
                guard header.count >= 4, header[3] == "@@",
                    let first = header[previous ? 1 : 2].dropFirst().split(separator: ",").first,
                    let number = Int(first), number >= 0, number <= sourceLines.count
                else { return nil }
                cursor = number
                matched = 0
                continue
            }
            guard let marker = line.utf8.first, marker == space || marker == change else { continue }
            if (start...end).contains(cursor) {
                // Only deletions belong on LEFT. Unchanged context belongs on RIGHT.
                guard !previous || marker == deletion, cursor <= sourceLines.count,
                    String(decoding: line.utf8.dropFirst(), as: UTF8.self).trimmingCharacters(in: cr).utf8
                        .elementsEqual(
                            sourceLines[cursor - 1].trimmingCharacters(in: cr).utf8)
                else { return nil }
                matched += 1
                if matched == end - start + 1 { return start...end }
            }
            cursor += 1
        }
        return nil
    }
}
