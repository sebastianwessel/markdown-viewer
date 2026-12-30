import Foundation

/// A snapshot of the editor's plain Markdown. Offsets are UTF-16, as in NSTextView.
public struct ReaderDraftOutline: Sendable {
    public private(set) var headings: [ReaderHeading] = []
    private var ranges: [String: NSRange] = [:]

    public init(source: String) {
        var lines = MarkdownSourceLines(source)
        let markdown = DocumentFrontMatter(source)?.maskingHeader(in: source) ?? source
        var notes = FootnoteSection(markdown, original: lines)
        var math = MarkdownMath()
        guard !Task.isCancelled, let parsed = try? math.parse(notes.body, original: lines) else { return }
        var identifiers = ReaderHeading.Identifiers()
        let tags = ReaderHTMLTags(parsed, source: source, lines: lines)
        var hidden: ReaderHTMLTags.Position?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard !Task.isCancelled else { return }
            let block = MarkdownBlock(intent)
            if let end = hidden {
                if range.upperBound <= end.run { continue }
                if block.code { hidden = nil }
            }
            // Both raw HTML and a paragraph beginning with an HTML element
            // can hide the headings after them.
            guard !block.code,
                block.heading != nil || !notes.definitions.isEmpty || hidden != nil || intent == nil
                    || parsed[range].runs.first?.inlinePresentationIntent?.contains(.inlineHTML) == true
            else { continue }
            let title = Self.title(
                parsed[range], block: block, source: source, lines: &lines, math: math, notes: &notes, tags: tags,
                hidden: &hidden)
            guard let level = block.heading else { continue }
            let positions = parsed[range].runs.compactMap(\.markdownSourcePosition).filter { $0.startLine > 0 }
            guard let first = positions.first, let last = positions.last,
                let span = lines.headingRange(from: first.startLine, to: last.endLine, source: source)
            else { continue }
            let heading = identifiers.make(title: title, level: level)
            headings.append(heading)
            ranges[heading.id] = span
        }
    }

    /// The text the reader displays, which also determines the heading's ID.
    /// Read other blocks too, since footnotes are numbered through the document.
    private static func title(
        _ block: AttributedSubstring, block kind: MarkdownBlock, source: String, lines: inout MarkdownSourceLines,
        math: MarkdownMath, notes: inout FootnoteSection, tags: ReaderHTMLTags,
        hidden: inout ReaderHTMLTags.Position?
    ) -> String {
        var title = ""
        var opened = Set<String>()
        var line = 0
        for run in block.runs {
            let inline = run.inlinePresentationIntent ?? []
            let content = String(block[run.range].characters)
            let start = run.range.lowerBound
            if inline.contains(.inlineHTML), hidden == nil {
                guard let tag = ReaderHTMLTags.tokens(in: content).first else { continue }
                let end = tags.ends(at: start).first ?? nil
                if tag.closing {
                    if tag.hides || !opened.contains(tag.name) { title += content }
                } else if end == nil {
                    title += content
                } else if tag.hides {
                    hidden = end
                } else {
                    opened.insert(tag.name)
                }
                continue
            }
            if !inline.intersection([.inlineHTML, .blockHTML]).isEmpty {
                hidden = tags.hidden(after: start, from: hidden)
                continue
            }
            guard hidden == nil else { continue }
            let position = run.markdownSourcePosition.map { kind.table == nil ? $0 : lines.tablePosition($0) }
            if let position, position.startLine > 0 { line = position.startLine }
            // Text after an email autolink has no position of its own.
            let whole = lines.rows.indices.contains(line - 1) ? lines.rows[line - 1] : ""
            let raw = position.flatMap { MarkdownSourceLines.range($0, in: lines.rows) }.map { source[$0] } ?? whole
            if let literal = math.literal(run, at: position) {
                title += source[literal]
                continue
            }
            if let url = run.imageURL {
                title += ReaderHeading.imageTitle(for: url, alt: content)
                continue
            }
            guard run.link == nil, !inline.contains(.code) else {
                title += content
                continue
            }
            var references = notes.references(in: content, raw: raw)
            // Foundation can misplace a run on an indented continuation line.
            if references.isEmpty { references = notes.references(in: content, raw: whole) }
            var previous = 0
            for reference in references {
                title += expanded(content, from: previous, to: reference.visible.location, raw: raw, source: source)
                title += String(notes.record(reference.label).number)
                previous = reference.visible.upperBound
            }
            title += expanded(content, from: previous, to: content.utf16.count, raw: raw, source: source)
        }
        return title
    }

    private static func expanded(_ content: String, from start: Int, to end: Int, raw: Substring, source: String)
        -> String
    {
        let text = (content as NSString).substring(with: NSRange(start..<end))
        var title = ""
        let range = NSRange(raw.startIndex..<raw.endIndex, in: source)
        return EmojiAliases.expand(text, in: source, range: range, write: { value, _ in title += value }) ? title : text
    }

    /// The complete heading lines including markup, without a final newline.
    public func range(for id: String) -> NSRange? { ranges[id] }

    /// The heading a link fragment names: by its ID, by GitHub's spelling of
    /// that ID, or by its exact title.
    package func heading(named fragment: String) -> ReaderHeading? {
        ReaderHeading.named(fragment, in: headings) ?? headings.first { $0.title == fragment }
    }

    public func headingID(at offset: Int) -> String? {
        ReaderHeading.entry(at: offset, in: headings, ranges: ranges)?.id
    }
}

