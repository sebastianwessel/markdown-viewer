import Foundation
import ReaderRendering

func gitHubReviewString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "GitHubReview")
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

    // Omitting event creates one pending review. There is deliberately no submission option.
    struct Payload: Encodable {
        struct Comment: Encodable {
            enum CodingKeys: String, CodingKey {
                case path, body, side, line
                case startLine = "start_line"
                case startSide = "start_side"
            }
            let path: String
            let body: String
            let side: String
            let line: Int
            let startLine: Int?
            let startSide: String?
        }
        enum CodingKeys: String, CodingKey {
            case comments, body
            case commitID = "commit_id"
        }
        let commitID: String
        let comments: [Comment]
        let body: String?

        var text: String {
            var blocks = comments.map { item in
                let side = gitHubReviewString(item.side == "LEFT" ? "Previous" : "Current")
                let start = item.startLine.map { "\($0)–" } ?? ""
                return "\(item.path) · \(side) · \(start)\(item.line)\n\(item.body)"
            }
            if let body { blocks.append(gitHubReviewString("Review summary") + "\n" + body) }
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
        root: URL, drafts: [ReviewDraft], files: [File], head: String, mergeBase: String?,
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
            switch note.intent {
            case .note: continue
            case .change: body = gitHubReviewString("Suggested change") + " — " + note.comment
            case .question: body = gitHubReviewString("Question") + " — " + note.comment
            case .preserve: body = gitHubReviewString("Keep") + " — " + note.comment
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

    func payload(includeSummary: Bool) -> Payload? {
        let summary = includeSummary && !unmatched.isEmpty ? unmatched.joined(separator: "\n\n") : nil
        guard !comments.isEmpty || summary != nil else { return nil }
        return Payload(commitID: head, comments: comments, body: summary)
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
            guard let marker = line.first, marker == " " || marker == (previous ? "-" : "+") else { continue }
            if (start...end).contains(cursor) {
                // Only deletions belong on LEFT. Unchanged context belongs on RIGHT.
                guard !previous || marker == "-", cursor <= sourceLines.count,
                    line.dropFirst().trimmingCharacters(in: cr).utf8.elementsEqual(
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
