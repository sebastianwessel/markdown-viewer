import AppKit

/// Interpret a small set of README elements only in runs identified as HTML by
/// the Markdown parser. Text in Markdown code, escapes and examples remains literal.
@MainActor
final class ReaderHTML {
    struct Image {
        let url: URL
        let alt: String
        let width: CGFloat?
        let height: CGFloat?
        let variants: [Bool: URL]
    }

    private struct Section {
        let open: Bool
        var marker: NSTextAttachment?
        var summaryStart: Int?
        var summary: NSRange?
        var bodyStart: Int?
    }

    /// An open block element. Inline and unclosed ones end with their Markdown block.
    private struct Element {
        let tag: String
        let inline: Bool
        var alignment: NSTextAlignment?
        var heading: Int?
        /// The next number of an ordered list.
        var ordinal: Int?
        var cells = 0
    }

    private nonisolated static let hidden: Set = ["script", "style", "iframe", "object"]
    private nonisolated static let headings: Set = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private nonisolated static let blocks: Set = headings.union([
        "ul", "ol", "li", "table", "thead", "tbody", "tfoot", "caption", "tr", "td", "th", "center", "blockquote",
        "pre",
        "dl", "dt", "dd", "section", "article", "header", "footer", "main", "nav", "aside", "figure", "figcaption",
        "address",
    ])
    /// Whitespace separates words inside these elements, but never lines.
    private static let flowing = headings.union(["ul", "ol", "table"])
    private static let maximumDepth = 256

