import Foundation
import ReaderRendering

/// A temporary projection of one saved document for a focused question.
/// The caller labels it partial and retains the original revision for citations.
struct AssistantDocumentContext: Sendable {
    private static let gap = "\n\n…\n\n"
    let text: String
    let ranges: [NSRange]
    let excerpts: [String]
    let partial: Bool

    init?(source: String, ranges: [NSRange]) {
        guard !ranges.isEmpty else { return nil }
        var end = 0
        var excerpts = [String]()
        let length = source.utf16.count
        for range in ranges {
            guard range.location >= end, range.location < length, range.length > 0,
                range.length <= length - range.location,
                let lower = String.Index(
                    source.utf16.index(source.utf16.startIndex, offsetBy: range.location), within: source),
                let upper = String.Index(
                    source.utf16.index(source.utf16.startIndex, offsetBy: NSMaxRange(range)), within: source)
            else { return nil }
            excerpts.append(String(source[lower..<upper]))
            end = NSMaxRange(range)
        }
        self.ranges = ranges
        self.excerpts = excerpts
        text = excerpts.joined(separator: Self.gap)
        partial = ranges.count != 1 || ranges[0].length != length
    }

    func matches(_ source: String) -> Bool {
        guard partial, let projection = Self(source: source, ranges: ranges) else { return false }
        return projection.text.utf8.elementsEqual(text.utf8)
    }

    private struct Hit {
        let score: Int
        let identifier: Bool
        let section: NSRange
        let ranges: [NSRange]
    }

    static func select(source: String, question: String, maximumBytes: Int = 6_000) throws -> Self? {
        try Task.checkCancellation()
        guard maximumBytes > 0, source.utf8.count > maximumBytes, source.utf8.count <= 512 * 1024,
            question.utf8.count <= 8192
        else { return nil }
        let terms = PassageQuery.Words(question).terms.filter { $0.contains(where: \.isLetter) }
        let anchors = PassageFacts.extract(question)
        guard terms.count >= 2 || !anchors.isEmpty else { return nil }
        var graph = PassageGraph(subject: question, context: question, section: "")
        // All graph nodes refer to the same in-memory buffer. No project inventory is opened.
        let buffer = URL(fileURLWithPath: "/")
        let outline = ReaderDraftOutline(source: source)
        let raw = source as NSString
        let headings = outline.headings.compactMap { outline.range(for: $0.id) }
        var start = 0
        for _ in 0..<(ReaderDocumentProperties(markdown: source)?.sourceLineCount ?? 0) where start < raw.length {
            start = NSMaxRange(raw.lineRange(for: NSRange(location: start, length: 0)))
        }
        var hits = [Hit]()
        for index in 0...headings.count {
            try Task.checkCancellation()
            let heading = index > 0 ? headings[index - 1] : nil
            let end = index < headings.count ? headings[index].location : raw.length
            let body = heading.map { NSMaxRange(raw.lineRange(for: $0)) } ?? start
            guard body < end else { continue }
            if let heading, raw.substring(with: heading).utf8.count > min(512, maximumBytes) { continue }
            let section = NSRange((heading?.location ?? body)..<end)
            // Keep compact sections intact, including nearby definitions, tables and units.
            // A large section instead contributes complete blocks with their own heading.
            let compact = section.length <= 2048 && raw.substring(with: section).utf8.count <= maximumBytes
            let candidates: [NSRange]
            if compact {
                candidates = [section]
            } else {
                candidates = try paragraphs(in: raw, from: body, to: end)
            }
            for range in candidates {
                try Task.checkCancellation()
                let spans: [NSRange] = compact ? [range] : [heading, range].compactMap { $0 }
                let passage = spans.map { raw.substring(with: $0) }.joined(separator: Self.gap)
                guard passage.utf8.count <= maximumBytes else { continue }
                let shared = PassageQuery.Words(passage).terms.intersection(terms)
                graph.index(file: buffer, offset: range.location, text: passage, facts: PassageFacts.extract(passage))
                let edge = graph.connection(file: buffer, offset: range.location)
                // Measurements can support a topic, never establish it by themselves.
                let identifier = edge?.identifier == true || shared.contains { $0.contains("_") }
                guard identifier || shared.count >= 2 else { continue }
                let score = shared.count * 8 + (edge?.weight ?? 0)
                hits.append(Hit(score: score, identifier: identifier, section: section, ranges: spans))
            }
        }
        try Task.checkCancellation()
        guard let best = hits.map(\.score).max() else { return nil }
        // Keep all mentions of requested settings, even when another mention scores better.
        let strongest =
            hits.contains(where: \.identifier) ? hits.filter(\.identifier) : hits.filter { $0.score == best }
        // Avoid cherry-picking when a broad query or repeated heading exceeds the budget.
        guard Set(strongest.map(\.section)).count <= 4 else { return nil }
        let selected = Set(strongest.flatMap(\.ranges)).sorted { $0.location < $1.location }
        guard let result = Self(source: source, ranges: selected), result.text.utf8.count <= maximumBytes else {
            return nil
        }
        return result
    }

    /// Preserve tables, lists and fenced examples as complete source blocks.
    private static func paragraphs(in raw: NSString, from start: Int, to end: Int) throws -> [NSRange] {
        var ranges = [NSRange]()
        var offset = start
        var block: Int?
        var fence: String?
        while offset < end {
            try Task.checkCancellation()
            let line = raw.lineRange(for: NSRange(location: offset, length: 0))
            let value = raw.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if let closing = fence {
                if value.hasPrefix(closing), value.allSatisfy({ $0 == closing.first }) { fence = nil }
            } else if value.isEmpty {
                if let block { ranges.append(NSRange(block..<offset)) }
                block = nil
            } else {
                if block == nil { block = offset }
                if let marker = value.first, marker == "`" || marker == "~" {
                    let opening = value.prefix { $0 == marker }
                    if opening.count >= 3 { fence = String(opening) }
                }
            }
            offset = NSMaxRange(line)
        }
        if let block { ranges.append(NSRange(block..<end)) }
        return ranges
    }
}
