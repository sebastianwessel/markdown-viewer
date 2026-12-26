import Foundation
import ReaderRendering

/// A proposal uses only the chosen comments and their saved documents. File
/// numbers follow the visible selection, even with repeated file names.
struct CommentReviewBatch {
    /// Kept locally for binding approved edits. Only Input goes into the prompt.
    let items: [CommentItem]
    let project: AssistantProject
    let questions: String
    let summary: String

    private struct Input: Encodable {
        let file: Int
        let author: String?
        let passage: String
        let comment: String
    }

    init?(items: [CommentItem]) {
        var seen = Set<URL>()
        let urls = items.map(\.url).filter { seen.insert($0).inserted }
        guard !items.isEmpty, let project = AssistantProject(urls), project.editable else { return nil }
        let digests = project.files.map { PassageAnchor.fingerprint(String(decoding: $0.bytes, as: UTF8.self)) }
        var entries = [Input]()
        for item in items {
            let note = item.note
            guard !note.resolved, !item.isReference, let source = note.source,
                let index = urls.firstIndex(of: item.url), source.digest == digests[index]
            else { return nil }
            entries.append(
                Input(
                    file: index + 1, author: note.author?.rawValue,
                    passage: note.anchor.quote, comment: note.comment))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(entries) else { return nil }
        self.items = items
        self.project = project
        questions = String(decoding: data, as: UTF8.self)
        summary = items.map { $0.url.lastPathComponent + " · " + $0.note.comment }.joined(separator: "\n\n")
    }
}
