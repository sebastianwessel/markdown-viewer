import AppKit

/// Styles a plain text editor in place. Markdown always occupies its original
/// UTF-16 range, including when a delimiter is visually collapsed.
@MainActor
public final class MarkdownWritingStyle: NSObject {
    private static let syntax = NSAttributedString.Key("WritingSyntaxFont")
    private static let verbatim = NSAttributedString.Key("WritingVerbatim")
    private static let setextTitle = NSAttributedString.Key("WritingSetextTitle")
    private static let setextUnderline = try! NSRegularExpression(pattern: #"^ {0,3}(?:=+|-+)[ \t]*(?:[\r\n]|$)"#)
    package static let taskState = NSAttributedString.Key("WritingTaskState")
    private static let collapsed = NSFont.systemFont(ofSize: 0.1)
    private static let headingInk = NSColor.readerColor(light: 0x174C98, dark: 0x96C5FF)
    private weak var storage: NSTextStorage?
    private var focus = NSRange()
    private var placeholder: NSRange?
    private var live = false
    private var size = ReaderTextSize.standard
    private var dirty: NSRange?
    private var applying = false
    private var tableWidth: CGFloat = 0
    private var definitions: [NSRange] = []

    package func resizeTables(in view: NSTextView) {
        guard live, !applying, !view.hasMarkedText(), let text = view.textStorage,
            let container = view.textContainer
        else { return }
        let width = container.size.width - 2 * container.lineFragmentPadding
        guard width != tableWidth, width > 0 else { return }
        applying = true
        tableWidth = width
        text.beginEditing()
        MarkdownWritingTable.layout(in: text, changed: NSRange(0..<text.length), width: width, scale: scale)
        text.endEditing()
        applying = false
    }

    public override init() { super.init() }

    @objc private func changed(_ note: Notification) {
        guard let storage, storage.editedMask.contains(.editedCharacters) else { return }
        // A definition can disappear without leaving any styled characters.
        // Track the old ranges so references elsewhere also lose their tooltip.
        let edit = storage.editedRange
        let delta = storage.changeInLength
        for index in definitions.indices {
            let previous = definitions[index]
            if edit.upperBound - delta < previous.location {
                definitions[index].location += delta
            } else if edit.location <= previous.upperBound {
                dirty = NSRange(0..<storage.length)
                return
            }
        }
        // Coalesced changes, e.g. a multi-range replacement, need a fresh parse.
        dirty = dirty == nil ? edit : NSRange(location: 0, length: storage.length)
    }

    public func apply(
        to view: NSTextView, selection: NSRange, live: Bool, textSize: ReaderTextSize,
        pendingClosingMarker: NSRange? = nil
    ) {
        guard !applying, !view.hasMarkedText(), let text = view.textStorage else { return }
        applying = true
        defer { applying = false }
        let reset = storage !== text || self.live != live || size != textSize
        if storage !== text {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: storage)
            storage = text
            center.addObserver(
                self, selector: #selector(changed(_:)),
                name: NSTextStorage.didProcessEditingNotification, object: text)
        }
        self.live = live
        size = textSize
        let full = NSRange(location: 0, length: text.length)
        let previous = placeholder
        placeholder = nil
        var bold = false
        if live, let closer = pendingClosingMarker, closer.location == selection.location,
            closer.upperBound <= text.length
        {
            let marker = text.mutableString.substring(with: closer)
            bold = marker == "**" || marker == "__"
            let start = closer.location - closer.length
            if bold || marker == "~~", start >= 0,
                text.mutableString.substring(with: NSRange(start..<closer.location)) == marker
            {
                placeholder = closer
            } else if bold || marker == "~~" || marker == "*" || marker == "_",
                closer.location > 0, text.mutableString.character(at: closer.location - 1) == 32
            {
                placeholder = NSRange(location: closer.location - 1, length: 1)
            }
        }

        let paragraph = NSMutableParagraphStyle()
        if live { paragraph.minimumLineHeight = 24 * scale } else { paragraph.lineSpacing = 3 * scale }
        var base: [NSAttributedString.Key: Any] = [
            .font: live ? NSFont.systemFont(ofSize: CGFloat(size.rawValue)) : mono,
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let region = reset ? full : dirty.map { affectedRange(in: text, edit: $0) }
        dirty = nil
        var changed = NSIntersectionRange(focus, full)
        text.beginEditing()
        if !reset, focus.length > 0 {
            reveal(false, in: NSIntersectionRange(focus, full), text: text)
        }
        func refresh(_ range: NSRange) {
            guard range.length > 0 else { return }
            changed = changed.length > 0 ? NSUnionRange(changed, range) : range
            text.setAttributes(base, range: range)
            style(text, range: range)
        }
        if let region { refresh(region) }
        if !reset, previous != placeholder {
            // Moving away from an unfinished pair must restore the literal Markdown.
            for span in [previous, placeholder].compactMap({ $0 }) where span.location < text.length {
                if region?.contains(span.location) != true {
                    refresh(affectedRange(in: text, edit: NSIntersectionRange(span, full)))
                }
            }
        }
        if let placeholder, placeholder.length == 2 {
            let opening = NSRange((placeholder.location - 2)..<placeholder.location)
            let font = NSFont.systemFont(ofSize: CGFloat(size.rawValue), weight: bold ? .semibold : .regular)
            text.addAttributes([.font: font, .foregroundColor: NSColor.secondaryLabelColor], range: opening)
            mark(placeholder, font: font, in: text)
        }
        focus = live && pendingClosingMarker == nil ? syntaxToReveal(at: selection, in: text) : NSRange()
        if focus.length > 0 { reveal(true, in: focus, text: text) }
        if live, let container = view.textContainer {
            if focus.length > 0 { changed = changed.length > 0 ? NSUnionRange(changed, focus) : focus }
            let width = container.size.width - 2 * container.lineFragmentPadding
            if width != tableWidth { changed = full }
            tableWidth = width
            if changed.length > 0 {
                MarkdownWritingTable.layout(in: text, changed: changed, width: width, scale: scale)
            }
        }
        text.endEditing()

        // A structural edit can switch untouched lines between monospace and
        // proportional fonts. Drop their cached glyph IDs along with the edit,
        // so the old font's glyphs aren't drawn until the next window resize.
        if let region, region.length > 0, !reset {
            view.layoutManager?.invalidateGlyphs(
                forCharacterRange: region, changeInLength: 0, actualCharacterRange: nil)
        }

        // Avoid inheriting a collapsed marker, link color or strike on insertion.
        if bold {
            base[.font] = NSFont.systemFont(ofSize: CGFloat(size.rawValue), weight: .semibold)
        }
        view.typingAttributes = base
    }

    /// Keep a formatted word stable while typing, even at its first and last
    /// insertion points. Expose punctuation only when navigating inside a
    /// marker (including a link target) or selecting its adjacent content.
    private func syntaxToReveal(at selection: NSRange, in text: NSTextStorage) -> NSRange {
        let full = NSRange(location: 0, length: text.length)
        guard selection.location <= text.length else { return NSRange() }
        func marker(at index: Int) -> NSRange? {
            var range = NSRange()
            guard full.contains(index), text.attribute(Self.syntax, at: index, effectiveRange: &range) != nil else {
                return nil
            }
            return range
        }
        if selection.length == 0 {
            // A whole-line control reveals its original spelling at either
            // boundary, including the end of the document.
            for index in [selection.location, selection.location - 1] where full.contains(index) {
                if text.attribute(MarkdownWritingBlocks.title, at: index, effectiveRange: nil) != nil
                    || text.attribute(MarkdownWritingBlocks.divider, at: index, effectiveRange: nil) != nil
                {
                    if let span = marker(at: index) { return span }
                }
            }
            guard let span = marker(at: selection.location), span.location < selection.location else {
                return NSRange()
            }
            return span
        }
        let start = marker(at: selection.location - 1)?.location ?? selection.location
        let end = marker(at: selection.upperBound)?.upperBound ?? min(selection.upperBound, text.length)
        return NSRange(start..<end)
    }

    private var scale: CGFloat { CGFloat(size.rawValue) / ReaderTextStyle.bodySize }
    private var mono: NSFont { .monospacedSystemFont(ofSize: (live ? 14 : 13) * scale, weight: .regular) }

    /// Keep ordinary typing local. Block fences and front matter can change
    /// the meaning of every following paragraph, so reparse those as a unit.
    private func affectedRange(in text: NSTextStorage, edit: NSRange) -> NSRange {
        let source = text.mutableString
        let full = NSRange(location: 0, length: source.length)
        // Include both halves when Return splits a formatted paragraph.
        var line = source.paragraphRange(for: NSRange(edit.location..<min(edit.upperBound + 1, source.length)))
        let newUnderline =
            line.length > 0 && [32, 45, 61].contains(source.character(at: line.location))
            && Self.setextUnderline.firstMatch(in: source.substring(with: line), range: NSRange(0..<line.length)) != nil
        // Four spaces can mean a nested list or indented code. Keep the parent
        // and its indented children together when either one changes.
        func continuesBlock(at index: Int) -> Bool {
            index < source.length && [9, 10, 13, 32].contains(source.character(at: index))
        }
        while line.location > 0, continuesBlock(at: line.location) {
            line = NSUnionRange(line, source.paragraphRange(for: NSRange(location: line.location - 1, length: 1)))
        }
        while continuesBlock(at: line.upperBound) {
            line = NSUnionRange(line, source.paragraphRange(for: NSRange(location: line.upperBound, length: 1)))
        }
        // Quote style depends on its opening line. Include both neighbours
        // when an edit joins or separates two blocks.
        func quoteLine(at index: Int) -> NSRange? {
            guard full.contains(index) else { return nil }
            let row = source.lineRange(for: NSRange(location: index, length: 1))
            guard
                text.attribute(MarkdownWritingBlocks.rail, at: row.location, effectiveRange: nil) != nil
                    || source.range(of: #"^ {0,3}>"#, options: .regularExpression, range: row).location != NSNotFound
            else { return nil }
            return row
        }
        while let row = quoteLine(at: line.location - 1) { line = NSUnionRange(line, row) }
        while let row = quoteLine(at: line.upperBound) { line = NSUnionRange(line, row) }
        let original = source.substring(with: line)
        // A Setext underline changes the paragraph above it. Follow the
        // previously styled line endings even if the entire marker was deleted.
        func titleEnds(at end: Int) -> Bool {
            end > 0 && text.attribute(Self.setextTitle, at: end - 1, effectiveRange: nil) != nil
        }
        while line.upperBound < source.length, titleEnds(at: line.upperBound) {
            line = NSUnionRange(line, source.lineRange(for: NSRange(location: line.upperBound, length: 1)))
        }
        while line.location > 0, newUnderline || titleEnds(at: line.location) {
            let previous = source.lineRange(for: NSRange(location: line.location - 1, length: 1))
            guard ![10, 13].contains(source.character(at: previous.location)) else { break }
            line = NSUnionRange(line, previous)
        }
        // A cell edit can move every column. Include the header, delimiter,
        // new rows and neighboring rows whose markup just became invalid.
        func tableLine(at index: Int) -> NSRange? {
            guard full.contains(index) else { return nil }
            let row = source.lineRange(for: NSRange(location: index, length: 1))
            guard
                source.range(of: "|", range: row).location != NSNotFound
                    || text.attribute(MarkdownWritingTable.key, at: row.location, effectiveRange: nil) != nil
            else { return nil }
            return row
        }
        while let row = tableLine(at: line.location - 1) { line = NSUnionRange(line, row) }
        while let row = tableLine(at: line.upperBound) { line = NSUnionRange(line, row) }
        // Include neighbors to catch deletion of a complete opening/closing
        // fence, even if none of its own attributes survived the edit.
        let check = NSRange(max(0, line.location - 2)..<min(source.length, line.upperBound + 1))
        let string = source.substring(with: line)
        if string.contains("```") || string.contains("~~~") || original.contains("---")
            || string.contains("[^") || string.contains("$$")
            || string.contains("...") || string.contains("<!--") || string.contains("-->")
        {
            return full
        }
        var verbatim = false
        text.enumerateAttribute(Self.verbatim, in: check) { value, _, stop in
            if value != nil {
                verbatim = true
                stop.pointee = true
            }
        }
        return verbatim ? full : line
    }

    private func reveal(_ visible: Bool, in range: NSRange, text: NSTextStorage) {
        text.enumerateAttribute(Self.syntax, in: range) { value, span, _ in
            guard let font = value as? NSFont else { return }
            text.addAttributes(
                [
                    .font: visible ? font : Self.collapsed,
                    .foregroundColor: visible ? NSColor.secondaryLabelColor : NSColor.clear,
                ], range: span)
        }
    }

    private func mark(_ range: NSRange, font: NSFont, in text: NSTextStorage) {
        guard live, range.length > 0 else { return }
        text.addAttributes([Self.syntax: font, .font: Self.collapsed, .foregroundColor: NSColor.clear], range: range)
    }

    private func style(_ text: NSTextStorage, range: NSRange) {
        var source = text.mutableString.substring(with: range)
        // An empty pair can parse as a rule or fence. A space before a
        // closer can cancel emphasis. Mask either in the parse copy only,
        // keeping UTF-8 and UTF-16 source offsets identical.
        if let placeholder, range.contains(placeholder.location), placeholder.upperBound <= range.upperBound {
            source = (source as NSString).replacingCharacters(
                in: NSRange(location: placeholder.location - range.location, length: placeholder.length),
                with: String(repeating: "x", count: placeholder.length))
        }
        let metadata = range.location == 0 ? DocumentFrontMatter(source) : nil
        if let metadata {
            text.addAttributes([Self.verbatim: true, .font: mono], range: metadata.headerRange)
        }
        let markdown = metadata?.maskingHeader(in: source) ?? source
        var lines = MarkdownSourceLines(source)
        let rows = lines.rows
        let notes = FootnoteSection(markdown, original: lines)
        if range.location == 0, range.length == text.length {
            definitions = notes.removed.map { NSRange($0, in: source) }
        }
        let body = live ? MarkdownWritingTable.markingEmptyHeaders(in: notes.body) : notes.body
        var math = MarkdownMath()
        guard let parsed = try? math.parse(body, original: lines) else { return }
        var quotes: [Int: MarkdownWritingBlocks.Quote] = [:]
        var ruleStart = metadata?.lines.count ?? 0
        var tables: [Int: (first: Int, last: Int, columns: [PresentationIntent.TableColumn])] = [:]
        let raw = text.mutableString
        var line = NSRange()
        var cursor = 0
        var font = NSFont.systemFont(ofSize: CGFloat(size.rawValue))
        var tags: [(name: String, range: NSRange)] = []
        var listPrefix: NSRange?
        var tableLine = false
        // Source positions cover content and omit the delimiters. Collapse the
        // gaps only within that line, keeping table cell separators legible.
        func markGap(to end: Int, trailing: Bool = false) {
            guard live, cursor < end else { return }
            let gap = NSRange(cursor..<end)
            let pipe = raw.range(of: "|", options: .literal, range: gap)
            if pipe.location == NSNotFound {
                mark(gap, font: font, in: text)
            } else if tableLine {
                // Markdown ignores extra cells. Never hide their contents
                // while the author is adding or removing columns.
                var before = pipe.location
                while before > cursor, raw.character(at: before - 1) == 32 { before -= 1 }
                mark(NSRange(cursor..<before), font: font, in: text)
                var after = raw.range(of: "|", options: .backwards, range: gap).upperBound
                while after < end, raw.character(at: after) == 32 { after += 1 }
                if !trailing {
                    mark(NSRange(after..<end), font: font, in: text)
                }
            }
        }
        func finishLine() {
            // Trailing spaces are real insertion points. Keep them full width.
            var end = line.upperBound
            while end > cursor, raw.character(at: end - 1) == 32 { end -= 1 }
            markGap(to: end, trailing: true)
            if let listPrefix { styleList(text, prefix: listPrefix, line: line) }
            listPrefix = nil
        }
        for run in parsed.runs {
            let block = MarkdownBlock(run.presentationIntent)
            if live, block.rule, block.quoteDepth == 0, block.listItem == nil {
                // Foundation emits a thematic break without a source position.
                // Match only the next unconsumed rule after a parsed block.
                while ruleStart < rows.count {
                    let row = rows[ruleStart]
                    ruleStart += 1
                    let marks = row.filter { $0 != " " && $0 != "\t" }
                    guard marks.count >= 3, let first = marks.first, "*-_".contains(first),
                        marks.allSatisfy({ $0 == first }), !row.hasPrefix("    ")
                    else { continue }
                    var rule = NSRange(row.startIndex..<row.endIndex, in: source)
                    rule.location += range.location
                    mark(rule, font: mono, in: text)
                    text.addAttribute(MarkdownWritingBlocks.divider, value: true, range: rule)
                    break
                }
            }
            guard var position = run.markdownSourcePosition else { continue }
            ruleStart = max(ruleStart, position.endLine)
            if let table = block.table {
                position = lines.tablePosition(position)
                if live, block.listItem == nil, block.quoteDepth == 0 {
                    let row = position.startLine - 1
                    let first = row - block.row - (block.tableHeader ? 0 : 1)
                    tables[table.id] = (first, max(first + 1, row), table.columns)
                }
            }
            guard let indices = MarkdownSourceLines.range(position, in: rows) else { continue }
            var span = NSRange(indices, in: source)
            span.location += range.location
            guard span.length > 0, span.upperBound <= range.upperBound else { continue }
            if let id = block.quoteIDs.last {
                if let quote = quotes[id] {
                    quotes[id]?.extent = NSUnionRange(quote.extent, span)
                } else {
                    let simple =
                        block.quoteDepth == 1 && run.presentationIntent?.components.count == 2 && !block.code
                        && block.heading == nil
                    let kind = simple ? GitHubAlert.marker(run, in: parsed, lines: lines) : nil
                    quotes[id] = .init(extent: span, kind: kind, marker: span)
                }
            }
            if block.code {
                styleCode(text, span: span, language: block.language)
                continue
            }
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.blockHTML) {
                text.addAttribute(Self.verbatim, value: true, range: span)
                if live { styleDisclosure(in: text, span: span) }
                continue
            }
            if let literal = math.literal(run, at: position) {
                var formula = NSRange(literal, in: source)
                formula.location += range.location
                text.addAttributes(
                    [
                        .font: mono, .backgroundColor: ReaderTextStyle.codeBackground,
                        Self.verbatim: true,
                    ], range: formula)
            }
            guard position.startLine == position.endLine else { continue }
            if !NSLocationInRange(span.location, line) {
                finishLine()
                tags.removeAll(keepingCapacity: true)
                let row = rows[position.startLine - 1]
                line = NSRange(row.startIndex..<row.endIndex, in: source)
                line.location += range.location
                tableLine = block.table != nil && block.listItem == nil && block.quoteDepth == 0
                font = styleLine(text, line: line, block: block)
                cursor = line.location
                if block.listItem != nil {
                    let prefix = raw.range(
                        of: #"^\s*(?:>\s*)*(?:[-+*]|\d+[.)])\s+"#,
                        options: .regularExpression, range: line)
                    if prefix.location != NSNotFound {
                        cursor = prefix.upperBound
                        listPrefix = prefix
                    }
                }
            }
            markGap(to: span.location)
            cursor = span.upperBound
            if intent.contains(.inlineHTML) {
                let tag = raw.substring(with: span).lowercased()
                let names = ["u", "ins", "kbd", "sub", "sup", "del", "s", "b", "strong", "i", "em", "code"]
                if let name = names.first(where: { tag == "<" + $0 + ">" }) {
                    tags.append((name, span))
                } else if let open = tags.last, tag == "</" + open.name + ">", open.range.upperBound < span.location {
                    tags.removeLast()
                    let content = NSRange(open.range.upperBound..<span.location)
                    if live {
                        text.enumerateAttribute(.font, in: content) { value, part, _ in
                            guard let font = value as? NSFont, font.pointSize > 1 else { return }
                            text.addAttributes(ReaderHTML.inlineStyle(formats: [open.name], font: font), range: part)
                        }
                    }
                    mark(open.range, font: font, in: text)
                    mark(span, font: font, in: text)
                }
                continue
            }
            var attributes = ReaderTextStyle.attributes(
                for: run, block: block, scale: scale, sourceFont: live ? nil : font)
            // Show the target on hover, but keep clicks available for editing the label.
            attributes.removeValue(forKey: .link)
            if let target = run.link ?? run.imageURL { attributes[.toolTip] = target.absoluteString }
            text.addAttributes(attributes, range: span)
            if !notes.definitions.isEmpty, !intent.contains(.code), run.link == nil, run.imageURL == nil {
                let content = raw.substring(with: span)
                for match in FootnoteSection.reference.matches(in: content, range: NSRange(0..<span.length)) {
                    let key = (content as NSString).substring(with: match.range(at: 1)).lowercased()
                    guard let note = notes.definitions[key] else { continue }
                    let ref = NSRange(location: span.location + match.range.location, length: match.range.length)
                    guard ref.location == 0 || raw.character(at: ref.location - 1) != 92 else { continue }
                    var attrs: [NSAttributedString.Key: Any] = [
                        .foregroundColor: NSColor.linkColor, .toolTip: note.source,
                    ]
                    if live {
                        attrs[.baselineOffset] = 4 * scale
                        attrs[.font] = NSFont.systemFont(ofSize: 12 * scale, weight: .medium)
                    }
                    text.addAttributes(attrs, range: ref)
                }
            }
            if live, tableLine {
                var rest = span
                while rest.length > 0 {
                    let escape = raw.range(of: "\\|", range: rest)
                    guard escape.location != NSNotFound else { break }
                    mark(NSRange(location: escape.location, length: 1), font: font, in: text)
                    rest = NSRange(escape.upperBound..<rest.upperBound)
                }
            }
        }
        finishLine()
        for removed in notes.removed {
            var definition = NSRange(removed, in: source)
            definition.location += range.location
            text.addAttribute(Self.verbatim, value: true, range: definition)
            let prefix = raw.range(of: "]:", range: definition)
            if prefix.location != NSNotFound {
                text.addAttribute(
                    .foregroundColor, value: NSColor.linkColor, range: NSRange(definition.location..<prefix.upperBound))
            }
        }
        for quote in quotes.values {
            let extent = NSIntersectionRange(raw.lineRange(for: quote.extent), range)
            if live { text.addAttribute(MarkdownWritingBlocks.rail, value: scale, range: extent) }
            guard let kind = quote.kind else { continue }
            let heading = NSRange(extent.location..<quote.marker.upperBound)
            if live {
                text.addAttribute(ReaderTextStyle.quoteTint, value: kind.color, range: extent)
                text.addAttribute(MarkdownWritingBlocks.title, value: kind.rawValue, range: heading)
                mark(heading, font: mono, in: text)
            } else {
                text.addAttribute(.foregroundColor, value: kind.color, range: heading)
            }
        }
        for (first, last, columns) in tables.values where rows.indices.contains(first) && rows.indices.contains(last) {
            var end = last
            while rows.indices.contains(end + 1), rows[end + 1].contains("|"),
                rows[end + 1].allSatisfy({ $0.isWhitespace || $0 == "|" })
            { end += 1 }
            var extent = NSRange(rows[first].startIndex..<rows[end].endIndex, in: source)
            extent.location += range.location
            let table = MarkdownWritingTable(columns: columns, source: raw.substring(with: extent) as NSString)
            text.addAttribute(MarkdownWritingTable.key, value: table, range: extent)
            let separator = rows[first + 1]
            var delimiter = NSRange(separator.startIndex..<separator.endIndex, in: source)
            delimiter.location += range.location
            mark(delimiter, font: mono, in: text)
        }
    }

    // Keep details open while writing. Only the exact, safe structure from
    // Insert gets presentation styling. Arbitrary HTML remains visible text.
    private static let disclosure = try! NSRegularExpression(
        pattern: #"(?im)^ {0,3}(?:</?details>|<summary>([^<>\r\n]+)</summary>)[ \t]*$"#)

    private func styleDisclosure(in text: NSTextStorage, span: NSRange) {
        let html = text.mutableString.substring(with: span)
        guard
            html.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("<details>")
                || html.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "</details>"
        else { return }
        for match in Self.disclosure.matches(in: html, range: NSRange(0..<span.length)) {
            let line = NSRange(location: span.location + match.range.location, length: match.range.length)
            text.addAttributes([.font: mono, .foregroundColor: NSColor.secondaryLabelColor], range: line)
            let label = match.range(at: 1)
            if label.location != NSNotFound {
                let body = NSRange(location: span.location + label.location, length: label.length)
                text.addAttributes(
                    [
                        .foregroundColor: NSColor.labelColor,
                        .font: NSFont.systemFont(ofSize: 16 * scale, weight: .semibold),
                    ], range: body)
                mark(NSRange(line.location..<body.location), font: mono, in: text)
                mark(NSRange(body.upperBound..<line.upperBound), font: mono, in: text)
            }
        }
    }

    private func styleLine(_ text: NSTextStorage, line: NSRange, block: MarkdownBlock) -> NSFont {
        if let level = block.heading, level <= 2, line.length > 0, text.mutableString.character(at: line.location) != 35
        {
            let end = text.mutableString.lineRange(for: line).upperBound
            text.addAttribute(Self.setextTitle, value: true, range: NSRange(line.upperBound..<end))
        }
        if live {
            let style = ReaderTextStyle.paragraphStyle(for: block, first: line.location == 0)
            // Blank lines are still present in the source buffer.
            if block.heading == nil && block.listItem == nil { style.paragraphSpacing = 0 }
            if block.listItem != nil { style.headIndent = style.firstLineHeadIndent + 27 }
            ReaderTextStyle.scaleParagraph(style, by: scale)
            text.addAttribute(.paragraphStyle, value: style, range: line)
            return .systemFont(ofSize: CGFloat(size.rawValue))
        }
        guard block.heading != nil else { return mono }
        let font = NSFont.monospacedSystemFont(ofSize: mono.pointSize, weight: .semibold)
        text.addAttributes([.foregroundColor: Self.headingInk, .font: font], range: line)
        return font
    }

    private func styleList(_ text: NSTextStorage, prefix: NSRange, line: NSRange) {
        let rest = NSRange(prefix.upperBound..<line.upperBound)
        let task = text.mutableString.range(of: #"^\[[ xX]\](?=\s|$)"#, options: .regularExpression, range: rest)
        guard task.location != NSNotFound else {
            if live { text.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: prefix) }
            return
        }
        // Expose just the editable character of a parsed task in both Live and Source.
        let checked = text.mutableString.character(at: task.location + 1) != 32
        text.addAttribute(Self.taskState, value: checked, range: NSRange(location: task.location + 1, length: 1))
        guard live else { return }
        text.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: task)
        mark(prefix, font: mono, in: text)
        if checked {
            text.addAttribute(
                .strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                range: NSRange(task.upperBound..<line.upperBound))
        }
    }

    private func styleCode(_ text: NSTextStorage, span: NSRange, language: String?) {
        let raw = text.mutableString
        text.addAttributes(
            [Self.verbatim: true, .font: mono, .backgroundColor: ReaderTextStyle.codeBackground], range: span)
        var code = span
        let first = NSIntersectionRange(raw.lineRange(for: NSRange(location: span.location, length: 0)), span)
        let opening = raw.substring(with: first)
        if let marker = opening.first, marker == "`" || marker == "~" {
            let fence = opening.prefix { $0 == marker }
            guard fence.count >= 3 else { return }
            mark(first, font: mono, in: text)
            code = NSRange(first.upperBound..<span.upperBound)
            if code.length > 0 {
                let last = NSIntersectionRange(
                    raw.lineRange(for: NSRange(location: span.upperBound - 1, length: 1)), code)
                // Foundation omits the first quote prefix from the span but keeps later
                // ones. Never treat a quoted closing fence as a JS template literal.
                let openingLine = raw.lineRange(for: NSRange(location: span.location, length: 0))
                let prefix = raw.substring(with: NSRange(openingLine.location..<span.location))
                let line = raw.substring(with: last)
                let closing = line.drop(while: { $0 == ">" || $0 == " " || $0 == "\t" })
                let indentation = line[..<closing.startIndex]
                let markers = closing.prefix { $0 == marker }
                if markers.count >= fence.count, closing.dropFirst(markers.count).allSatisfy(\.isWhitespace),
                    prefix.filter({ $0 == ">" }).count == indentation.filter({ $0 == ">" }).count
                {
                    let start = last.location + indentation.utf16.count
                    mark(NSRange(location: start, length: markers.count), font: mono, in: text)
                    code.length -= last.length
                }
            }
        }
        if let language { CodeHighlighter.highlight(text, range: code, language: language) }
    }
}
