import AppKit

/// The parsed properties shown by the reader's document inspector.
public struct ReaderDocumentProperties {
    public enum Kind { case mapping, sequence, string, number, boolean, null }

    public struct Item: Identifiable {
        public let id: Int
        public let key: String?
        public let value: String?
        public let kind: Kind
        public let isSequenceElement: Bool
        public let children: [Item]
        /// UTF-16 span in rawYAML. Preserve exact wording when comparing
        /// differently typed values such as a number and a quoted identifier.
        package let sourceRange: NSRange?
    }

    /// Structured properties, or nil when the YAML must be shown verbatim.
    public let items: [Item]?
    public let rawYAML: String
    /// Number of source lines occupied by the header, including both delimiters.
    public let sourceLineCount: Int

    public init?(markdown: String) {
        guard let header = DocumentFrontMatter(markdown) else { return nil }
        self.init(header)
    }

    init(_ properties: DocumentFrontMatter) {
        rawYAML = properties.rawYAML
        sourceLineCount = properties.lines.count + 2
        let payload = properties.lines.first?.location ?? 0
        items = properties.rows.map { rows in
            var index = 0
            func readItems(depth: Int, inSequence: Bool = false) -> [Item] {
                var items: [Item] = []
                while index < rows.count, rows[index].depth == depth {
                    let id = index
                    let row = rows[index]
                    index += 1
                    let children = readItems(depth: depth + 1, inSequence: row.kind == .sequence)
                    let range = row.valueRange.map {
                        NSRange(location: $0.location - payload, length: $0.length)
                    }
                    items.append(
                        Item(
                            id: id, key: row.key,
                            value: row.value,
                            kind: row.kind, isSequenceElement: inSequence, children: children, sourceRange: range))
                }
                return items
            }
            return readItems(depth: 0)
        }
    }
}

/// Quick Look and printing can render properties inline.
@MainActor
enum DocumentProperties {
    typealias MapSpan = (_ rendered: NSRange, _ source: NSRange, _ exact: Bool) -> Void

