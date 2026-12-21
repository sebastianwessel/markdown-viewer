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

    private static let tags = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?(?:-->|\z)|</?[A-Za-z][A-Za-z0-9:-]*(?:[^<>"']|"[^"]*"|'[^']*')*>"#)
    private static let tagParts = try! NSRegularExpression(pattern: #"^<(/?)([\w:-]+)"#)
    private static let attributes = try! NSRegularExpression(
        pattern: #"\s+([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+)))?"#)
    private var formats: [String] = []
    private var link: URL?
    private var pictureSources: [Bool: URL]?
    private var alignment: NSTextAlignment?
    private var ignored: String?
    private var sections: [Section] = []
    private(set) var disclosures: [ReaderDisclosure] = []
    private(set) var anchors: [String: NSRange] = [:]
    var hidesContent: Bool { ignored != nil }

    func styled(_ base: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        guard !formats.isEmpty || link != nil || alignment != nil else { return base }
        var result = base
        let font = (base[.font] as? NSFont) ?? NSFont.systemFont(ofSize: 16)
        if let alignment, let paragraph = (base[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            paragraph.alignment = alignment
            result[.paragraphStyle] = paragraph
        }
        result.merge(Self.inlineStyle(formats: formats, font: font)) { _, new in new }
        if let link {
            result[.link] = link
            result[.foregroundColor] = NSColor.linkColor
            result[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return result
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
        guard let section = sections.last, section.marker == nil else { return }
        let start = text.length
        startSummary(in: text, base: base)
        text.append(NSAttributedString(string: NSLocalizedString("Details", comment: "Default section summary"), attributes: base))
        let i = sections.count - 1
        sections[i].summary = NSRange(location: start, length: text.length - start)
        text.append(NSAttributedString(string: "\n", attributes: base))
        sections[i].bodyStart = text.length
    }

    func consume(_ html: String, rawBase: Int?, base: [NSAttributedString.Key: Any], in text: NSMutableAttributedString,
                 image: (Image, URL?, [NSAttributedString.Key: Any]) -> Void,
                 map: (NSRange, NSRange) -> Void) {
        let raw = html as NSString
        let all = NSRange(location: 0, length: raw.length)
        func literal(_ range: NSRange) {
            guard ignored == nil, range.length > 0 else { return }
            var range = range
            if text.length == 0 || text.mutableString.character(at: text.length - 1) == 10 {
                while range.length > 0, [10, 13].contains(raw.character(at: range.location)) {
                    range.location += 1
                    range.length -= 1
                }
            }
            guard range.length > 0 else { return }
            let original = raw.substring(with: range)
            // Formatting whitespace between tags in HTML blocks is not a paragraph.
            if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               original.contains(where: \.isNewline) { return }
            beginBody(in: text, base: base)
            mapText(range, at: text.length, attributes: styled(base))
        }
        // The image renderer already writes fallback text. Map that text to its
        // alt attribute using the same entity boundaries as ordinary HTML prose.
        func mapText(_ range: NSRange, at start: Int, attributes: [NSAttributedString.Key: Any]? = nil) {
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
            for match in Self.entities.matches(in: html, range: range) {
                append(NSRange(location: cursor, length: match.range.location - cursor))
                append(match.range, as: Self.decodeEntity(raw.substring(with: match.range)))
                cursor = NSMaxRange(match.range)
            }
            append(NSRange(location: cursor, length: NSMaxRange(range) - cursor))
        }
        func endLine() {
            if text.length > 0, text.mutableString.character(at: text.length - 1) != 10 {
                text.append(NSAttributedString(string: "\n", attributes: base))
            }
        }

        var cursor = 0
        for match in Self.tags.matches(in: html, range: all) {
            literal(NSRange(location: cursor, length: match.range.location - cursor))
            cursor = NSMaxRange(match.range)
            let token = raw.substring(with: match.range) as NSString
            guard let parts = Self.tagParts.firstMatch(in: token as String, range: NSRange(location: 0, length: token.length)) else { continue }
            let name = token.substring(with: parts.range(at: 2)).lowercased()
            let closing = parts.range(at: 1).length > 0
            if let ignored {
                if closing && name == ignored { self.ignored = nil }
                continue
            }
            if ["script", "style", "iframe", "object"].contains(name) {
                if !closing { ignored = name }
                continue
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
            if !closing, let anchor = fields["id"] ?? (name == "a" ? fields["name"] : nil), !anchor.isEmpty,
               anchors[anchor] == nil { anchors[anchor] = NSRange(location: text.length, length: 0) }
            if !closing && ["details", "img", "br"].contains(name) { beginBody(in: text, base: base) }
            switch name {
            case "br" where !closing:
                text.append(NSAttributedString(string: "\u{2028}", attributes: base))
            case "p", "div":
                endLine()
                alignment = closing ? nil : ["center": .center, "right": .right, "left": .left][fields["align"]?.lowercased() ?? ""]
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
        literal(NSRange(location: cursor, length: raw.length - cursor))
    }

    private static func dimension(_ value: String?) -> CGFloat? {
        guard let value, let number = Double(value), number.isFinite, number > 0 else { return nil }
        return CGFloat(min(number, 16_384))
    }

    private static let entities = try! NSRegularExpression(pattern: #"&(?:amp|lt|gt|quot|apos|nbsp|#[0-9]+|#[xX][0-9a-fA-F]+);"#)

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
