import Foundation

/// A snapshot of the editor's plain Markdown. Offsets are UTF-16, as in NSTextView.
public struct ReaderDraftOutline: Sendable {
    public private(set) var headings: [ReaderHeading] = []
    private var ranges: [String: NSRange] = [:]

    public init(source: String) {
        let lines = MarkdownSourceLines(source)
        let markdown = DocumentFrontMatter(source)?.maskingHeader(in: source) ?? source
        let body = FootnoteSection(markdown, original: lines).body
        guard !Task.isCancelled,
            let parsed = try? AttributedString(markdown: body, options: .init(appliesSourcePositionAttributes: true))
        else { return }
        var identifiers = ReaderHeading.Identifiers()
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard !Task.isCancelled else { return }
            guard let level = MarkdownBlock(intent).heading else { continue }
            let runs = parsed[range].runs
            let positions = runs.compactMap(\.markdownSourcePosition)
            guard let first = positions.first, let last = positions.last,
                let span = lines.headingRange(from: first.startLine, to: last.endLine, source: source)
            else { continue }
            var title = ""
            for run in runs {
                let inline = run.inlinePresentationIntent ?? []
                guard !inline.contains(.inlineHTML) else { continue }
                let content = String(parsed[run.range].characters)
                if let url = run.imageURL {
                    title += ReaderHeading.imageTitle(for: url, alt: content)
                } else if content.contains(":"), run.link == nil, !inline.contains(.code),
                    let position = run.markdownSourcePosition,
                    let raw = MarkdownSourceLines.range(position, in: lines.rows),
                    EmojiAliases.expand(
                        content, in: source, range: NSRange(raw, in: source), write: { value, _ in title += value })
                {
                    continue
                } else {
                    title += content
                }
            }
            let heading = identifiers.make(title: title, level: level)
            headings.append(heading)
            ranges[heading.id] = span
        }
    }

    /// The complete heading lines including markup, without a final newline.
    public func range(for id: String) -> NSRange? { ranges[id] }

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
    struct Identifiers {
        private var nextSuffix: [String: Int] = [:]

        mutating func make(title: String, level: Int) -> ReaderHeading {
            let base = title.lowercased()
                .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}\s_-]"#, with: "", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: "-")
            let stem = base.isEmpty ? "heading" : base
            var id = stem
            var suffix = nextSuffix[stem] ?? 1
            while nextSuffix[id] != nil {
                id = "\(stem)-\(suffix)"
                suffix += 1
            }
            nextSuffix[id] = 1
            nextSuffix[stem] = suffix
            return ReaderHeading(id: id, title: title, level: level)
        }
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
