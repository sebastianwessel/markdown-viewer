import CryptoKit
import Foundation
import ReaderRendering

/// Only the reader assigns numbers and offsets. A provider may qualify a quote
/// with an approved source number, never a path, revision, URL or text offset.
struct AssistantEvidence: Equatable, Sendable {
    let number: Int
    let quote: String
    /// UTF-16 offsets in the original source, including for a subset of Git hunks.
    let sourceRange: NSRange
    /// UTF-16 offsets in the cleaned answer, before transcript styling.
    let markerRange: NSRange
    var projectRevision: SHA256.Digest?

    // Codex can quote consecutive source lines. Consume a closed
    // quote as one token, stopping before a nested marker or a code fence.
    // Recover unclosed markers on their own line. Tolerate spacing,
    // upper case and omitted closing brackets without exposing control text.
    // The local model also returns [[excerpt:quote]] or [cite:quote]. Exclude Markdown link labels.
    private static let tokens = try? NSRegularExpression(
        pattern:
            #"(?im)^ {0,3}(`{3,}|~{3,})[^\r\n]*|`[^`\r\n]*`|\[\[\h*(?:cite|excerpt)\h*:\h*((?:(?!\[\[|\]\](?!\])|^ {0,3}(?:```|~~~))[\s\S])*+(?=\]\](?!\]))|[^\r\n]*?)(?:\]\](?!\])|(?=\R|\z))|(?<!\[)\[\h*cite\h*:\h*([^\]\r\n]*)\](?![\](\[])"#
    )

    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:;!?"))

    static func parse(
        _ reply: String, in context: String, originalPatch: String? = nil,
        allowedRanges: [NSRange]? = nil, requireAllCitations: Bool = false, project: AssistantProject? = nil
    ) -> (
        answer: String, evidence: [Self]
    ) {
        if let project {
            guard originalPatch == nil, project.source.utf8.elementsEqual(context.utf8), project.current else {
                return ("", [])
            }
        }
        guard reply.contains("["), let tokens else { return (reply, []) }

        let source = (originalPatch ?? context) as NSString
        let text = reply as NSString
        let result = NSMutableString()
        var evidence: [Self] = []
        var cursor = 0
        var fence: String?
        var attempts = 0
        // Cache by literal UTF-8 bytes. Canonically equivalent strings can
        // refer to different source ranges. A miss is safe to cache too.
        var resolved = [Data: NSRange]()
        func resolve(_ excerpt: String) -> NSRange? {
            let key = Data(excerpt.utf8)
            if let range = resolved[key] { return range.location == NSNotFound ? nil : range }
            let range = citationRange(excerpt, in: source, context: originalPatch ?? context, project: project)
            resolved[key] = range ?? NSRange(location: NSNotFound, length: 0)
            return range
        }

        // Stream tokens to bound temporary storage even for multi-megabyte replies.
        tokens.enumerateMatches(in: reply, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            if Task.isCancelled {
                stop.pointee = true
                return
            }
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
            guard NSMaxRange(quote) + (single ? 1 : 2) == cursor,
                let range = resolve(text.substring(with: quote)),
                allowedRanges?.contains(where: { NSIntersectionRange($0, range) == range }) != false,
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
                Self(
                    number: number, quote: source.substring(with: range), sourceRange: range, markerRange: mark,
                    projectRevision: project?.revision))
        }