    private static let tags = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?(?:-->|\z)|</?[A-Za-z][A-Za-z0-9:-]*(?:[^<>"']|"[^"]*"|'[^']*')*>"#)
    private nonisolated static let tagParts = try! NSRegularExpression(pattern: #"^<(/?)([\w:-]+)"#)
    private static let attributes = try! NSRegularExpression(
        pattern: #"\s+([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+)))?"#)
    private var formats: [String] = []
    private var link: URL?
    private var pictureSources: [Bool: URL]?
    private var elements: [Element] = []
    /// A list marker waits for the item's first content, which can be Markdown.
    private var marker: String?
    private var markerStyle: NSParagraphStyle?
    private var ignored: String?
    private var unclosed: Set<String> = []
    private var sections: [Section] = []
    private(set) var disclosures: [ReaderDisclosure] = []
    private(set) var anchors: [String: NSRange] = [:]
    var hidesContent: Bool { ignored != nil }

    /// An inline tag that hides or separates text only when it is balanced.
    nonisolated static func pairedTag(_ html: String) -> (name: String, closing: Bool, hides: Bool)? {
        let token = html as NSString
        guard let parts = tagParts.firstMatch(in: html, range: NSRange(location: 0, length: token.length)) else {
            return nil
        }
        let name = token.substring(with: parts.range(at: 2)).lowercased()
        let hides = hidden.contains(name)
        return hides || blocks.contains(name) ? (name, parts.range(at: 1).length > 0, hides) : nil
    }

    /// A tag in prose, such as `List<Object>`, must never affect later blocks.
    func endBlock() {
        ignored = nil
        unclosed = []
        markerStyle = nil
        elements.removeAll(where: \.inline)
    }

    func styled(_ base: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        guard !formats.isEmpty || link != nil || !elements.isEmpty else { return base }
        var result = base
        var font = (base[.font] as? NSFont) ?? NSFont.systemFont(ofSize: 16)
        if !elements.isEmpty { result[.paragraphStyle] = markerStyle ?? paragraphStyle(base) }
        if let level = elements.last(where: { $0.heading != nil })?.heading {
            let italic = NSFontManager.shared.traits(of: font).contains(.italicFontMask)
            font = .systemFont(ofSize: ReaderTextStyle.headingSize(level), weight: level == 1 ? .bold : .semibold)
            if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            result[.font] = font
            if level == 6 { result[.foregroundColor] = NSColor.secondaryLabelColor }
        }
        result.merge(Self.inlineStyle(formats: formats, font: font)) { _, new in new }
        if let link {
            result[.link] = link
            result[.foregroundColor] = NSColor.linkColor
            result[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return result
    }

    private func paragraphStyle(_ base: [NSAttributedString.Key: Any]) -> NSMutableParagraphStyle {
        let source = base[.paragraphStyle] as? NSParagraphStyle ?? .default
        let paragraph = source.mutableCopy() as! NSMutableParagraphStyle
        if let alignment = elements.last(where: { $0.alignment != nil })?.alignment { paragraph.alignment = alignment }
        if let level = elements.last(where: { $0.heading != nil })?.heading {
            ReaderTextStyle.styleHeading(paragraph, level: level, first: false)
        }
        let lists = elements.count { $0.tag == "ul" || $0.tag == "ol" }
        let quotes = elements.count { $0.tag == "blockquote" }
        let item = elements.contains { $0.tag == "li" } ? Self.markerWidth : 0
        let indent = CGFloat(min(quotes, 8)) * 20 + CGFloat(min(max(lists - 1, 0), 8)) * 22 + item
        paragraph.headIndent += indent
        paragraph.firstLineHeadIndent += indent
        if lists > 0 || elements.contains(where: { $0.tag == "tr" || $0.tag == "pre" }) {
            paragraph.paragraphSpacing = 3
        }
        return paragraph
    }

    private static let markerWidth: CGFloat = 27

    private func open(_ name: String, _ fields: [String: String], inline: Bool) {
        guard elements.count < Self.maximumDepth else { return }
        closeSiblings(of: name)
        let align = fields["align"]?.lowercased() ?? (name == "center" ? "center" : "")
        var element = Element(tag: name, inline: inline)
        // Without tracks of its own, a row can't align one cell apart from another.
        if !["table", "tr", "td", "th"].contains(name) {
            element.alignment = ["center": .center, "right": .right, "left": .left][align]
        }
        if Self.headings.contains(name) { element.heading = name.last?.wholeNumberValue }
        if name == "ol" { element.ordinal = fields["start"].flatMap { Int($0) } ?? 1 }
        if name == "pre" { formats.append("code") }
        if name == "li" {
            marker = "•"
            if let list = elements.lastIndex(where: { $0.tag == "ul" || $0.tag == "ol" }),
                let ordinal = elements[list].ordinal
            {
                marker = "\(ordinal)."
                elements[list].ordinal = ordinal &+ 1
            }
        }
        elements.append(element)
    }

    private func close(_ name: String) {
        guard let index = elements.lastIndex(where: { $0.tag == name }) else { return }
        remove(from: index)
    }

    private func remove(from index: Int) {
        for element in elements[index...] {
            if element.tag == "li" { marker = nil }
            if element.tag == "pre", let i = formats.lastIndex(of: "code") { formats.remove(at: i) }
        }
        elements.removeSubrange(index...)
    }

    /// Authors can omit closing tags for paragraphs, list items and table cells.
    private func closeSiblings(of name: String) {
        let siblings: Set<String>
        var parents: Set<String> = []
        switch name {
        case "li": (siblings, parents) = (["li"], ["ul", "ol"])
        case "dt", "dd": (siblings, parents) = (["dt", "dd"], ["dl"])
        case "td", "th": (siblings, parents) = (["td", "th"], ["tr", "table"])
        case "tr": (siblings, parents) = (["tr"], ["table"])
        default: siblings = Self.headings.contains(name) ? Self.headings.union(["p"]) : ["p"]
        }
        let index =
            parents.isEmpty
            ? elements.indices.last : elements.lastIndex { siblings.contains($0.tag) || parents.contains($0.tag) }
        if let index, siblings.contains(elements[index].tag) { remove(from: index) }
    }

    static func inlineStyle(formats: [String], font: NSFont) -> [NSAttributedString.Key: Any] {
        var result: [NSAttributedString.Key: Any] = [:]
        if formats.contains("kbd") || formats.contains("code") {
            result[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.9, weight: .medium)
            result[.backgroundColor] = ReaderTextStyle.codeBackground
        }
        if formats.contains("b") || formats.contains("strong") {
            result[.font] = NSFontManager.shared.convert((result[.font] as? NSFont) ?? font, toHaveTrait: .boldFontMask)
        }
        if formats.contains("i") || formats.contains("em") {
            result[.font] = NSFontManager.shared.convert((result[.font] as? NSFont) ?? font, toHaveTrait: .italicFontMask)
        }
        if formats.contains("s") || formats.contains("del") { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if formats.contains("u") || formats.contains("ins") {
            result[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if let position = formats.last(where: { $0 == "sub" || $0 == "sup" }) {
            result[.font] = NSFontManager.shared.convert((result[.font] as? NSFont) ?? font, toSize: font.pointSize * 0.75)
            result[.baselineOffset] = font.pointSize * (position == "sup" ? 0.32 : -0.2)
        }
        return result
    }

    private func startSummary(in text: NSMutableAttributedString, base: [NSAttributedString.Key: Any]) {
        let i = sections.count - 1
        sections[i].summaryStart = text.length
        sections[i].marker = ReaderDisclosure.appendMarker(to: text, attributes: base, open: sections[i].open)
    }

    /// HTML supplies a default label when the author omits a summary.
    func beginBody(in text: NSMutableAttributedString, base: [NSAttributedString.Key: Any]) {
        beginSection(in: text, base: base)
        guard let marker else { return }
        self.marker = nil
        let style = paragraphStyle(base)
        style.firstLineHeadIndent = max(0, style.headIndent - Self.markerWidth)
        style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
        markerStyle = style
        var attributes = base
        attributes[.paragraphStyle] = style
        text.append(NSAttributedString(string: marker + "\t", attributes: attributes))
    }

    private func beginSection(in text: NSMutableAttributedString, base: [NSAttributedString.Key: Any]) {
        guard let section = sections.last, section.marker == nil else { return }
        let start = text.length
        startSummary(in: text, base: base)
        text.append(NSAttributedString(string: NSLocalizedString("Details", comment: "Default section summary"), attributes: base))
        let i = sections.count - 1
        sections[i].summary = NSRange(location: start, length: text.length - start)
        text.append(NSAttributedString(string: "\n", attributes: base))
        sections[i].bodyStart = text.length
    }

    /// `closesLater` finds the end of an inline element in a later run of the block.
    func consume(_ html: String, rawBase: Int?, base: [NSAttributedString.Key: Any], in text: NSMutableAttributedString,
        inline: Bool, closesLater: (String) -> Bool,
        image: (Image, URL?, [NSAttributedString.Key: Any]) -> Void,
        map: (NSRange, NSRange) -> Void
    ) {
        let raw = html as NSString
        let all = NSRange(location: 0, length: raw.length)
        func atLineStart() -> Bool {
            text.length == 0 || [9, 10, 0x2028].contains(text.mutableString.character(at: text.length - 1))
        }
        func literal(_ range: NSRange) {
            guard range.length > 0 else { return }
            var range = range
            let flows = elements.contains { Self.flowing.contains($0.tag) } && !elements.contains { $0.tag == "pre" }
            if flows {
                let gap = raw.rangeOfCharacter(from: Self.visible, range: range)
                let start = gap.location == NSNotFound ? range.upperBound : gap.location
                let leading = raw.substring(with: NSRange(range.location..<start))
                if atLineStart(), leading.contains(where: \.isNewline) { range = NSRange(start..<range.upperBound) }
            } else if text.length == 0 || text.mutableString.character(at: text.length - 1) == 10 {
                while range.length > 0, [10, 13].contains(raw.character(at: range.location)) {
                    range.location += 1
                    range.length -= 1
                }
            }
            guard range.length > 0 else { return }
            let original = raw.substring(with: range)
            // Formatting whitespace between tags in HTML blocks is not a paragraph.
            if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                original.contains(where: \.isNewline),
                !flows || ["ul", "ol", "table", "thead", "tbody", "tfoot", "tr"].contains(elements.last?.tag)
            {
                return
            }
            beginBody(in: text, base: base)
            mapText(range, at: text.length, attributes: styled(base), flows: flows)
        }
        // The image renderer already writes fallback text. Map that text to its
        // alt attribute using the same entity boundaries as ordinary HTML prose.
        func mapText(
            _ range: NSRange, at start: Int, attributes: [NSAttributedString.Key: Any]? = nil,
            flows: Bool = false
        ) {
            var offset = start
            func append(_ span: NSRange, as replacement: String? = nil) {
                guard span.length > 0 else { return }
                let length = replacement?.utf16.count ?? span.length
                if let attributes {
                    text.append(
                        NSAttributedString(string: replacement ?? raw.substring(with: span), attributes: attributes))
                }
                if let rawBase {
                    map(
                        NSRange(location: offset, length: length),
                        NSRange(location: rawBase + span.location, length: span.length))
                }
                offset += length
            }
            var cursor = range.location
            for match in (flows ? Self.flowingText : Self.entities).matches(in: html, range: range) {
                append(NSRange(location: cursor, length: match.range.location - cursor))
                let isEntity = raw.character(at: match.range.location) == 38
                append(match.range, as: isEntity ? Self.decodeEntity(raw.substring(with: match.range)) : " ")
                cursor = NSMaxRange(match.range)
            }
            append(NSRange(location: cursor, length: NSMaxRange(range) - cursor))
        }
        func endLine() {
            // A heading or paragraph labels its disclosure on the marker's line.
            if let section = sections.last, section.summaryStart != nil, section.summary == nil { return }
            markerStyle = nil
            if text.length > 0, text.mutableString.character(at: text.length - 1) != 10 {
                text.append(NSAttributedString(string: "\n", attributes: base))
            }
        }

        var closers: [String: NSRange] = [:]
        func closingEnd(of name: String, from start: Int) -> Int? {
            if let known = closers[name], known.location >= start { return known.upperBound }
            let close = raw.range(of: "</" + name, options: .caseInsensitive, range: NSRange(start..<raw.length))
            guard close.location != NSNotFound else { return nil }
            let bracket = raw.range(of: ">", range: NSRange(close.upperBound..<raw.length))
            let end = bracket.location == NSNotFound ? raw.length : bracket.upperBound
            closers[name] = NSRange(close.location..<end)
            return end
        }

        var cursor = 0
        if let ignored {
            guard let end = closingEnd(of: ignored, from: 0) else { return }
            self.ignored = nil
            cursor = end
        }
        for match in Self.tags.matches(in: html, range: all) where match.range.location >= cursor {
            literal(NSRange(location: cursor, length: match.range.location - cursor))
            cursor = NSMaxRange(match.range)
            let token = raw.substring(with: match.range) as NSString
            guard let parts = Self.tagParts.firstMatch(in: token as String, range: NSRange(location: 0, length: token.length)) else { continue }
            let name = token.substring(with: parts.range(at: 2)).lowercased()
            let closing = parts.range(at: 1).length > 0
            let hides = Self.hidden.contains(name)
            var ends = inline
            if hides || Self.blocks.contains(name) {
                var end: Int?
                var balanced = closing && (!inline || (!hides && elements.contains { $0.tag == name }))
                if !closing, !unclosed.contains(name) {
                    end = closingEnd(of: name, from: cursor)
                    balanced = end != nil || closesLater(name)
                    if !balanced { unclosed.insert(name) }
                }
                if !balanced && (inline || hides) {
                    // Prose can name a type or a tag, such as List<Object>.
                    literal(match.range)
                    continue
                }
                if hides {
                    guard !closing else { continue }
                    if end == nil { ignored = name }
                    cursor = end ?? raw.length
                    continue
                }
                ends = inline || !balanced
            }
            var fields: [String: String] = [:]
            var altRange: NSRange?
            let rest = NSRange(location: NSMaxRange(parts.range), length: token.length - NSMaxRange(parts.range))
            for attr in Self.attributes.matches(in: token as String, range: rest) {
                let key = token.substring(with: attr.range(at: 1)).lowercased()
                let value = (2...4).map { attr.range(at: $0) }.first { $0.location != NSNotFound }
                guard fields[key] == nil else { continue }
                fields[key] = value.map { Self.decodeEntities(token.substring(with: $0)) } ?? ""
                if key == "alt", let value {
                    altRange = NSRange(location: match.range.location + value.location, length: value.length)
                }
            }
            let breaks = name == "p" || name == "div" || Self.blocks.contains(name)
            if breaks, name != "td", name != "th" { endLine() }
            if !closing, let anchor = fields["id"] ?? (name == "a" ? fields["name"] : nil), !anchor.isEmpty,
               anchors[anchor] == nil { anchors[anchor] = NSRange(location: text.length, length: 0) }
            if !closing && ["details", "img", "br"].contains(name) { beginBody(in: text, base: base) }
            switch name {
            case "br" where !closing:
                text.append(NSAttributedString(string: "\u{2028}", attributes: base))
            case "hr" where !closing:
                endLine()
                beginBody(in: text, base: base)
                var block = MarkdownBlock(nil)
                block.rule = true
                text.append(
                    NSAttributedString(
                        string: "\u{2e3b}\n",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: ReaderTextStyle.bodySize), .foregroundColor: NSColor.clear,
                            ReaderTextStyle.rule: true,
                            .paragraphStyle: ReaderTextStyle.paragraphStyle(for: block, first: false),
                        ]))
            case _ where breaks && closing:
                close(name)
            case _ where breaks:
                open(name, fields, inline: ends)
                if name == "td" || name == "th", let row = elements.lastIndex(where: { $0.tag == "tr" }) {
                    if elements[row].cells > 0 {
                        text.append(NSAttributedString(string: "\t", attributes: styled(base)))
                    }
                    elements[row].cells += 1
                }
            case "picture":
                pictureSources = closing ? nil : [:]
            case "source" where !closing && pictureSources != nil:
                let media = fields["media"]?.filter { !$0.isWhitespace }.lowercased()
                if let path = fields["srcset"], !path.contains(","), !path.contains(where: \.isWhitespace),
                   let url = URL(string: path), url.scheme == nil, url.host == nil, !url.path.hasPrefix("/") {
                    if media == "(prefers-color-scheme:dark)" { pictureSources?[true] = url }
                    if media == "(prefers-color-scheme:light)" { pictureSources?[false] = url }
                }
            case "sub", "sup", "kbd", "code", "strong", "b", "em", "i", "s", "del", "u", "ins":
                if !closing { formats.append(name) }
                else if let i = formats.lastIndex(of: name) { formats.remove(at: i) }
            case "a":
                link = closing ? nil : fields["href"].flatMap(URL.init(string:)).flatMap {
                    guard let scheme = $0.scheme?.lowercased() else { return $0.host == nil ? $0 : nil }
                    return ["https", "http", "mailto"].contains(scheme) ? $0 : nil
                }
            case "img" where !closing:
                let alt = fields["alt"] ?? ""
                let start = text.length
                if let path = fields["src"], !path.isEmpty, let url = URL(string: path) {
                    let attrs = styled(base)
                    let width = Self.dimension(fields["width"]), height = Self.dimension(fields["height"])
                    image(Image(url: url, alt: alt, width: width, height: height, variants: pictureSources ?? [:]),
                          link ?? (base[.link] as? URL), attrs)
                } else if !alt.isEmpty { text.append(NSAttributedString(string: alt, attributes: styled(base))) }
                if let altRange, !alt.isEmpty, text.length > start, text.mutableString.substring(from: start) == alt {
                    mapText(altRange, at: start)
                }
            case "details":
                endLine()
                if closing {
                    if let section = sections.popLast(), let marker = section.marker, let summary = section.summary,
                       let start = section.bodyStart {
                        disclosures.append(ReaderDisclosure(marker: marker, summary: summary,
                            body: NSRange(location: start, length: text.length - start), initiallyOpen: section.open))
                    }
                } else { sections.append(Section(open: fields["open"] != nil)) }
            case "summary" where !sections.isEmpty:
                let i = sections.count - 1
                if closing {
                    if let start = sections[i].summaryStart, sections[i].summary == nil {
                        sections[i].summary = NSRange(location: start, length: text.length - start)
                        endLine()
                        sections[i].bodyStart = text.length
                    }
                } else if sections[i].marker == nil {
                    endLine()
                    startSummary(in: text, base: base)
                }
            default: break
            }
        }
        if ignored == nil { literal(NSRange(location: cursor, length: raw.length - cursor)) }
    }

    private static func dimension(_ value: String?) -> CGFloat? {
        guard let value, let number = Double(value), number.isFinite, number > 0 else { return nil }
        return CGFloat(min(number, 16_384))
    }

    private static let entity = #"&(?:amp|lt|gt|quot|apos|nbsp|#[0-9]+|#[xX][0-9a-fA-F]+);"#
    private static let entities = try! NSRegularExpression(pattern: entity)
    private static let flowingText = try! NSRegularExpression(pattern: entity + #"|[\r\n]\s*"#)
    private static let visible = CharacterSet.whitespacesAndNewlines.inverted

    private static func decodeEntities(_ string: String) -> String {
        guard string.contains("&") else { return string }
        let decoded = NSMutableString(string: string)
        for match in entities.matches(in: string, range: NSRange(location: 0, length: decoded.length)).reversed() {
            if let value = decodeEntity(decoded.substring(with: match.range)) {
                decoded.replaceCharacters(in: match.range, with: value)
            }
        }
        return decoded as String
    }

    private static let namedEntities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}"]

    private static func decodeEntity(_ token: String) -> String? {
        let name = String(token.dropFirst().dropLast())
        if let result = namedEntities[name] { return result }
        let hex = name.lowercased().hasPrefix("#x")
        return UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init).map(String.init)
    }
}
