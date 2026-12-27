import Foundation
import ReaderRendering

enum MarkdownInsertDiagram {
    static func selected(_ text: String) -> String? {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count >= 2, lines.first == "```mermaid", lines.last == "```" else { return nil }
        lines.removeLast()
        lines.removeFirst()
        return lines.joined(separator: "\n")
    }

    static func markdown(_ source: String) -> String? {
        let body = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty,
            !body.split(whereSeparator: \.isNewline).contains(where: {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix("```")
            })
        else { return nil }
        return "```mermaid\n\(body)\n```"
    }
}

struct MarkdownInsertTable {
    static let maxRows = 50
    static let maxColumns = 12
    static let separators = ["---", ":---", ":---:", "---:"]

    var cells: [[String]]
    var alignment: [Int]

    static func selected(_ text: String) -> Self? {
        let lines = text.trimmingCharacters(in: .newlines).split(
            omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard (2...(maxRows + 2)).contains(lines.count), lines[0].contains("|") else { return nil }
        var rows = lines.map { line -> [String] in
            let source = String(line) as NSString
            return MarkdownTableSource.cells(in: source, row: NSRange(0..<source.length)).map {
                source.substring(with: $0).replacingOccurrences(of: "\\|", with: "|")
            }
        }
        let markers = rows.remove(at: 1)
        guard (1...maxColumns).contains(markers.count), rows[0].count == markers.count,
            rows.allSatisfy({ (1...markers.count).contains($0.count) }),
            markers.allSatisfy({ $0.range(of: "^:?-+:?$", options: .regularExpression) != nil })
        else { return nil }
        let alignment = markers.map { value in
            value.hasPrefix(":") ? (value.hasSuffix(":") ? 2 : 1) : (value.hasSuffix(":") ? 3 : 0)
        }
        // Markdown allows rows to omit trailing cells.
        rows = rows.map { $0 + Array(repeating: "", count: markers.count - $0.count) }
        return Self(cells: rows, alignment: alignment)
    }

    var markdown: String {
        var rows = cells
        rows.insert(alignment.map { Self.separators[$0] }, at: 1)
        return rows.map { row in
            let values = row.map { value in
                value.split(whereSeparator: \.isNewline).joined(separator: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
            }
            return "| " + values.joined(separator: " | ") + " |"
        }.joined(separator: "\n")
    }
}
