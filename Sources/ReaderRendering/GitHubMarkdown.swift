import AppKit

/// Source columns from Foundation are one-based UTF-8 byte columns, even when
/// Markdown contains emoji. Keep line identity across masked definition blocks.
struct MarkdownSourceLines {
    let rows: [Substring]
    private var tableLine = 0
    private var tableOffsets: [Int] = []

    init(_ source: String) {
        rows = source.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
    }

    // Foundation can reuse the indentation of the opening list item or quote
    // on continuation lines. Anchor the first literal run after a break only
    // behind indentation and opening delimiters, never behind unrelated text.
    // The same byte displacement applies to later inline runs on that line.
    func continuationOffset(
        for text: String, at position: AttributedString.MarkdownSourcePosition, after cursor: String.Index
    )
        -> (line: Int, offset: Int)?
    {
        guard position.startLine == position.endLine, rows.indices.contains(position.startLine - 1),
            !text.isEmpty
        else { return nil }
        let line = rows[position.startLine - 1]
        guard line.startIndex >= cursor, let match = line.range(of: text, options: .literal) else { return nil }
        let prefix = line[..<match.lowerBound]
        let offset = prefix.utf8.count + 1 - position.startColumn
        guard offset != 0, prefix.allSatisfy({ " \t>*_~[`!<".contains($0) }) else { return nil }
        return (position.startLine, offset)
    }

    // Foundation removes the backslash in \| before measuring inline runs,
    // then resumes absolute byte columns at the next cell (GFM example 200).
    mutating func tablePosition(_ position: AttributedString.MarkdownSourcePosition)
        -> AttributedString.MarkdownSourcePosition
    {
        guard position.startLine == position.endLine, rows.indices.contains(position.startLine - 1) else {
            return position
        }
        if tableLine != position.startLine {
            tableLine = position.startLine
            tableOffsets.removeAll()
            let line = rows[tableLine - 1]
            if line.contains("\\|") {
                tableOffsets = Array(0...line.utf8.count)
                var removed = 0
                var previous: UInt8?
                for (offset, byte) in line.utf8.enumerated() {
                    if byte == UInt8(ascii: "|") {
                        removed = previous == UInt8(ascii: "\\") ? removed + 1 : 0
                    }
                    tableOffsets[offset + 1 - removed] = offset + 1
                    previous = byte
                }
            }
        }
        guard tableOffsets.indices.contains(position.startColumn - 1),
            tableOffsets.indices.contains(position.endColumn)
        else { return position }
        return .init(
            startLine: tableLine, startColumn: tableOffsets[position.startColumn - 1] + 1,
            endLine: tableLine, endColumn: tableOffsets[position.endColumn])
    }

    static func range(_ position: AttributedString.MarkdownSourcePosition, in rows: [Substring]) -> Range<String.Index>? {
        guard rows.indices.contains(position.startLine - 1), rows.indices.contains(position.endLine - 1),
              position.startColumn > 0 else { return nil }
        let first = rows[position.startLine - 1], last = rows[position.endLine - 1]
        let bytes = first.utf8
        guard let start = bytes.index(bytes.startIndex, offsetBy: position.startColumn - 1, limitedBy: bytes.endIndex),
              let end = last.utf8.index(last.startIndex, offsetBy: min(position.endColumn, last.utf8.count), limitedBy: last.endIndex),
              start <= end else { return nil }
        return start..<end
    }
}

package enum MarkdownFence {
    /// The marker run and info string of a line that can open a code block. An
    /// info string with a backtick makes the line inline code instead.
    package static let pattern = #"(\x60{3,}(?=[^\x60\r\n]*$)|~{3,})([^\r\n]*)"#
    package static let opening = try! NSRegularExpression(pattern: "(?m)^ {0,3}" + pattern)
}

struct FootnoteSection {
    struct Definition {
        let lines: [Substring]
        var source: String { lines.joined(separator: "\n") }
    }

