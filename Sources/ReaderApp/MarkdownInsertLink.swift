import Foundation

struct MarkdownInsertLink {
    var label: String
    var address: String
    var image: Bool

    var title = ""

    // Keep the author's escaping, angle brackets and quote style for unchanged fields.
    private struct Field {
        let value: String
        let source: String
    }
    private var originalLabel: Field?
    private var originalAddress: Field?
    private var originalTitle: Field?

    init(label: String, address: String, image: Bool) {
        self.label = label
        self.address = address
        self.image = image
    }

    static func selected(_ text: String, image: Bool) -> Self? {
        var rest = text[...]
        guard let link = consume(&rest, image: image), rest.isEmpty else { return nil }
        return link
    }

    /// Consume one single-line inline link. A second link or adjacent punctuation
    /// stays outside its replacement range, even when the URL contains parentheses.
    static func consume(_ rest: inout Substring, image: Bool) -> Self? {
        let opening = image ? "![" : "["
        guard rest.hasPrefix(opening) else { return nil }
        rest = rest.dropFirst(opening.count)
        func field(ending: Character, invalid: Character, escapes: String) -> Field? {
            let start = rest
            var value = ""
            while let c = rest.popFirst() {
                if c == ending {
                    return Field(value: value, source: String(start[..<rest.startIndex].dropLast()))
                }
                if c == invalid || c.isNewline { return nil }
                if c == "\\", let next = rest.first, escapes.contains(next) {
                    value.append(rest.removeFirst())
                } else {
                    value.append(c)
                }
            }
            return nil
        }
        guard let label = field(ending: "]", invalid: "[", escapes: #"\[]|"#),
            rest.popFirst() == "("
        else { return nil }
        let target = rest
        rest = rest.drop(while: { $0 == " " || $0 == "\t" })
        let address: String
        if rest.first == "<" {
            rest.removeFirst()
            guard let path = field(ending: ">", invalid: "<", escapes: #"\<>"#) else { return nil }
            address = path.value
        } else {
            var depth = 0
            var value = ""
            while let c = rest.first, !c.isWhitespace {
                if c == ")" && depth == 0 { break }
                rest.removeFirst()
                if c == "(" { depth += 1 }
                if c == ")" { depth -= 1 }
                if c == "\\", let next = rest.first, #"\()"#.contains(next) {
                    value.append(rest.removeFirst())
                } else {
                    value.append(c)
                }
            }
            guard depth == 0 else { return nil }
            address = value
        }
        guard destination(address, image: image) != nil else { return nil }
        var link = Self(label: label.value, address: address, image: image)
        link.originalLabel = label
        link.originalAddress = Field(value: address, source: String(target[..<rest.startIndex]))
        let suffix = rest
        rest = rest.drop(while: { $0 == " " || $0 == "\t" })
        if rest.first != ")" {
            guard rest.startIndex != suffix.startIndex, let quote = rest.popFirst(), "\"'(".contains(quote),
                let title = field(ending: quote == "(" ? ")" : quote, invalid: quote, escapes: "\\\"'()|")
            else { return nil }
            link.title = title.value
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
        }
        link.originalTitle = Field(value: link.title, source: String(suffix[..<rest.startIndex]))
        guard rest.popFirst() == ")" else { return nil }
        return link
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
        func escaped(_ value: String, label: Bool) -> String {
            var result = ""
            var rest = value[...]
            while let c = rest.popFirst() {
                if c.isNewline {
                    result.append(" ")
                    continue
                }
                if c == "\\", label, let next = rest.first, "*_~$!#<>`".contains(next) {
                    // The label field retains inline Markdown, including escaped emphasis.
                    result.append(c)
                    result.append(rest.removeFirst())
                    continue
                }
                if c == "\\" || c == "|" || (label ? "[]".contains(c) : c == "\"") { result.append("\\") }
                result.append(c)
            }
            return result
        }
        let display = !image && label.isEmpty ? address : label
        let text =
            originalLabel.flatMap { $0.value.utf8.elementsEqual(label.utf8) ? $0.source : nil }
            ?? escaped(display, label: true)
        let target =
            originalAddress.flatMap { $0.value.utf8.elementsEqual(address.utf8) ? $0.source : nil }
            ?? url.absoluteString
        let suffix =
            originalTitle.flatMap { $0.value.utf8.elementsEqual(title.utf8) ? $0.source : nil }
            ?? (title.isEmpty ? "" : " \"" + escaped(title, label: false) + "\"")
        return (image ? "!" : "") + "[\(text)](\(target)\(suffix))"
    }
}
