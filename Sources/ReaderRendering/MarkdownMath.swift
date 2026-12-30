import Foundation

/// Preserve math as selectable TeX. Foundation handles all Markdown structure.
/// In prose, replace paired dollars with equal-width code delimiters for a
/// second parse, then restore the exact source at the resulting code spans.
struct MarkdownMath {
    private struct Start: Hashable {
        let line: Int
        let column: Int
    }

    private struct Opener {
        let key: Start
        let index: String.Index
        let width: Int
        let quoted: Bool
    }

    private var expressions: [Start: Range<String.Index>] = [:]

    func literal(
        _ run: AttributedString.Runs.Run, at position: AttributedString.MarkdownSourcePosition?
    ) -> Range<String.Index>? {
        guard !expressions.isEmpty, run.inlinePresentationIntent?.contains(.code) == true,
            let pos = position
        else { return nil }
        return expressions[Start(line: pos.startLine, column: pos.startColumn)]
    }

    mutating func parse(_ body: String, original: MarkdownSourceLines) throws -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(appliesSourcePositionAttributes: true)
        let parsed = try AttributedString(markdown: body, options: options)
        guard body.contains("$") else { return parsed }
        var lines = MarkdownSourceLines(body)
        var bytes = [UInt8]()
        let delimiter = #/\\.|\$++/#
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let block = MarkdownBlock(intent)
            guard !block.code else { continue }
            var opener: Opener?
            for run in parsed[range].runs {
                let inline = run.inlinePresentationIntent ?? []
                if run.link != nil || run.imageURL != nil || !inline.intersection([.inlineHTML, .blockHTML]).isEmpty {
                    opener = nil
                    continue
                }
                if inline.contains(.code) {
                    if opener?.quoted != true { opener = nil }
                    continue
                }
                guard let pos = run.markdownSourcePosition, parsed[run.range].characters.contains("$") else { continue }
                let corrected = block.table == nil ? pos : lines.tablePosition(pos)
                guard let raw = MarkdownSourceLines.range(corrected, in: lines.rows) else { continue }
                let row = lines.rows[pos.startLine - 1]
                // Scan lazily so a long line of shell variables or escapes
                // never allocates a collection of every possible delimiter.
                var remaining = body[raw]
                while let match = remaining.firstMatch(of: delimiter) {
                    remaining = remaining[match.range.upperBound...]
                    guard match.output.first == "$" else { continue }
                    let width = match.output.utf8.count
                    guard width <= 2 else {
                        opener = nil
                        continue
                    }
                    let start = match.range.lowerBound
                    let end = match.range.upperBound
                    let before = start == body.startIndex ? nil : body[body.index(before: start)]
                    let after = end == body.endIndex ? nil : body[end]
                    let column = row.utf8.distance(from: row.startIndex, to: start)
                    if let first = opener, first.width == width, width == 2 || first.key.line == pos.startLine,
                        width == 2 || before?.isWhitespace == false, after?.isNumber != true,
                        first.quoted == (before == "`"), after != "`"
                    {
                        let from = lines.rows[first.key.line - 1]
                        let fromColumn = from.utf8.distance(from: from.startIndex, to: first.index)
                        let span = AttributedString.MarkdownSourcePosition(
                            startLine: first.key.line, startColumn: fromColumn + 1,
                            endLine: pos.startLine, endColumn: column + width)
                        guard let originalRange = MarkdownSourceLines.range(span, in: original.rows) else { continue }
                        expressions[first.key] = originalRange
                        if bytes.isEmpty { bytes = Array(body.utf8) }
                        for i in [first.index, start] {
                            let offset = body.utf8.distance(from: body.startIndex, to: i)
                            for byte in offset..<(offset + width) { bytes[byte] = UInt8(ascii: "`") }
                        }
                        opener = nil
                    } else if width == 2 || after?.isWhitespace == false, before != "`" {
                        let quoted = width == 1 && after == "`"
                        let key = Start(line: pos.startLine, column: column + 1 + width + (quoted ? 1 : 0))
                        opener = Opener(key: key, index: start, width: width, quoted: quoted)
                    } else {
                        opener = nil
                    }
                }
            }
        }
        guard !bytes.isEmpty else { return parsed }
        let updated = try AttributedString(markdown: String(decoding: bytes, as: UTF8.self), options: options)
        // Unbalanced code markers may consume adjacent prose. Never expose a
        // synthetic delimiter or use a mapping from a different parse.
        let restored = updated.runs.count { run in
            guard run.inlinePresentationIntent?.contains(.code) == true, let pos = run.markdownSourcePosition else {
                return false
            }
            return literal(run, at: MarkdownBlock(run.presentationIntent).table == nil ? pos : lines.tablePosition(pos))
                != nil
        }
        guard restored == expressions.count else {
            expressions.removeAll()
            return parsed
        }
        return updated
    }
}
