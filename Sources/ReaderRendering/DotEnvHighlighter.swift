import AppKit

/// Color dotenv assignments without evaluating variables or reading the environment.
@MainActor
enum DotEnvHighlighter {
    // Capture export, key, separator, value and trailing comment. Quoted values
    // may span lines. An escaped hash stays part of an unquoted value.
    private static let assignment = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:(?:(export)[ \t]+)?([A-Za-z_][\w.-]*)[ \t]*(=|:(?=[ \t]))[ \t]*"#
            + #"("(?:(?:\\[\s\S])|[^"\\])*+"|'[^']*+'|`[^`]*+`|(?:\\[^\r\n]|[^#\\\r\n])*+)"#
            + #"[ \t]*)?(#[^\r\n]*)?"#)
    private static let reference = try! NSRegularExpression(
        pattern: #"\\[^\r\n]|\$(?:[a-zA-Z_]\w*|\{[a-zA-Z_]\w*(?::?[-+?][^}\r\n]*)?\})"#)
    private static let literal = try! NSRegularExpression(
        pattern: #"(?i)^(?:true|false|null|[+-]?\d+(?:\.\d+)?)[ \t]*$"#)

    static func highlight(_ text: NSMutableAttributedString, range: NSRange) {
        let source = text.mutableString.substring(with: range)
        let raw = source as NSString
        func paint(_ token: NSRange, _ ink: CodeHighlighter.Ink) {
            guard token.location != NSNotFound, token.length > 0 else { return }
            text.addAttribute(
                .foregroundColor, value: CodeHighlighter.Ink.colors[ink]!,
                range: NSRange(location: range.location + token.location, length: token.length))
        }
        let block = NSRange(location: 0, length: raw.length)
        assignment.enumerateMatches(in: source, range: block) { match, _, _ in
            guard let match else { return }
            paint(match.range(at: 1), .keyword)
            paint(match.range(at: 2), .field)
            paint(match.range(at: 5), .comment)
            let value = match.range(at: 4)
            guard value.length > 0 else { return }
            if literal.firstMatch(in: source, range: value) != nil {
                paint(value, .number)
                return
            }
            paint(value, .string)
            guard raw.character(at: value.location) != 39 else { return }  // Single quotes are literal.
            reference.enumerateMatches(in: source, range: value) { variable, _, _ in
                guard let token = variable?.range, raw.character(at: token.location) == 36 else { return }
                paint(token, .type)
            }
        }
    }
}
