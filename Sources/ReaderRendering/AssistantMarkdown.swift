import AppKit

/// Text-only projection for untrusted replies. Foundation parses the syntax, but
/// only our own attributes enter TextKit. Never resolve a URL or attach media.
@MainActor
package enum AssistantMarkdown {
    private typealias Attributes = [NSAttributedString.Key: Any]
    private static let syntax = CharacterSet(charactersIn: "*_`#->~|+[.)")
    /// Only these can open nested or repeated spans. Ordinary punctuation and
    /// list items cost little to format, up to the total size and line limits.
    private static let spans = CharacterSet(charactersIn: "*_>[`")
    private static let maximumLines = 4096
    /// Parsing time grows with the square of a table's width.
    private static let maximumCells = 4096

    package static func render(_ original: NSAttributedString, size: CGFloat = 14) -> NSAttributedString {
        let source = original.string
        // Bound work on the main thread, including pathological nesting. Plain
        // text keeps the whole reply selectable and its verified markers intact.
        guard source.utf8.count <= 64 * 1024,
            source.rangeOfCharacter(from: syntax) != nil,
            source.unicodeScalars.lazy.filter({ spans.contains($0) }).prefix(1024).count < 1024,
            source.utf8.lazy.filter({ $0 == 10 || $0 == 13 }).prefix(maximumLines).count < maximumLines,
            source.utf8.lazy.filter({ $0 == UInt8(ascii: "|") }).prefix(maximumCells).count < maximumCells,
            let parsed = try? AttributedString(markdown: source, options: .init(appliesSourcePositionAttributes: true)),
            !parsed.characters.isEmpty
        else { return original }

        var markers = Set<NSRange>()
        original.enumerateAttribute(.link, in: NSRange(location: 0, length: original.length)) { link, range, _ in
            if link != nil { markers.insert(range) }
        }
        let lines = MarkdownSourceLines(source)
        let result = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: size)
        var lastLine = 0
        var itemWidths: [Int: CGFloat] = [:]
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let block = MarkdownBlock(intent)
            let runs = parsed[range].runs
            let task =
                block.isListParagraph
                ? runs.first.flatMap { lines.taskMarker(in: $0, parsed: parsed, source: source) } : nil
            let style = paragraphStyle(for: block, task: task?.symbol, widths: &itemWidths, body: body)
            let attributes: Attributes = [
                .paragraphStyle: style.paragraph, .font: body,
                .foregroundColor: block.quoteDepth > 0 ? NSColor.secondaryLabelColor : NSColor.textColor,
            ]
            if result.length > 0 {
                if let column = block.cell, column > 0 {
                    result.append(NSAttributedString(string: "  ·  ", attributes: attributes))
                } else {
                    result.append(NSAttributedString(string: "\n"))
                    if let line = runs.first?.markdownSourcePosition?.startLine, lastLine > 0, line > lastLine + 1 {
                        result.append(
                            NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 5)]))
                    }
                }
            }

            if let marker = style.marker { result.append(NSAttributedString(string: marker, attributes: attributes)) }
            let blockStart = result.length
            var prefix = task?.prefixLength ?? 0
            var isShortcut = task?.separateSpace == true
            for run in runs {
                let position = run.markdownSourcePosition
                if let line = position?.endLine, line > 0 { lastLine = line }
                var text = literal(for: run, in: parsed, code: block.code)
                if isShortcut {
                    // A [x]: definition turned the marker into a link of its own.
                    isShortcut = false
                    continue
                }
                if task?.separateSpace == true, prefix == 1 { prefix = text.first?.isWhitespace == true ? 1 : 0 }
                let skipped = String(text.prefix(prefix))
                text.removeFirst(skipped.count)
                prefix = 0
                let start = result.length
                // Repeated reference links can expand a short answer many times.
                guard start + text.utf16.count <= 64 * 1024 else { return original }
                let styled = styling(attributes, inline: run.inlinePresentationIntent ?? [], block: block, size: size)
                result.append(NSAttributedString(string: text, attributes: styled))

                // Match original UTF-16 offsets, never a repeated "[1]" in the
                // rendered reply. Ambiguous source maps keep the plain answer.
                guard !markers.isEmpty, text.contains("["), let position,
                    let raw = MarkdownSourceLines.range(position, in: lines.rows),
                    source.utf8[raw].elementsEqual((skipped + text).utf8)
                else { continue }
                var span = NSRange(raw, in: source)
                span = NSRange((span.location + skipped.utf16.count)..<span.upperBound)
                for marker in markers where NSIntersectionRange(marker, span) == marker {
                    let target = NSRange(location: start + marker.location - span.location, length: marker.length)
                    for key in [NSAttributedString.Key.link, .toolTip, .font] {
                        if let value = original.attribute(key, at: marker.location, effectiveRange: nil) {
                            result.addAttribute(key, value: value, range: target)
                        }
                    }
                    markers.remove(marker)
                }
            }
            if let language = block.language {
                CodeHighlighter.highlight(result, range: NSRange(blockStart..<result.length), language: language)
            }
        }
        return markers.isEmpty && result.length > 0 ? result : original
    }

    private static func paragraphStyle(
        for block: MarkdownBlock, task: String?, widths: inout [Int: CGFloat], body: NSFont
    ) -> (
        paragraph: NSParagraphStyle, marker: String?
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = block.listDepth > 0 ? 3 : 2
        let depth = max(block.listDepth - 1, 0) + block.quoteDepth
        paragraph.firstLineHeadIndent = CGFloat(min(depth, 4)) * 16
        paragraph.headIndent = paragraph.firstLineHeadIndent
        guard let item = block.listItem, block.cell == nil || block.cell == 0 else { return (paragraph, nil) }
        if let width = widths[item.identity] {
            paragraph.headIndent += width
            paragraph.firstLineHeadIndent = paragraph.headIndent
            return (paragraph, nil)
        }
        let bullet = task ?? (block.listDepth > 1 ? "◦" : "•")
        let prefix = block.ordered ? "\(item.ordinal). " + (task.map { $0 + " " } ?? "") : bullet + " "
        let width = ceil((prefix as NSString).size(withAttributes: [.font: body]).width)
        widths[item.identity] = width
        paragraph.headIndent += width
        return (paragraph, prefix)
    }

    private static func styling(
        _ base: Attributes, inline: InlinePresentationIntent, block: MarkdownBlock, size: CGFloat
    )
        -> Attributes
    {
        var attributes = base
        let mono = block.code || inline.contains(.code)
        let bold = block.heading != nil || inline.contains(.stronglyEmphasized) || block.tableHeader
        let heading: CGFloat = block.heading.map { $0 == 1 ? 4 : $0 == 2 ? 3 : 2 } ?? 0
        var font =
            mono
            ? NSFont.monospacedSystemFont(ofSize: size - 1.5, weight: .regular)
            : NSFont.systemFont(ofSize: size + heading, weight: bold ? .semibold : .regular)
        if inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        attributes[.font] = font
        if mono { attributes[.backgroundColor] = ReaderTextStyle.codeBackground }
        if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return attributes
    }

    private static func literal(for run: AttributedString.Runs.Run, in parsed: AttributedString, code: Bool) -> String {
        let inline = run.inlinePresentationIntent ?? []
        if !inline.intersection([.softBreak, .lineBreak]).isEmpty { return "\n" }
        var text = String(parsed[run.range].characters)
        if let url = run.imageURL ?? run.link {
            // Show the actual destination so a label can't disguise it.
            if text == "\u{fffc}" { text = "" }
            if text != url.absoluteString {
                return (run.imageURL != nil ? "!" : "") + "[\(text)](\(url.absoluteString))"
            }
        } else if (code || inline.contains(.blockHTML)) && text.hasSuffix("\n") {
            text.removeLast()
        }
        return text
    }
}