    static func append(
        _ properties: DocumentFrontMatter, source: String, to text: NSMutableAttributedString,
        map: MapSpan
    ) -> ReaderDisclosure {
        let start = text.length
        let summaryStyle = NSMutableParagraphStyle()
        summaryStyle.paragraphSpacing = 6
        let summary: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .paragraphStyle: summaryStyle,
            .foregroundColor: NSColor.labelColor,
        ]
        let marker = ReaderDisclosure.appendMarker(to: text, attributes: summary, open: false)
        text.append(
            NSAttributedString(
                string: NSLocalizedString("Document properties", comment: "Front matter section"),
                attributes: summary))
        let summaryRange = NSRange(location: start, length: text.length - start)
        text.append(NSAttributedString(string: "\n", attributes: summary))
        let bodyStart = text.length
        let raw = source as NSString
        if let rows = properties.rows {
            var collectionBullet = false
            for (index, row) in rows.enumerated() {
                let next = rows.dropFirst(index + 1).first
                if row.key == nil, row.value == nil, row.kind == .mapping || row.kind == .sequence,
                    next?.key != nil, next?.depth == row.depth + 1
                {
                    collectionBullet = true
                    continue
                }
                append(row, collectionBullet: collectionBullet, raw: raw, to: text, map: map)
                collectionBullet = false
            }
        } else {
            // Preserve the complete payload for valid delimiters and syntax the
            // property parser cannot represent, including its original indentation.
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.labelColor,
            ]
            for line in properties.lines {
                let start = text.length
                text.append(NSAttributedString(string: raw.substring(with: line) + "\n", attributes: attrs))
                if line.length > 0 { map(NSRange(location: start, length: line.length), line, true) }
            }
        }
        let body = NSRange(location: bodyStart, length: text.length - bodyStart)
        return ReaderDisclosure(marker: marker, summary: summaryRange, body: body, initiallyOpen: false)
    }

    private static func append(
        _ row: DocumentFrontMatter.Row, collectionBullet: Bool,
        raw: NSString, to text: NSMutableAttributedString,
        map: MapSpan
    ) {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 18 + CGFloat(min(row.depth, 12)) * 14
        style.headIndent = style.firstLineHeadIndent
        if collectionBullet { style.firstLineHeadIndent -= 14 }
        style.paragraphSpacing = row.depth == 0 ? 5 : 2
        style.lineSpacing = 2
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ]
        if collectionBullet { text.append(NSAttributedString(string: "• ", attributes: attrs)) }
        if let key = row.key {
            var keyAttrs = attrs
            keyAttrs[.font] = NSFont.systemFont(ofSize: 14, weight: .semibold)
            append(key, raw: raw, range: row.keyRange, attributes: keyAttrs, to: text, map: map)
            text.append(NSAttributedString(string: row.value == nil ? ":" : ": ", attributes: keyAttrs))
        } else if row.depth > 0 {
            text.append(NSAttributedString(string: "• ", attributes: attrs))
        }
        if let value = row.value {
            var valueAttrs = attrs
            switch row.kind {
            case .number, .boolean, .null:
                valueAttrs[.font] = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            default: break
            }
            let display = value.isEmpty && row.kind == .string ? "\"\"" : value
            append(display, raw: raw, range: row.valueRange, attributes: valueAttrs, to: text, map: map)
        }
        text.append(NSAttributedString(string: "\n", attributes: attrs))
    }

    private static let words = try! NSRegularExpression(pattern: #"\S+"#)

    private static func append(
        _ value: String, raw: NSString, range: NSRange?,
        attributes: [NSAttributedString.Key: Any], to text: NSMutableAttributedString,
        map: MapSpan
    ) {
        let start = text.length
        text.append(NSAttributedString(string: value, attributes: attributes))
        guard let range, range.length > 0, text.length > start else { return }
        let rendered = NSRange(location: start, length: text.length - start)
        let token = raw.substring(with: range) as NSString
        if token as String == value {
            map(rendered, range, true)
            return
        }
        if token.length >= 2, [34, 39].contains(token.character(at: 0)),
            token.character(at: token.length - 1) == token.character(at: 0)
        {
            let inner = NSRange(location: range.location + 1, length: range.length - 2)
            if raw.substring(with: inner) == value {
                map(rendered, inner, true)
                return
            }
        }
        // In a literal/folded block the words survive decoding while indentation
        // and newlines may change. Match all words in order before mapping any.
        if token.hasPrefix("|") || token.hasPrefix(">") {
            let contentStart = NSMaxRange(token.lineRange(for: NSRange(location: 0, length: 0)))
            if contentStart < token.length {
                let sourceWords = words.matches(
                    in: token as String, range: NSRange(location: contentStart, length: token.length - contentStart))
                let shownWords = words.matches(in: value, range: NSRange(location: 0, length: rendered.length))
                let shown = value as NSString
                if !shownWords.isEmpty, sourceWords.count == shownWords.count,
                    zip(sourceWords, shownWords).allSatisfy({
                        token.substring(with: $0.0.range) == shown.substring(with: $0.1.range)
                    })
                {
                    var previousRaw = contentStart
                    var previousText = 0
                    for (original, display) in zip(sourceWords, shownWords) {
                        let space = NSRange(location: previousText, length: display.range.location - previousText)
                        if space.length > 0 {
                            let rawSpace = NSRange(location: previousRaw, length: original.range.location - previousRaw)
                            map(
                                NSRange(location: start + space.location, length: space.length),
                                NSRange(location: range.location + rawSpace.location, length: rawSpace.length),
                                token.substring(with: rawSpace) == shown.substring(with: space))
                        }
                        map(
                            NSRange(location: start + display.range.location, length: display.range.length),
                            NSRange(location: range.location + original.range.location, length: original.range.length),
                            true)
                        previousText = NSMaxRange(display.range)
                        previousRaw = NSMaxRange(original.range)
                    }
                    if previousText < rendered.length {
                        map(
                            NSRange(location: start + previousText, length: rendered.length - previousText),
                            NSRange(location: range.location + previousRaw, length: range.length - previousRaw), false)
                    }
                    return
                }
            }
        }
        // A decoded escape, alias or implicit scalar can span a different
        // number of characters. Only the complete token's endpoints are certain.
        map(rendered, range, false)
    }
}