        // In Explore a bad citation must not silently disappear and leave
        // a claim looking supported by a different, valid citation.
        if requireAllCitations, attempts != evidence.count { return ("", []) }
        guard cursor != 0 else { return (reply, []) }
        result.append(text.substring(from: cursor))
        let answer = result as String
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (assistantString("No answer could be verified. Try asking about a specific passage."), [])
        }
        return (answer, evidence)
    }

    /// Validate each visible point against its own excerpts. This checks
    /// addresses and literal quantities, not the model's interpretation.
    static func groundedLines(_ answer: String, evidence: [Self], passages: [NSRange] = []) -> Bool {
        guard !evidence.isEmpty else { return false }
        var remaining = evidence[...]
        let text = answer as NSString
        var start = 0
        var hasClaim = false
        while start < text.length {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            let references = remaining.prefix { $0.markerRange.location < NSMaxRange(line) }
            remaining = remaining.dropFirst(references.count)
            guard references.allSatisfy({ NSIntersectionRange($0.markerRange, line) == $0.markerRange }) else {
                return false
            }
            let body = NSMutableString(string: text.substring(with: line))
            for item in references.reversed() {
                let offset = item.markerRange.location - start
                body.replaceCharacters(in: NSRange(location: offset, length: item.markerRange.length), with: " ")
            }
            start = NSMaxRange(line)
            let claim = (body as String).trimmingCharacters(in: .whitespacesAndNewlines)
            if claim.isEmpty && references.isEmpty { continue }
            // A final clarification can ask for a decision about the cited
            // alternatives. It must not introduce a new quantity.
            if references.isEmpty, hasClaim, let last = claim.last, "?？؟".contains(last),
                !claim.dropLast().contains(where: { $0.isNumber || ".!?。！？؟".contains($0) }),
                text.substring(from: start).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return true
            }
            guard let last = references.last,
                supports(claim, references: Array(references), passages: passages)
            else { return false }
            // A valid marker earlier on the same line cannot vouch for a
            // subsequent, uncited sentence. Allow punctuation after it.
            let end = NSMaxRange(last.markerRange)
            let tail = text.substring(with: NSRange(location: end, length: start - end))
            guard !tail.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
            hasClaim = true
        }
        return hasClaim && remaining.isEmpty
    }

    static func supports(_ claim: String, references: [Self], passages: [NSRange]) -> Bool {
        guard !references.isEmpty, claim.contains(where: { $0.isLetter || $0.isNumber }),
            !claim.contains(#/\[\s*\d+\s*\]/#)
        else { return false }
        return PassageFacts.supportsQuantities(in: claim, excerpts: references.map(\.quote))
            || supportsDefinedDuration(claim, references: references, passages: passages)
    }

    /// Keep a definition and a value together only when both passages were
    /// quoted in full. Unrelated candidates do not change this pair.
    private static func supportsDefinedDuration(_ claim: String, references: [Self], passages: [NSRange]) -> Bool {
        guard references.count == 2, references[0].sourceRange != references[1].sourceRange,
            references.allSatisfy({ passages.contains($0.sourceRange) })
        else { return false }
        let quotes = references.map(\.quote)
        return PassageFacts.supportsDefinedDuration(claim, value: quotes[0], definition: quotes[1])
            || PassageFacts.supportsDefinedDuration(claim, value: quotes[1], definition: quotes[0])
    }

    private static func isSeparator(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return separators.contains(scalar)
    }

    /// Numbered sources are constructed by AssistantProject. Match only inside
    /// that exact slice. An invalid number or a second match in the same source
    /// must never fall back to a different file.
    private static func citationRange(
        _ excerpt: String, in source: NSString, context: String, project: AssistantProject?
    ) -> NSRange? {
        guard let project else { return uniqueRange(of: excerpt, in: source, context: context) }
        guard let marker = excerpt.prefixMatch(of: #/^@([0-9]+)\h*\|\h*/#) else {
            guard let match = uniqueRange(of: excerpt, in: source, context: context),
                project.files.contains(where: { NSIntersectionRange($0.range, match) == match })
            else { return nil }
            return match
        }
        guard let number = Int(marker.1), number > 0, number <= project.files.count else { return nil }
        let scope = project.files[number - 1].range
        let quote = excerpt[marker.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard quote.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        let match = source.range(of: quote, options: .literal, range: scope)
        guard match.location != NSNotFound,
            match == source.range(of: quote, options: [.literal, .backwards], range: scope),
            let span = Range(match, in: context), context[span].utf8.elementsEqual(quote.utf8)
        else { return nil }
        return match
    }

    private static func uniqueRange(of excerpt: String, in source: NSString, context: String) -> NSRange? {
        let quote = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, quote.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        if let range = source.uniqueRange(of: quote), Range(range, in: context) != nil { return range }
        // A model can return a Markdown heading as a label on a single
        // line. Accept only the exact heading and immediately following
        // source line, and keep the original separator in the approved span.
        if quote.hasPrefix("#"), let separator = quote.firstRange(of: #/[:：]\h+/#),
            source.range(of: quote, options: .literal).location == NSNotFound
        {
            let heading = String(quote[..<separator.lowerBound])
            let body = String(quote[separator.upperBound...])
            guard heading.wholeMatch(of: #/[#]{1,6}\h+\S[^\r\n]*/#) != nil,
                body.rangeOfCharacter(from: .alphanumerics) != nil,
                let line = source.uniqueRange(of: body), Range(line, in: context) != nil
            else { return nil }
            let full = source.lineRange(for: line)
            guard full.location == line.location, full.location > 0,
                source.substring(with: full).trimmingCharacters(in: .newlines).utf8.elementsEqual(body.utf8)
            else { return nil }
            let prior = source.lineRange(for: NSRange(location: full.location - 1, length: 1))
            guard source.substring(with: prior).trimmingCharacters(in: .newlines).utf8.elementsEqual(heading.utf8)
            else { return nil }
            return NSUnionRange(prior, line)
        }
        // Some assistants wrap verbatim evidence in the UI language's
        // quotation marks. Never strip a pair that appears in the source.
        guard source.range(of: quote, options: .literal).location == NSNotFound,
            let first = quote.first, let last = quote.last,
            ["“”", "„“", "«»", "「」", "‘’", "\"\""].contains(String(first) + String(last))
        else { return nil }
        let inner = String(quote.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard inner.rangeOfCharacter(from: .alphanumerics) != nil,
            let range = source.uniqueRange(of: inner), Range(range, in: context) != nil
        else { return nil }
        return range
    }
}
