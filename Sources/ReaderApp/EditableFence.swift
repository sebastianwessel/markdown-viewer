import Foundation

/// A single, closed Markdown fence. The text editor owns the body, while
/// the document keeps the original marker, info string and line endings.
struct EditableFence {
    let opening: String
    private let remainder: String
    private let closing: String
    let body: String
    let newline: String
    let info: String
    private let marker: Character
    private let length: Int

    init?(_ source: String) {
        guard let first = source.firstIndex(where: \.isNewline),
            let last = source.lastIndex(where: \.isNewline),
            let marker = source.first, marker == "`" || marker == "~"
        else { return nil }
        let opening = source[..<first]
        let count = opening.prefix(while: { $0 == marker }).count
        let closing = source[source.index(after: last)...]
        let trimmed = closing.trimmingCharacters(in: .whitespaces)
        guard count >= 3, trimmed.count >= count, trimmed.allSatisfy({ $0 == marker }) else { return nil }
        remainder = String(source[first...])
        self.marker = marker
        length = count
        self.opening = String(opening)
        self.closing = String(closing)
        newline = String(source[first])
        info = opening.dropFirst(count).trimmingCharacters(in: .whitespaces)
        body = first == last ? "" : String(source[source.index(after: first)..<last])
        guard Self.longestCloser(in: body, marker: marker) < count else { return nil }
    }

    init(newline: String) {
        marker = "`"
        length = 3
        opening = "```"
        closing = opening
        self.newline = newline
        body = ""
        info = ""
        remainder = newline + closing
    }

    private static func longestCloser(in source: String, marker: Character) -> Int {
        source.split(whereSeparator: \.isNewline).reduce(0) { result, line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.allSatisfy({ $0 == marker }) ? max(result, trimmed.count) : result
        }
    }

    func replacingBody(_ code: String, info newInfo: String) -> String? {
        guard !newInfo.contains(where: \.isNewline), marker != "`" || !newInfo.contains(marker) else { return nil }
        let gap = newInfo.first == marker ? " " : ""
        let start = newInfo == info ? opening : String(opening.prefix(length)) + gap + newInfo
        if body.utf8.elementsEqual(code.utf8) { return start + remainder }
        let extra = max(0, Self.longestCloser(in: code, marker: marker) + 1 - length)
        let padding = String(repeating: marker, count: extra)
        var end = closing
        if let position = end.firstIndex(of: marker) { end.insert(contentsOf: padding, at: position) }
        let content = code.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(
            separator: newline)
        return padding + start + newline + content + newline + end
    }
}
