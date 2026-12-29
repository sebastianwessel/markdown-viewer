import Foundation
import Observation
import ReaderRendering

/// Private, transient wording for one exact finding. Navigation never submits
/// it. A changed source, related page or folder receives its own empty input.
@MainActor
@Observable
final class FolderReviewInput {
    enum Mode { case initial, declined, adjusting, details }
    var mode: Mode = .initial
    private let original: String
    var wording: String
    var done = false
    var field = 0
    var answers = [Int: String]()

    init(original: String) {
        self.original = original
        wording = original
    }

    var hasDraft: Bool {
        done || (!wording.isEmpty && !wording.utf8.elementsEqual(original.utf8))
            || answers.values.contains(where: { !$0.isEmpty })
    }

    func reset() {
        mode = .initial
        wording = original
        done = false
        field = 0
        answers.removeAll()
    }

    var response: FolderAmendment.Response {
        .init(wording: wording, done: done, answers: answers)
    }
}

/// A checked box changes just its marker. Details stay under the selected
/// task. A missing value belongs to a specific field, never to a global
/// search-and-replace of a placeholder.
struct FolderAmendment: Sendable {
    enum Form: Sendable {
        case task(prefix: String)
        case fields([KnowledgeRule.MissingField], table: Bool)
        case instruction
    }
    struct Response: Equatable, Sendable {
        var wording = ""
        var done = false
        var answers = [Int: String]()
    }

    let item: KnowledgeIndex.Issue
    let form: Form

    init?(_ item: KnowledgeIndex.Issue, in index: KnowledgeIndex) {
        let source = item.source
        guard item.kind == .task || item.kind == .gap,
            let page = index.library.pages[source.url], let line = source.sourceLine,
            page.bytes == source.bytes, !page.isRetired,
            let position = page.lines.firstIndex(where: { $0.number == line }),
            !page.lines.indices.contains(position + 1) || page.lines[position + 1].number != line
        else { return nil }
        // Long lines are indexed as several excerpts. Never treat a marker
        // inside a later excerpt as the start of a new Markdown list item.
        let row = page.lines[position]
        self.item = item
        if item.kind == .gap, source.reason == .linked, item.related.isEmpty,
            NSIntersectionRange(row.range, source.range) == source.range
        {
            // An unqualified duration with no linked definition. Let the
            // author supply the complete instruction, without assuming a unit.
            form = .instruction
            return
        }
        guard row.range == source.range, row.text.utf8.elementsEqual(source.quote.utf8) else { return nil }
        if item.kind == .task {
            guard let marker = source.quote.prefixMatch(of: #/^( {0,3}[-*+]\s+)\[ \]\s+\S/#) else { return nil }
            form = .task(prefix: String(marker.1))
        } else {
            let header = item.related.first?.quote
            let fields = KnowledgeRule.missingFields(source.quote, header: header)
            guard !fields.isEmpty else { return nil }
            form = .fields(fields, table: header != nil)
        }
    }

    func replacement(for response: Response) -> String? {
        var result = item.source.quote
        let text = MarkdownDraft.normalized(response.wording).trimmingCharacters(in: .newlines)
        guard !text.contains("\0") else { return nil }
        switch form {
        case .task(let prefix):
            guard response.answers.isEmpty else { return nil }
            if response.done {
                let box = result.index(result.startIndex, offsetBy: prefix.count + 1)
                result.replaceSubrange(box...box, with: "x")
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let indent = prefix.map { $0 == "\t" ? "\t" : " " }.joined()
                for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                    result += line.isEmpty ? "\n" : "\n" + indent + line
                }
            }
        case .fields(let fields, let table):
            guard !response.done, text.isEmpty, response.answers.keys.allSatisfy(fields.indices.contains) else {
                return nil
            }
            // Descending ranges keep earlier offsets stable when several
            // required cells of the same row are answered together.
            for index in fields.indices.reversed() {
                guard let answer = response.answers[index], !answer.isEmpty else { continue }
                let value = MarkdownDraft.normalized(answer).trimmingCharacters(in: .whitespacesAndNewlines)
                let field = fields[index]
                guard !value.isEmpty, !value.contains("\0"),
                    !table || (!value.contains("|") && !value.contains(where: \.isNewline)),
                    let range = Range(field.range, in: result)
                else { return nil }
                let space = range.isEmpty && result[..<range.lowerBound].last?.isWhitespace == false
                result.replaceSubrange(range, with: (space ? " " : "") + value)
            }
        case .instruction:
            guard !response.done, response.answers.isEmpty,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            result = text
        }
        guard !result.utf8.elementsEqual(item.source.quote.utf8), result.utf8.count <= ReaderFileData.markdownLimit
        else {
            return nil
        }
        return result
    }

    func prepare(_ response: Response, in index: KnowledgeIndex) throws -> [IntegrityRepair.Prepared] {
        guard let current = index.issues.first(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }),
            current.source.sameSource(as: item.source),
            current.related.elementsEqual(item.related, by: { $0.sameSource(as: $1) }),
            index.team.status(for: current) == nil,
            let fresh = FolderAmendment(current, in: index),
            let replacement = fresh.replacement(for: response),
            self.replacement(for: response)?.utf8.elementsEqual(replacement.utf8) == true,
            current.source.current, current.related.allSatisfy(\.current)
        else { throw MarkdownDraft.Failure.conflict }
        return try IntegrityRepair.prepare([(current.source, replacement)], support: [:])
    }
}