extension MarkdownSourceLines {
    fileprivate func headingRange(from start: Int, to end: Int, source: String) -> NSRange? {
        guard start > 0, end >= start, end <= rows.count else { return nil }
        let first = rows[start - 1]
        var last = rows[end - 1]
        // Foundation reports inline content positions, omitting a setext underline.
        // A thematic break after an ATX heading belongs to a different block.
        if end < rows.count,
            rows[end].range(of: #"^\s*(?:>\s*)*(?:=+|-+)\s*$"#, options: .regularExpression) != nil,
            first.range(of: #"^\s*(?:(?:>|[-+*]|\d+[.)])\s*)*#{1,6}(?:\s|$)"#, options: .regularExpression) == nil
        {
            last = rows[end]
        }
        return NSRange(first.startIndex..<last.endIndex, in: source)
    }
}

extension ReaderHeading {
    private struct UniqueIDs {
        private var nextSuffix: [String: Int] = [:]

        mutating func take(_ stem: String) -> String {
            var id = stem
            var suffix = nextSuffix[stem] ?? 1
            while nextSuffix[id] != nil {
                id = "\(stem)-\(suffix)"
                suffix += 1
            }
            nextSuffix[id] = 1
            nextSuffix[stem] = suffix
            return id
        }
    }

    struct Identifiers {
        private var canonical = UniqueIDs()
        private var github = UniqueIDs()

        mutating func make(title: String, level: Int) -> ReaderHeading {
            let words = title.lowercased()
                .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}\s_-]"#, with: "", options: .regularExpression)
            let base = words.split(whereSeparator: \.isWhitespace).joined(separator: "-")
            // Count duplicates independently. GitHub keeps both spaces around a
            // removed symbol, while persisted reader IDs collapse those spaces.
            let alias = String(words.map { $0.isWhitespace ? "-" : $0 })
            return ReaderHeading(
                id: canonical.take(base.isEmpty ? "heading" : base), githubID: github.take(alias),
                title: title, level: level)
        }
    }

    /// GitHub keeps a hyphen for each space around a removed symbol, as in
    /// `#foo--bar` for "Foo & Bar". Accept those links without changing our IDs.
    package static func named(_ fragment: String, in headings: [ReaderHeading]) -> ReaderHeading? {
        let lower = fragment.lowercased()
        if let exact = headings.first(where: { $0.id == lower }) { return exact }
        if !lower.isEmpty, let alias = headings.first(where: { $0.githubID == lower }) { return alias }
        func words(_ id: String) -> [Substring] { id.split(separator: "-") }
        let wanted = words(lower)
        guard !wanted.isEmpty else { return nil }
        var matches = headings.lazy.filter { words($0.id) == wanted || words($0.githubID) == wanted }.makeIterator()
        guard let only = matches.next(), matches.next() == nil else { return nil }
        return only
    }

    static func imageTitle(for url: URL, alt: String) -> String {
        alt == "\u{fffc}" || alt.isEmpty ? url.lastPathComponent : alt
    }

    static func entry(at offset: Int, in headings: [ReaderHeading], ranges: [String: NSRange]) -> ReaderHeading? {
        var lower = 0
        var upper = headings.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if let range = ranges[headings[mid].id], range.location <= offset {
                lower = mid + 1
            } else {
                upper = mid
            }
        }
        return lower > 0 ? headings[lower - 1] : nil
    }
}
