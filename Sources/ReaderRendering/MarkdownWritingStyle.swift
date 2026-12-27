import AppKit

/// Styles a plain text editor in place. Markdown always occupies its original
/// UTF-16 range, including when a delimiter is visually collapsed.
@MainActor
public final class MarkdownWritingStyle: NSObject {
    private static let syntax = NSAttributedString.Key("WritingSyntaxFont")
    private static let verbatim = NSAttributedString.Key("WritingVerbatim")
    private static let heading = #"^ {0,3}#{1,6}(?:[ \t\r\n]|$)"#
    private static let underline = #"^ {0,3}(?:=+|-+)[ \t]*(?:[\r\n]|$)"#
    /// Every line of one paragraph or heading shares an object.
    private static let block = NSAttributedString.Key("WritingBlock")
    // A definition inside a quote or list applies to the whole document too.
    private static let containers = #"^(?:[ \t]*(?:>|(?:[-+*]|[0-9]{1,9}[.)])[ \t]))*[ \t]*"#
    private static let linkDefinition = try! NSRegularExpression(
        pattern: "(?m)" + containers + #"(\[[^\]^\r\n][^\]\r\n]*\]:[ \t]*(?:\r\n?|\n)?[ \t]*\S+[^\r\n]*)"#)
    private static let completeDefinition =
        #"^\[[^\]]+\]:\s*(?:<[^<>\r\n]*>|[^\s<]\S*)(?:[ \t]+(?:"[^"]*"|'[^']*'|\([^()]*\)))?[ \t]*$"#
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
    // References resolve against the latest parse of the whole document.
    private var definitions: [NSRange] = []
    private var footnotes: [String: String] = [:]
    private var links = ""
    /// The characters parsed again by the latest call to apply.
    package private(set) var restyled: NSRange?

    package func resizeTables(in view: NSTextView) {
        guard live, !applying, !view.hasMarkedText(), let text = view.textStorage,
            let container = view.textContainer
        else { return }
        let width = container.size.width - 2 * container.lineFragmentPadding
        guard width != tableWidth, width > 0 else { return }
        applying = true
        tableWidth = width
        text.beginEditing()
        MarkdownWritingTable.layout(
            in: text, changed: NSRange(0..<text.length), width: width, scale: scale, resizing: true)
        text.endEditing()
        applying = false
    }

    public override init() { super.init() }

    @objc private func changed(_ note: Notification) {
        guard let storage, storage.editedMask.contains(.editedCharacters) else { return }
        let edit = storage.editedRange
        let delta = storage.changeInLength
        // A definition can disappear without leaving any styled characters.
        // Track the old ranges so references elsewhere are styled again too.
        var defines = false
        for index in definitions.indices {
            if edit.upperBound - delta < definitions[index].location {
                definitions[index].location += delta
            } else if edit.location <= definitions[index].upperBound {
                defines = true
            }
        }
        if defines {
            dirty = NSRange(0..<storage.length)
        } else if let pending = dirty {
            // An input method edits several times before a style can apply.
            let end = pending.upperBound <= edit.location ? pending.upperBound : pending.upperBound + delta
            dirty = NSRange(min(pending.location, edit.location)..<max(end, edit.upperBound))
        } else {
            dirty = edit
        }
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
        restyled = region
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

    /// A block whose text is never Markdown. While an edge is untouched, an
    /// edit beyond it cannot change the block.
    private final class LiteralBlock: NSObject {
        let length: Int
        let open: Bool
        let fenced: Bool

        init(length: Int, open: Bool, fenced: Bool) {
            self.length = length
            self.open = open
            self.fenced = fenced
        }
    }

    private static func literal(at index: Int, in text: NSTextStorage) -> (block: LiteralBlock, span: NSRange)? {
        guard index >= 0, index < text.length,
            let block = text.attribute(verbatim, at: index, effectiveRange: nil) as? LiteralBlock
        else { return nil }
        // Only a match may search for its extent. A missing value can span the document.
        var span = NSRange()
        _ = text.attribute(verbatim, at: index, longestEffectiveRange: &span, in: NSRange(0..<text.length))
        return (block, span)
    }

    // Constructs that can reach any distance: fences, display math, comments
    // and raw HTML, and definitions of footnotes and links.
    private static let distant =
        #"\x60{3}|~{3}|\$\$|<!--|(?mi:^ {0,3}<(?:script|pre|style|textarea|[!?])|"#
        + containers + #"\[[^\]\r\n]+\]:)"#

    /// Keep ordinary typing local. The result covers every block that the
    /// edited lines belonged to before the edit or belong to now.
    private func affectedRange(in text: NSTextStorage, edit: NSRange) -> NSRange {
        let source = text.mutableString
        let full = NSRange(location: 0, length: source.length)
        // Include both halves when Return splits a formatted paragraph.
        var region = source.paragraphRange(for: NSRange(edit.location..<min(edit.upperBound + 1, source.length)))
        // Matching inside a mutable string copies all of it, so copy the line first.
        func contains(_ pattern: String, in range: NSRange) -> Bool {
            source.substring(with: range).range(of: pattern, options: .regularExpression) != nil
        }
        // Front matter ends at the first delimiter after an opening line.
        let opening = source.paragraphRange(for: NSRange())
        if contains(#"^\x{feff}?---[ \t]*[\r\n]"#, in: opening) {
            let closing = source.range(
                of: #"(?m)^(?:---|\.\.\.)[ \t]*$"#, options: .regularExpression,
                range: NSRange(opening.upperBound..<source.length))
            if closing.location != NSNotFound, region.location <= closing.upperBound { return full }
        }
        if let (block, before) = Self.literal(at: region.location - 1, in: text), block.fenced, !block.open,
            let (next, after) = Self.literal(at: region.upperBound, in: text), next === block,
            !contains(#"\x60{3}|~{3}"#, in: region)
        {
            return source.paragraphRange(for: NSRange(before.location..<after.upperBound))
        }

        func space(at index: Int) -> Bool { [9, 10, 13, 32].contains(source.character(at: index)) }
        func line(before index: Int) -> NSRange? {
            guard index > 0 else { return nil }
            let row = source.paragraphRange(for: NSRange(location: index - 1, length: 0))
            if let (block, span) = Self.literal(at: row.location, in: text), block.fenced, !block.open,
                span.length == block.length, row.upperBound >= span.upperBound
            {
                return nil
            }
            return row
        }
        func line(after index: Int) -> NSRange? {
            guard index < source.length else { return nil }
            let row = source.paragraphRange(for: NSRange(location: index, length: 0))
            // An indented fence can become part of a list item above it.
            if let (block, span) = Self.literal(at: row.location, in: text), block.fenced,
                span == NSRange(location: row.location, length: block.length)
            {
                return nil
            }
            return row
        }
        func blank(_ row: NSRange) -> Bool {
            (row.location..<row.upperBound).allSatisfy(space)
        }
        // Four spaces can mean a nested list or indented code. Keep the parent
        // and its indented children together when either one changes.
        func continues(_ row: NSRange) -> Bool {
            blank(row) || [9, 32].contains(source.character(at: row.location))
        }
        func number(_ row: NSRange) -> Int? {
            let line = source.substring(with: row)
            return line.range(of: #"^ {0,3}[0-9]{1,9}(?=[.)][ \t]+\S)"#, options: .regularExpression)
                .flatMap { Int(line[$0].trimmingCharacters(in: .whitespaces)) }
        }
        // Whether the line always starts a block of its own.
        func opens(_ row: NSRange) -> Bool {
            if var value = number(row) {
                // Only a list starting at one can interrupt a paragraph.
                var start = row.location
                var wrapped = false
                while value != 1 {
                    guard let previous = line(before: start), !blank(previous) else { return !wrapped }
                    if let next = number(previous) {
                        value = next
                        wrapped = false
                    } else if continues(previous) {
                        wrapped = true
                    } else {
                        return wrapped ? contains(#"^[-+*][ \t]+\S"#, in: previous) : opens(previous)
                    }
                    start = previous.location
                }
                return true
            }
            return contains(#"^ {0,3}(?:>|[-+*][ \t]+\S)"#, in: row) || ends(row)
        }
        func rule(_ row: NSRange) -> Bool {
            contains(#"^ {0,3}([-_*])(?:[ \t]*\1){2,}[ \t]*(?:[\r\n]|$)"#, in: row)
        }
        func underline(_ row: NSRange) -> Bool {
            contains(Self.underline, in: row)
        }
        func ends(_ row: NSRange) -> Bool {
            contains(Self.heading, in: row) || rule(row)
        }
        // Quote style depends on its opening line, and a cell can move every
        // column of its table. Both reach all of their neighboring lines.
        func groups(_ row: NSRange) -> Bool {
            contains(#"^ {0,3}>|\|"#, in: row)
                || text.attribute(MarkdownWritingBlocks.rail, at: row.location, effectiveRange: nil) != nil
                || text.attribute(MarkdownWritingTable.key, at: row.location, effectiveRange: nil) != nil
        }
        var blocks = Set<ObjectIdentifier>()
        func members(_ row: NSRange) -> Set<ObjectIdentifier> {
            var found = Set<ObjectIdentifier>()
            text.enumerateAttribute(Self.block, in: row) { value, _, _ in
                if let value { found.insert(ObjectIdentifier(value as AnyObject)) }
            }
            return found
        }
        func include(_ row: NSRange) {
            region = NSUnionRange(region, row)
            blocks.formUnion(members(row))
        }
        include(region)
        // An edit can detach the lines next to it from their old block.
        if let row = line(before: region.location), !blank(row) { include(row) }
        if let row = line(after: region.upperBound), !blank(row) { include(row) }
        while let row = line(before: region.location) {
            let first = source.paragraphRange(for: NSRange(location: region.location, length: 0))
            guard
                continues(first)
                    || !blank(row)
                        && (groups(row) || !ends(row) && (!opens(first) || underline(first))
                            || !blocks.isDisjoint(with: members(row)))
            else { break }
            include(row)
        }
        while region.length > 0, let row = line(after: region.upperBound) {
            let last = source.paragraphRange(for: NSRange(location: region.upperBound - 1, length: 0))
            guard
                continues(row) || !blocks.isDisjoint(with: members(row))
                    || !blank(last)
                        && (groups(row) || !ends(last) && (!opens(row) || underline(row))
                            || contains(#"(?m)^ {0,3}<"#, in: region))
            else { break }
            include(row)
        }

        if contains(Self.distant, in: region) { return full }
        var verbatim = false
        text.enumerateAttribute(Self.verbatim, in: region) { value, _, stop in
            if value != nil {
                verbatim = true
                stop.pointee = true
            }
        }
        // Text after an unfinished fence or comment belongs to it, even when
        // blank lines separate them. The edit may have removed the end, which
        // also turns front matter back into Markdown.
        if let previous = (0..<region.location).last(where: { !space(at: $0) }),
            let (block, span) = Self.literal(at: previous, in: text), block.open || span.length != block.length
        {
            verbatim = true
        }
        return verbatim ? full : region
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
            let header = LiteralBlock(length: metadata.headerRange.length, open: false, fenced: false)
            text.addAttributes([Self.verbatim: header, .font: mono], range: metadata.headerRange)
        }
        let markdown = metadata?.maskingHeader(in: source) ?? source
        var lines = MarkdownSourceLines(source)
        let rows = lines.rows
        let notes = FootnoteSection(markdown, original: lines)
        let whole = range.location == 0 && range.length == text.length
        if whole { footnotes = notes.definitions.mapValues(\.source) }
        var body = live ? MarkdownWritingTable.markingEmptyHeaders(in: notes.body) : notes.body
        if !whole, !links.isEmpty, body.contains("[") { body += "\n\n" + links }
        var math = MarkdownMath()
        guard let parsed = try? math.parse(body, original: lines) else { return }
        var quotes: [Int: MarkdownWritingBlocks.Quote] = [:]
        // The lines of front matter exclude its two delimiters.
        var ruleStart = metadata.map { $0.lines.count + 2 } ?? 0
        var tables: [Int: (first: Int, last: Int, columns: [PresentationIntent.TableColumn])] = [:]
        let raw = text.mutableString
        var line = NSRange()
        var cursor = 0
        var font = NSFont.systemFont(ofSize: CGFloat(size.rawValue))
        var tags: [(name: String, range: NSRange)] = []
        var listPrefix: NSRange?
        var tableLine = false
        var member: (id: Int?, object: NSObject, end: Int) = (nil, NSObject(), 0)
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
            // A title's underline can look like the rule of the next run.
            let title =
                block.heading != nil && rows.indices.contains(position.startLine - 1)
                && rows[position.startLine - 1].range(of: Self.heading, options: .regularExpression) == nil
            ruleStart = max(ruleStart, position.endLine + (title ? 1 : 0))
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
                styleCode(
                    text, span: span, language: block.language,
                    nested: block.listItem != nil || block.quoteDepth > 0)
                continue
            }
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.blockHTML) {
                let html = raw.substring(with: span).lowercased()
                let end = FootnoteSection.htmlPairs.first { html.hasPrefix($0.0) }?.1
                let literal = LiteralBlock(
                    length: span.length, open: end.map { !html.contains($0) } ?? false, fenced: false)
                text.addAttribute(Self.verbatim, value: literal, range: span)
                if live { styleDisclosure(in: text, span: span) }
                continue
            }
            if span.upperBound > member.end {
                let id = run.presentationIntent?.components.first?.identity
                if id == nil || id != member.id { member.object = NSObject() }
                member.id = id
                let lines = raw.paragraphRange(for: span)
                member.end = lines.upperBound
                text.addAttribute(Self.block, value: member.object, range: lines)
            }
            if let literal = math.literal(run, at: position) {
                var formula = NSRange(literal, in: source)
                formula.location += range.location
                text.addAttributes([.font: mono, .backgroundColor: ReaderTextStyle.codeBackground], range: formula)
                // Display math can continue on other lines.
                if source[literal].hasPrefix("$$") { text.addAttribute(Self.verbatim, value: true, range: formula) }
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
            if !footnotes.isEmpty, !intent.contains(.code), run.link == nil, run.imageURL == nil {
                let content = raw.substring(with: span)
                for match in FootnoteSection.reference.matches(in: content, range: NSRange(0..<span.length)) {
                    let key = (content as NSString).substring(with: match.range(at: 1)).lowercased()
                    guard let note = footnotes[key] else { continue }
                    let ref = NSRange(location: span.location + match.range.location, length: match.range.length)
                    guard ref.location == 0 || raw.character(at: ref.location - 1) != 92 else { continue }
                    var attrs: [NSAttributedString.Key: Any] = [
                        .foregroundColor: NSColor.linkColor, .toolTip: note,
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
        if whole {
            // The parser drops link definitions, so most have no block. It can
            // report text below a definition on the definition's own line. A
            // definition cannot interrupt a paragraph, but it can start one.
            func member(at index: Int) -> NSObject? {
                text.attribute(Self.block, at: index, effectiveRange: nil) as? NSObject
            }
            var found: [NSRange] = []
            var addresses: [String] = []
            for match in Self.linkDefinition.matches(in: source, range: range) {
                let start = match.range.location
                guard text.attribute(Self.verbatim, at: start, effectiveRange: nil) == nil else { continue }
                let definition = raw.substring(with: match.range(at: 1))
                if let block = member(at: start) {
                    let follows = found.last.map { raw.paragraphRange(for: $0).upperBound == start } ?? false
                    guard follows || start == 0 || member(at: start - 1) !== block,
                        definition.range(of: Self.completeDefinition, options: .regularExpression) != nil
                    else { continue }
                }
                found.append(match.range)
                addresses.append(definition)
            }
            links = addresses.joined(separator: "\n")
            definitions = notes.removed.map { NSRange($0, in: source) } + found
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

    private func styleCode(_ text: NSTextStorage, span: NSRange, language: String?, nested: Bool) {
        let raw = text.mutableString
        var closed = false
        var fenced = false
        defer {
            if fenced && !nested {
                let block = LiteralBlock(length: span.length, open: !closed, fenced: true)
                text.addAttribute(Self.verbatim, value: block, range: span)
            }
        }
        text.addAttributes(
            [Self.verbatim: true, .font: mono, .backgroundColor: ReaderTextStyle.codeBackground], range: span)
        var code = span
        let first = NSIntersectionRange(raw.lineRange(for: NSRange(location: span.location, length: 0)), span)
        let opening = raw.substring(with: first)
        if let marker = opening.first, marker == "`" || marker == "~" {
            let fence = opening.prefix { $0 == marker }
            guard fence.count >= 3 else { return }
            fenced = true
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
                    closed = true
                    let start = last.location + indentation.utf16.count
                    mark(NSRange(location: start, length: markers.count), font: mono, in: text)
                    code.length -= last.length
                }
            }
        }
        if let language { CodeHighlighter.highlight(text, range: code, language: language) }
    }
}