    static let htmlPairs = [
        ("<!--", "-->"), ("<script", "</script>"), ("<pre", "</pre>"), ("<style", "</style>"),
        ("<textarea", "</textarea>"),
    ]
    static let reference = try! NSRegularExpression(pattern: #"\[\^([^\]\s\[]+)\]"#)
    private static let definition = try! NSRegularExpression(pattern: #"^ {0,3}\[\^([^\]\s\[]+)\]:[ \t]*"#)
    private(set) var definitions: [String: Definition] = [:]
    private(set) var removed: [Range<String.Index>] = []
    private(set) var order: [String] = []
    private(set) var counts: [String: Int] = [:]
    private var numbers: [String: Int] = [:]
    let body: String

    init(_ input: String, original: MarkdownSourceLines) {
        guard input.contains("[^") && input.contains("]:") else { body = input; return }
        let rows = MarkdownSourceLines(input).rows
        var output = rows.map(String.init)
        var fence: (character: Character, length: Int)?
        var htmlEnd: String?
        var index = 0
        while index < rows.count {
            let raw = String(rows[index])
            let trimmed = raw.drop(while: { $0 == " " })
            if let end = htmlEnd {
                if trimmed.lowercased().contains(end) { htmlEnd = nil }
                index += 1
                continue
            }
            if let marker = fence {
                let prefix = trimmed.prefix(while: { $0 == marker.character })
                if raw.count - trimmed.count <= 3, prefix.count >= marker.length,
                   trimmed.dropFirst(prefix.count).allSatisfy(\.isWhitespace) { fence = nil }
                index += 1
                continue
            }
            if raw.count - trimmed.count <= 3 {
                if let first = trimmed.first, first == "`" || first == "~",
                    let match = MarkdownFence.opening.firstMatch(in: raw, range: NSRange(0..<raw.utf16.count))
                {
                    fence = (first, match.range(at: 1).length)
                    index += 1
                    continue
                }
                let lower = trimmed.lowercased()
                if let (_, end) = Self.htmlPairs.first(where: { lower.hasPrefix($0.0) }) {
                    if !lower.contains(end) { htmlEnd = end }
                    index += 1
                    continue
                }
            }
            let rawText = raw as NSString
            guard let match = Self.definition.firstMatch(in: raw, range: NSRange(location: 0, length: rawText.length)),
                  original.rows.indices.contains(index) else { index += 1; continue }
            let label = rawText.substring(with: match.range(at: 1)).lowercased()
            let firstLine = index
            let prefixLength = rawText.substring(with: match.range).count
            var lines = [original.rows[index].dropFirst(prefixLength)]
            output[index] = ""
            index += 1
            while index < rows.count {
                let row = rows[index]
                if row.hasPrefix("    ") || row.hasPrefix("\t") {
                    lines.append(original.rows[index].dropFirst(row.hasPrefix("\t") ? 1 : 4))
                } else if row.trimmingCharacters(in: .whitespaces).isEmpty,
                          index + 1 < rows.count, rows[index + 1].hasPrefix("    ") || rows[index + 1].hasPrefix("\t") {
                    lines.append(original.rows[index].prefix(0))
                } else if lines.last?.hasSuffix("  ") == true || lines.last?.hasSuffix("\\") == true,
                          !row.isEmpty, !row.hasPrefix("[^") {
                    lines.append(original.rows[index])
                } else { break }
                output[index] = ""
                index += 1
            }
            if definitions[label] == nil { definitions[label] = Definition(lines: lines) }
            removed.append(original.rows[firstLine].startIndex..<original.rows[index - 1].endIndex)
        }
        body = output.joined(separator: "\n")
    }

    mutating func record(_ label: String) -> (number: Int, occurrence: Int) {
        let count = counts[label, default: 0] + 1
        counts[label] = count
        if let number = numbers[label] { return (number, count) }
        order.append(label)
        numbers[label] = order.count
        return (order.count, count)
    }

    static func anchor(number: Int, occurrence: Int? = nil) -> String {
        occurrence.map { "footnote:\(number):ref:\($0)" } ?? "footnote:\(number)"
    }
}

package enum GitHubAlert: String, CaseIterable, Sendable {
    case note, tip, important, warning, caution

    var title: String { rawValue.capitalized }

    /// The caller supplies the first run of a top-level quote. Match the
    /// entire original line to reject escapes, links and inline examples.
    static func marker(_ run: AttributedString.Runs.Run, in parsed: AttributedString, lines: MarkdownSourceLines)
        -> Self?
    {
        guard run.link == nil, (run.inlinePresentationIntent ?? []).isEmpty,
            let pos = run.markdownSourcePosition, let raw = MarkdownSourceLines.range(pos, in: lines.rows)
        else { return nil }
        let value = String(parsed[run.range].characters).trimmingCharacters(in: .whitespaces)
        let line = lines.rows[pos.startLine - 1]
        guard pos.startLine == pos.endLine, value.hasPrefix("[!"), value.hasSuffix("]"), line[raw].hasPrefix(value),
            line.trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces) == value
        else { return nil }
        return Self(rawValue: value.dropFirst(2).dropLast().lowercased())
    }

    private static let inks: [GitHubAlert: NSColor] = [
        .note: .readerColor(light: 0x125aa8, dark: 0x84bfff),
        .tip: .readerColor(light: 0x176832, dark: 0x80d99c),
        .important: .readerColor(light: 0x6e379e, dark: 0xcda1fa),
        .warning: .readerColor(light: 0x7d5105, dark: 0xf3bd59),
        .caution: .readerColor(light: 0xa5222d, dark: 0xff969e)
    ]

    var color: NSColor { Self.inks[self]! }

    package var symbol: String {
        switch self {
        case .note: "info.circle"
        case .tip: "lightbulb"
        case .important: "exclamationmark.bubble"
        case .warning: "exclamationmark.triangle"
        case .caution: "exclamationmark.octagon"
        }
    }
}
