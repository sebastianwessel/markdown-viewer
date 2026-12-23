import AppKit
import ReaderRendering
import SwiftUI

/// A display-only projection of an admitted snapshot. Never read a file, resolve a link,
/// or change the range used for navigation and sharing to obtain surrounding context.
@MainActor
struct EvidenceExcerpt {
    let line: Int
    let before: AttributedString
    let marked: AttributedString
    let after: AttributedString

    init?(_ passage: RelatedPassage, expanded: Bool, focus: NSRange? = nil) {
        let span = passage.range
        guard span.location >= 0, span.length > 0, span.location < passage.bytes.count,
            span.length <= passage.bytes.count - span.location,
            let source = String(data: passage.bytes, encoding: .utf8), let range = Self.exactRange(span, in: source),
            source[range].utf8.elementsEqual(passage.quote.utf8)
        else { return nil }

        // A pin can be a few words inside the complete instruction shown in Sources.
        // Match the exact range, including when those words occur twice.
        let mark: Range<String.Index>
        if let focus {
            guard focus.location >= span.location, focus.location < NSMaxRange(span),
                focus.length > 0, focus.length <= NSMaxRange(span) - focus.location,
                let selected = Self.exactRange(focus, in: source)
            else { return nil }
            mark = selected
        } else {
            mark = range
        }
        let prefix = source[..<mark.lowerBound]
        line = passage.sourceLine ?? (1 + prefix.lazy.filter(\.isNewline).count)
        let diagram = ReaderMedia.isMermaidFile(passage.url)
        let limit = expanded ? 440 : 132
        let preceding = prefix.suffix(limit + 1)
        let following = source[mark.upperBound...].prefix(limit + 1)
        before = Self.context(preceding, before: true, limit: limit, diagram: diagram)
        after = Self.context(following, before: false, limit: limit, diagram: diagram)
        let quote = source[mark]
        let snippet = quote.prefix(expanded ? 4096 : 480)
        marked = Self.render(String(snippet) + (snippet.endIndex == mark.upperBound ? "" : "…"), literal: diagram)
    }

    // Foundation can represent a position between the two UTF-16 halves of an emoji.
    // Slicing there may silently include the full character instead of failing.
    private static func exactRange(_ span: NSRange, in source: String) -> Range<String.Index>? {
        guard let range = Range(span, in: source), range.lowerBound.samePosition(in: source) != nil,
            range.upperBound.samePosition(in: source) != nil
        else { return nil }
        return range
    }

    private static func context(_ text: Substring, before: Bool, limit: Int, diagram: Bool) -> AttributedString {
        let lines = text.split(whereSeparator: \.isNewline)
        let candidates = before ? Array(lines.reversed()) : lines
        for line in candidates {
            let raw = line.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            // Do not mix a different section into the quoted instruction. The containing
            // heading is shown once in the paper header.
            if !diagram && (raw.hasPrefix("#") || raw.hasPrefix("```") || raw.hasPrefix("~~~") || raw == "---") {
                break
            }
            if raw.contains("|"), raw.allSatisfy({ "|: -".contains($0) }) { continue }
            let clipped =
                text.count > limit && (before ? line.startIndex == text.startIndex : line.endIndex == text.endIndex)
            let excerpt = before ? String(raw.suffix(limit)) : String(raw.prefix(limit))
            return render((before && clipped ? "…" : "") + excerpt + (!before && clipped ? "…" : ""), literal: diagram)
        }
        return AttributedString()
    }

    /// Reuse the text-only renderer. Copy only its font traits and strike-through.
    /// A single Markdown list item parsed in isolation otherwise starts again at 1.
    private static func render(_ raw: String, literal: Bool) -> AttributedString {
        if literal {
            var code = AttributedString(raw)
            code.inlinePresentationIntent = .code
            return code
        }
        let ordinal = raw.prefix(while: { $0.isNumber })
        let ordered = !ordinal.isEmpty && raw.dropFirst(ordinal.count).hasPrefix(". ")
        let prefix = ordered ? String(ordinal) + ". " : ""
        let body = String(raw.dropFirst(prefix.count))
        if body.contains("]("),
            var inline = try? AttributedString(
                markdown: body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )
        {
            // Show the label, never a live link or image in the preview.
            inline.link = nil
            inline.imageURL = nil
            return AttributedString(prefix) + inline
        }
        let original = NSAttributedString(string: body)
        let rendered = AssistantMarkdown.render(original)
        var result = AttributedString(prefix)
        rendered.enumerateAttributes(in: NSRange(location: 0, length: rendered.length)) { attributes, range, _ in
            var run = AttributedString((rendered.string as NSString).substring(with: range))
            var traits: InlinePresentationIntent = []
            if let font = attributes[.font] as? NSFont {
                if font.isFixedPitch { traits.insert(.code) }
                if font.fontDescriptor.symbolicTraits.contains(.italic) { traits.insert(.emphasized) }
                if font.fontDescriptor.symbolicTraits.contains(.bold) || NSFontManager.shared.weight(of: font) >= 7 {
                    traits.insert(.stronglyEmphasized)
                }
            }
            if attributes[.strikethroughStyle] != nil { traits.insert(.strikethrough) }
            run.inlinePresentationIntent = traits
            result.append(run)
        }
        return result
    }

    /// Accent the differing span of near-identical lines. Underline the whole number
    /// in "10" vs "20", even though both end in the same character.
    func highlight(comparedWith other: Self?, dark: Bool) -> AttributedString {
        var result = marked
        result.backgroundColor = dark ? Color.yellow.opacity(0.30) : Color.yellow.opacity(0.56)
        guard let other else { return result }
        let here = marked.characters
        let there = other.marked.characters
        let prefix = zip(here, there).prefix(while: ==).count
        let suffix = zip(here.dropFirst(prefix).reversed(), there.dropFirst(prefix).reversed()).prefix(while: ==).count
        guard prefix + suffix >= max(here.count, there.count) / 2, prefix + suffix < here.count else { return result }
        var start = here.index(here.startIndex, offsetBy: prefix)
        var end = here.index(here.endIndex, offsetBy: -suffix)
        if here[start].isNumber {
            while start > here.startIndex && here[here.index(before: start)].isNumber { here.formIndex(before: &start) }
        }
        if here[here.index(before: end)].isNumber {
            while end < here.endIndex && here[end].isNumber { here.formIndex(after: &end) }
        }
        result[start..<end].underlineStyle = .single
        return result
    }
}
