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
        var projection = ""
        var omitted = false
        let length = source.utf16.count
        for range in ranges {
            guard range.location >= end, range.location < length, range.length > 0,
                range.length <= length - range.location,
                let lower = String.Index(
                    source.utf16.index(source.utf16.startIndex, offsetBy: range.location), within: source),
                let upper = String.Index(
                    source.utf16.index(source.utf16.startIndex, offsetBy: NSMaxRange(range)), within: source)
            else { return nil }
            if range.location != end {
                if end > 0 { projection += Self.gap }
                omitted = true
            }
            let excerpt = String(source[lower..<upper])
            projection += excerpt
            excerpts.append(excerpt)
            end = NSMaxRange(range)
        }
        self.ranges = ranges
        self.excerpts = excerpts
        text = projection
        partial = omitted || end < length
    }

    func matches(_ source: String) -> Bool {
        guard partial, let projection = Self(source: source, ranges: ranges) else { return false }
        return projection.text.utf8.elementsEqual(text.utf8)
    }

    private struct Hit {
        let score: Int
        let identifier: Bool
        let ranges: [NSRange]
    }

    static func select(
        source: String, question: String, maximumBytes: Int? = nil, blocksOnly: Bool = false
    ) throws -> Self? {
        try Task.checkCancellation()
        // The shortcut offers a strictly smaller scope. A caller can pass a
        // tighter budget, but a UTF-8 byte is not a model token.
        let bytes = source.utf8.count
        let budget = maximumBytes ?? bytes - 1
        guard budget > 0, bytes > budget, bytes <= AssistantProject.maxBytes else { return nil }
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
            if let heading, raw.substring(with: heading).utf8.count > budget { continue }
            let section = NSRange((heading?.location ?? body)..<end)
            // Keep compact sections intact, including nearby definitions, tables and units.
            // A large section instead contributes complete blocks with their own heading.
            let compact = !blocksOnly && raw.substring(with: section).utf8.count <= budget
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
                guard passage.utf8.count <= budget else { continue }
                let shared = PassageQuery.Words(passage).terms.intersection(terms)
                graph.index(file: buffer, offset: range.location, text: passage, facts: PassageFacts.extract(passage))
                let edge = graph.connection(file: buffer, offset: range.location)
                // Measurements can support a topic, never establish it by themselves.
                let identifier = edge?.identifier == true || shared.contains { $0.contains("_") }
                guard identifier || shared.count >= 2 else { continue }
                let score = shared.count * 8 + (edge?.weight ?? 0)
                hits.append(Hit(score: score, identifier: identifier, ranges: spans))
            }
        }
        try Task.checkCancellation()
        guard let best = hits.map(\.score).max() else { return nil }
        // Keep all mentions of requested settings, even when another mention scores better.
        let strongest =
            hits.contains(where: \.identifier) ? hits.filter(\.identifier) : hits.filter { $0.score == best }
        // Avoid cherry-picking when a broad query or repeated heading exceeds the budget.
        let selected = Set(strongest.flatMap(\.ranges)).sorted { $0.location < $1.location }
        guard let result = Self(source: source, ranges: selected), result.text.utf8.count <= budget else {
            return nil
        }
        return result
    }

    /// First try intact sections. If the installed model cannot fit them,
    /// use complete matching blocks only when every selected section is
    /// still represented. A narrower request cannot add a different section.
    static func localSelection(
        source: String, question: String,
        preflight: (LocalEvidenceReasoner.Input) async throws -> Void
    ) async throws -> Self? {
        func fits(_ match: Self) async throws -> Bool {
            try Task.checkCancellation()
            let turn = AssistantTurn(
                question: question, provider: .onDevice, scope: .document, project: nil,
                replying: nil, analyzing: false, focused: match, exploring: false, requireCheckedEvidence: false)
            let chat = AssistantConversation(markdown: source, diff: nil, selection: nil)
            guard let context = AssistantEvidenceContext(turn: turn, conversation: chat) else { return false }
            do {
                try await preflight(context.input)
                return true
            } catch LocalEvidenceReasoner.Failure.context {
                return false
            }
        }
        guard let sections = try select(source: source, question: question) else { return nil }
        if try await fits(sections) { return sections }
        guard let blocks = try select(source: source, question: question, blocksOnly: true),
            blocks.text.utf8.count < sections.text.utf8.count
        else { return nil }
        var pending = blocks.ranges[...]
        for section in sections.ranges {
            guard let first = pending.first, first.location >= section.location,
                NSMaxRange(first) <= NSMaxRange(section)
            else { return nil }
            pending = pending.drop(while: { NSMaxRange($0) <= NSMaxRange(section) })
        }
        guard pending.isEmpty, try await fits(blocks) else { return nil }
        return blocks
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
