import Foundation
import ReaderRendering

/// Only the reader assigns numbers and offsets. A provider can suggest a quote
/// but cannot choose a document, revision, URL or navigation target.
struct AssistantEvidence: Equatable, Sendable {
    let number: Int
    let quote: String
    /// UTF-16 offsets in the original source, including for a subset of Git hunks.
    let sourceRange: NSRange
    /// UTF-16 offsets in the cleaned answer, before transcript styling.
    let markerRange: NSRange

    // Codex can quote consecutive source lines. Consume a closed, bounded
    // quote as one token, stopping before a nested marker or a code fence.
    // Recover unclosed markers on their own line. Tolerate spacing,
    // upper case and omitted closing brackets without exposing control text.
    // The local model also returns [[excerpt:quote]] or [cite:quote]. Exclude Markdown link labels.
    private static let tokens = try? NSRegularExpression(
        pattern:
            #"(?im)^ {0,3}(`{3,}|~{3,})[^\r\n]*|`[^`\r\n]*`|\[\[\h*(?:cite|excerpt)\h*:\h*((?:(?!\[\[|\]\](?!\])|^ {0,3}(?:```|~~~))[\s\S]){0,1024}(?=\]\](?!\]))|[^\r\n]*?)(?:\]\](?!\])|(?=\R|\z))|(?<!\[)\[\h*cite\h*:\h*([^\]\r\n]*)\](?![\](\[])"#
    )

    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:;!?"))

    static func parse(_ reply: String, in context: String, originalPatch: String? = nil, analysis: Bool = false) -> (
        answer: String, evidence: [Self]
    ) {
        guard reply.contains("["), let tokens else { return (reply, []) }

        let source = (originalPatch ?? context) as NSString
        let text = reply as NSString
        let result = NSMutableString()
        var evidence: [Self] = []
        var cursor = 0
        var fence: String?
        var attempts = 0

        // Stream tokens to bound temporary storage even for multi-megabyte replies.
        tokens.enumerateMatches(in: reply, range: NSRange(location: 0, length: text.length)) { match, _, _ in
            guard let match else { return }
            if match.range(at: 1).location != NSNotFound {
                let delimiter = text.substring(with: match.range(at: 1))
                if let current = fence {
                    if delimiter.hasPrefix(current) { fence = nil }
                } else {
                    fence = delimiter
                }
                return
            }
            let single = match.range(at: 3).location != NSNotFound
            let quote = match.range(at: single ? 3 : 2)
            guard fence == nil, quote.location != NSNotFound else { return }
            let prefix = NSRange(location: cursor, length: match.range.location - cursor)
            cursor = NSMaxRange(match.range)
            attempts += 1
            guard evidence.count < (analysis ? 24 : 6), attempts <= (analysis ? 48 : 12), quote.length <= 1024,
                NSMaxRange(quote) + (single ? 1 : 2) == cursor,
                let range = uniqueRange(of: text.substring(with: quote), in: source, context: originalPatch ?? context),
                originalPatch == nil || context.range(of: source.substring(with: range), options: .literal) != nil
            else {
                // Remove the space before a discarded marker without joining words.
                let leading = text.substring(with: prefix)
                if leading.last == " ", cursor == text.length || isSeparator(text.character(at: cursor)) {
                    result.append(String(leading.dropLast()))
                } else {
                    result.append(leading)
                }
                return
            }

            result.append(text.substring(with: prefix))
            let number = evidence.count + 1
            let marker = "[\(number)]"
            let mark = NSRange(location: result.length, length: marker.utf16.count)
            result.append(marker)
            evidence.append(
                Self(number: number, quote: source.substring(with: range), sourceRange: range, markerRange: mark))
        }

        guard cursor != 0 else { return (reply, []) }
        result.append(text.substring(from: cursor))
        let answer = result as String
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (assistantString("No answer could be verified. Try asking about a specific passage."), [])
        }
        return (answer, evidence)
    }

    private static func isSeparator(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return separators.contains(scalar)
    }

    private static func uniqueRange(of excerpt: String, in source: NSString, context: String) -> NSRange? {
        guard excerpt.utf8.count <= 1024 else { return nil }
        let quote = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, quote.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        guard let range = source.uniqueRange(of: quote), Range(range, in: context) != nil else { return nil }
        return range
    }
}
