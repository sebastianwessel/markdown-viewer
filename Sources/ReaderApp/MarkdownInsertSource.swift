import Foundation

struct MarkdownInsertLink {
    var label: String
    var address: String
    var image: Bool

    static func selected(_ text: String, image: Bool) -> Self? {
        let prefix = image ? "![" : "["
        guard text.hasPrefix(prefix), text.hasSuffix(")") else { return nil }
        var body = text.dropFirst(prefix.count).dropLast()
        var label = ""
        while let character = body.popFirst() {
            if character == "]" {
                guard body.first == "(", !body.contains("](") else { return nil }
                let address = String(body.dropFirst())
                guard destination(address, image: image) != nil else { return nil }
                return Self(label: label, address: address, image: image)
            }
            if character == "\\", let next = body.first, #"\[]"#.contains(next) {
                label.append(body.removeFirst())
            } else {
                guard character != "[", !character.isNewline else { return nil }
                label.append(character)
            }
        }
        return nil
    }

    static func destination(_ raw: String, image: Bool) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil,
            !text.hasPrefix("~"), !text.hasPrefix("/"),
            let normalized = URL(string: text)?.absoluteString,
            let url = URL(
                string: normalized.replacingOccurrences(of: "(", with: "%28")
                    .replacingOccurrences(of: ")", with: "%29"))
        else { return nil }
        switch url.scheme?.lowercased() {
        case nil:
            guard url.host == nil, !url.path.hasPrefix("/") else { return nil }
            if image && (url.path.isEmpty || url.pathComponents.contains("..")) { return nil }
            return url
        case "https",
            "http" where !image:
            guard url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
            return url
        case "mailto" where !image && !url.path.isEmpty: return url
        default: return nil
        }
    }

    static func relativePath(of file: URL, from document: URL) -> String? {
        let root = document.deletingLastPathComponent().standardizedFileURL.pathComponents
        let target = file.standardizedFileURL.pathComponents
        guard target.starts(with: root), target.count > root.count else { return nil }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "%:()"))
        return target.dropFirst(root.count).joined(separator: "/").addingPercentEncoding(withAllowedCharacters: allowed)
    }

    var markdown: String? {
        guard let url = Self.destination(address, image: image) else { return nil }
        let title = !image && label.isEmpty ? address : label
        let escaped = title.split(whereSeparator: \.isNewline).joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return (image ? "!" : "") + "[\(escaped)](\(url.absoluteString))"
    }
}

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
        let lines = text.split(whereSeparator: \.isNewline)
        guard (2...(maxRows + 2)).contains(lines.count), lines[0].contains("|") else { return nil }
        var rows = lines.map { line -> [String] in
            var body = line.trimmingCharacters(in: .whitespaces)[...]
            if body.first == "|" { body.removeFirst() }
            var cells: [String] = []
            var cell = ""
            while let character = body.popFirst() {
                if character == "|" {
                    cells.append(cell.trimmingCharacters(in: .whitespaces))
                    cell = ""
                } else if character == "\\", body.first == "|" {
                    cell.append(body.removeFirst())
                } else {
                    cell.append(character)
                }
            }
            if !cell.isEmpty { cells.append(cell.trimmingCharacters(in: .whitespaces)) }
            return cells
        }
        let markers = rows.remove(at: 1)
        guard (1...maxColumns).contains(markers.count), rows.allSatisfy({ $0.count == markers.count }),
            markers.allSatisfy({ $0.range(of: "^:?-+:?$", options: .regularExpression) != nil })
        else { return nil }
        let alignment = markers.map { value in
            value.hasPrefix(":") ? (value.hasSuffix(":") ? 2 : 1) : (value.hasSuffix(":") ? 3 : 0)
        }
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
