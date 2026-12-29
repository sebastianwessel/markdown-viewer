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
    // Only standalone, one-line definitions can be reused outside their
    // original container. Let the Markdown parser resolve every other form.
    private static let standaloneDefinition = #"^\[[^\[\]\\\r\n]+\]:[ \t]*\S"#
    package static let closedFence = NSAttributedString.Key("WritingClosedFence")
    package static let taskState = NSAttributedString.Key("WritingTaskState")
    private static let collapsed = NSFont.systemFont(ofSize: 0.1)
    private static let headingInk = NSColor.readerColor(light: 0x174C98, dark: 0x96C5FF)
    private weak var storage: NSTextStorage?
    package private(set) var header = NSRange()
    package private(set) var bodyStart = 0
    package private(set) var headerVisible = false
    package var foldsHeader = false
    package var expandHeader = false
    package var canFoldHeader: Bool {
        foldsHeader && header.length > 0 && bodyStart < (storage?.length ?? 0)
    }
    private var focus = NSRange()
    private var placeholder: NSRange?
    private var live = false
    package private(set) var size = ReaderTextSize.standard
    private var dirty: NSRange?
    private var applying = false
    private var tableWidth: CGFloat = 0
    private var reusedImages = [URL: NSImage]()
    package var imageDirectory: URL?
    package var imageSyntaxLength: ((String) -> Int?)?
    package var loadedImage: ((URL) -> NSImage?)?
    // References resolve against the latest parse of the whole document.
    private var definitions: [NSRange] = []
    private var footnotes: [String: String] = [:]
    private var referenceRanges: [NSRange] = []
    private var renumberNotes = false
    private var noteNumbers: [String: Int] = [:]
    private var standaloneLinks: String?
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
        fitIllustrations(in: text, range: NSRange(0..<text.length), width: width, appearance: view.effectiveAppearance)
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
        for index in referenceRanges.indices {
            if edit.upperBound - delta < referenceRanges[index].location {
                referenceRanges[index].location += delta
            } else if edit.location <= referenceRanges[index].upperBound {
                defines = true
            }
        }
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
        if live { paragraph.minimumLineHeight = Self.liveLineHeight * scale } else { paragraph.lineSpacing = 3 * scale }
        var base: [NSAttributedString.Key: Any] = [
            .font: live ? NSFont.systemFont(ofSize: CGFloat(size.rawValue)) : mono,
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let region = reset ? full : dirty.map { affectedRange(in: text, edit: $0) }
        restyled = nil
        dirty = nil
        var changed = NSIntersectionRange(focus, full)
        text.beginEditing()
        if !reset, focus.length > 0 {
            reveal(false, in: NSIntersectionRange(focus, full), text: text)
        }
        func refresh(_ range: NSRange) {
            restyled = restyled.map { NSUnionRange($0, range) } ?? range
            if range.location == 0 {
                header = NSRange()
                bodyStart = 0
            }
            guard range.length > 0 else { return }
            changed = changed.length > 0 ? NSUnionRange(changed, range) : range
            if live, imageDirectory != nil, !reset {
                text.enumerateAttribute(WritingIllustration.key, in: range) { value, _, _ in
                    guard let image = value as? WritingIllustration, let url = image.reference,
                        let resolved = image.resolvedImage
                    else { return }
                    reusedImages[url] = resolved
                }
            }
            text.setAttributes(base, range: range)
            style(text, range: range)
            reusedImages.removeAll(keepingCapacity: true)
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
        if renumberNotes {
            renumberNotes = false
            refresh(full)
        }
        if header.length > 0 {
            let visible = !live || !canFoldHeader || expandHeader || selection.location < bodyStart
            if visible != headerVisible || restyled?.location == 0 {
                styleHeader(in: text, visible: visible, paragraph: paragraph)
                headerVisible = visible
            }
        } else {
            headerVisible = false
            expandHeader = false
        }
        if let placeholder, placeholder.length == 2 {
            let opening = NSRange((placeholder.location - 2)..<placeholder.location)
            let font = NSFont.systemFont(ofSize: CGFloat(size.rawValue), weight: bold ? .semibold : .regular)
            text.addAttributes([.font: font, .foregroundColor: NSColor.secondaryLabelColor], range: opening)
            mark(placeholder, font: font, in: text)
        }
        focus = live && pendingClosingMarker == nil ? syntaxToReveal(at: selection, in: text) : NSRange()
        if focus.length > 0 { reveal(true, in: focus, text: text, selecting: selection.length > 0) }
        if live, let container = view.textContainer {
            if focus.length > 0 { changed = changed.length > 0 ? NSUnionRange(changed, focus) : focus }
            let width = container.size.width - 2 * container.lineFragmentPadding
            if width != tableWidth { changed = full }
            tableWidth = width
            if changed.length > 0 {
                fitIllustrations(in: text, range: changed, width: width, appearance: view.effectiveAppearance)
                MarkdownWritingTable.layout(in: text, changed: changed, width: width, scale: scale)
            }
        }
        if live, changed.length > 0 {
            text.enumerateAttribute(Self.foldedRow, in: changed) { value, span, _ in
                guard value != nil else { return }
                let row = NSMutableParagraphStyle()
                if NSIntersectionRange(focus, span).length == 0 {
                    row.maximumLineHeight = Self.foldedHeight
                } else {
                    row.minimumLineHeight = Self.liveLineHeight * scale
                }
                text.addAttribute(.paragraphStyle, value: row, range: span)
            }
        }
        text.endEditing()

        // A structural edit can switch untouched lines between monospace and
        // proportional fonts. Drop their cached glyph IDs along with the edit,
        // so the old font's glyphs aren't drawn until the next window resize.
        if let region = restyled, region.length > 0, !reset {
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
    /// Return at the visual end of a formatted task must leave its closing
    /// delimiters on this line. Never skip visible characters in Source.
    package func hasFoldedEnding(at caret: NSRange) -> Bool {
        guard live, caret.length == 0, let text = storage, caret.location < text.length,
            let font = text.attribute(.font, at: caret.location, effectiveRange: nil) as? NSFont, font == Self.collapsed
        else { return false }
        var end = 0
        text.mutableString.getLineStart(nil, end: nil, contentsEnd: &end, for: caret)
        let suffix = text.mutableString.substring(with: NSRange(caret.location..<end))
        return !suffix.isEmpty && suffix.allSatisfy { "*_~`".contains($0) }
    }

    private func syntaxToReveal(at selection: NSRange, in text: NSTextStorage) -> NSRange {
        let full = NSRange(location: 0, length: text.length)
        guard selection.location <= text.length else { return NSRange() }
        func marker(at index: Int) -> NSRange? {
            var range = NSRange()
            guard full.contains(index), text.attribute(Self.syntax, at: index, effectiveRange: &range) != nil else {
                return nil
            }
            for key in [WritingIllustration.key, MarkdownWritingBlocks.marker, MarkdownWritingBlocks.substitution] {
                if text.attribute(key, at: index, effectiveRange: nil) != nil {
                    _ = text.attribute(key, at: index, longestEffectiveRange: &range, in: full)
                    return range
                }
            }
            return range
        }
        if selection.length == 0 {
            // A whole-line control reveals its original spelling at either
            // boundary, including the end of the document.
            for index in [selection.location, selection.location - 1] where full.contains(index) {
                if text.attribute(Self.foldedRow, at: index, effectiveRange: nil) != nil
                    || text.attribute(MarkdownWritingBlocks.title, at: index, effectiveRange: nil) != nil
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
    static let liveLineHeight: CGFloat = 24
    static func liveCodeFont(scale: CGFloat) -> NSFont {
        .monospacedSystemFont(ofSize: 14 * scale, weight: .regular)
    }
    private var mono: NSFont {
        live ? Self.liveCodeFont(scale: scale) : .monospacedSystemFont(ofSize: 13 * scale, weight: .regular)
    }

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
        #"\x60{3}|~{3}|\$\$|<!--|\]:|(?mi:^ {0,3}<(?:script|pre|style|textarea|[!?]))"#

    /// Keep ordinary typing local. The result covers every block that the
    /// edited lines belonged to before the edit or belong to now.
    private func isSingleBlock(_ line: NSRange, text: NSTextStorage) -> Bool {
        guard line.length > 0,
            let first = text.attribute(Self.block, at: line.location, effectiveRange: nil) as? NSObject,
            let last = text.attribute(Self.block, at: line.upperBound - 1, effectiveRange: nil) as? NSObject
        else { return false }
        return first === last
    }

    private func affectedRange(in text: NSTextStorage, edit: NSRange) -> NSRange {
        let source = text.mutableString
        let full = NSRange(location: 0, length: source.length)
        // Include both halves when Return splits a formatted paragraph.
        var region = source.paragraphRange(for: NSRange(edit.location..<min(edit.upperBound + 1, source.length)))
        // Blank lines following the closing delimiter belong to the folded header.
        if header.length > 0, region.location < bodyStart { return full }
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
        // The parser numbers ordered items from the first source marker
        // in its slice. Repeated "1." markers and structural list edits
        // need the parent list. Keep ordinary edits in sequential lists local.
        let first = source.paragraphRange(for: NSRange(location: edit.location, length: 0))
        let simple =
            number(first) != nil && edit.location > first.location && edit.upperBound < first.upperBound
            && text.attribute(MarkdownWritingBlocks.marker, at: edit.location - 1, effectiveRange: nil) == nil
            && isSingleBlock(first, text: text)
        let listStructure = live && !simple
        // Quote style depends on its opening line, and a cell can move every
        // column of its table. Both reach all of their neighboring lines.
        func groups(_ row: NSRange) -> Bool {
            if live, let value = number(row) {
                let marker =
                    text.attribute(MarkdownWritingBlocks.marker, at: row.location, effectiveRange: nil) as? String
                if listStructure || marker?.hasPrefix("\(value).") != true { return true }
            }
            return contains(#"^ {0,3}>|\|"#, in: row)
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
                continues(first) || (!blank(row) && number(first) != nil && groups(first))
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
        if standaloneLinks == nil, source.substring(with: region).contains("[") { return full }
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

    package func restoreVisibleSyntax(in text: NSTextStorage, within span: NSRange) {
        let visible = NSIntersectionRange(focus, span)
        if visible.length > 0 { reveal(true, in: visible, text: text) }
    }

    private func reveal(_ visible: Bool, in range: NSRange, text: NSTextStorage, selecting: Bool = false) {
        text.enumerateAttribute(MarkdownWritingBlocks.substitution, in: range) { value, span, _ in
            guard let label = value as? NSAttributedString else { return }
            let first = NSRange(location: span.location, length: 1)
            if visible {
                text.removeAttribute(.kern, range: first)
            } else {
                text.addAttribute(.kern, value: label.size().width, range: first)
            }
        }
        text.enumerateAttribute(Self.syntax, in: range) { value, span, _ in
            guard let font = value as? NSFont else { return }
            // Keep the list aligned and its checkboxes operable when dragging
            // over labels. A caret inside a marker still reveals its spelling.
            if selecting, text.attribute(MarkdownWritingBlocks.marker, at: span.location, effectiveRange: nil) != nil {
                return
            }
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

    // TextKit interprets zero maximum height as unlimited. Fold structural
    // lines below a device pixel while retaining every source offset.
    private static let foldedRow = NSAttributedString.Key("WritingFoldedRow")
    private static let foldedHeight: CGFloat = 0.0001

    private func styleHeader(in text: NSTextStorage, visible: Bool, paragraph: NSParagraphStyle) {
        let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
        if !visible {
            style.minimumLineHeight = 0
            style.maximumLineHeight = Self.foldedHeight
        }
        // Fold the leading separator with the header. Arrow navigation into
        // either reveals the original line before the user can edit it.
        let extent = NSRange(0..<bodyStart)
        text.addAttributes(
            [
                .paragraphStyle: style, .foregroundColor: visible ? NSColor.labelColor : NSColor.clear,
                .font: visible ? mono : NSFont.monospacedSystemFont(ofSize: 0.1, weight: .regular),
            ], range: extent)
        if visible {
            CodeHighlighter.highlight(text, range: header, language: "yaml")
        }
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
            header = metadata.headerRange
            bodyStart = metadata.bodyStart(in: text.mutableString)
            let header = LiteralBlock(length: metadata.headerRange.length, open: false, fenced: false)
            text.addAttributes([Self.verbatim: header, .font: mono], range: metadata.headerRange)
        }
        let markdown = metadata?.maskingHeader(in: source) ?? source
        var lines = MarkdownSourceLines(source)
        let rows = lines.rows
        var notes = FootnoteSection(markdown, original: lines)
        let whole = range.location == 0 && range.length == text.length
        if whole {
            footnotes = notes.definitions.mapValues(\.source)
            referenceRanges.removeAll(keepingCapacity: true)
            noteNumbers.removeAll(keepingCapacity: true)
        }
        var references = [NSRange]()
        var body = live ? MarkdownWritingTable.markingEmptyHeaders(in: notes.body) : notes.body
        if !whole, let links = standaloneLinks, !links.isEmpty, body.contains("[") { body += "\n\n" + links }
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
        var listPrefix: (range: NSRange, block: MarkdownBlock)?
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
            if let listPrefix { styleList(text, prefix: listPrefix.range, line: line, block: listPrefix.block) }
            listPrefix = nil
        }
        var images = [(NSRange, WritingIllustration)]()
        var sourceCursor = source.startIndex
        var followsBreak = false
        var continuation: (line: Int, offset: Int)?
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
            let mapped = lines.inlinePosition(
                for: run, content: String(parsed[run.range].characters), in: source, after: sourceCursor,
                table: block.table != nil, followsBreak: &followsBreak, continuation: &continuation)
            let recovered =
                mapped == nil && run.link != nil
                ? MarkdownSourceLines.autolinkRange(
                    in: source, for: run, text: String(parsed[run.range].characters),
                    cursor: sourceCursor, excluding: notes.removed) : nil
            guard let position = mapped ?? recovered.flatMap(lines.position) else {
                if live, run.imageURL != nil, let directory = imageDirectory, let length = imageSyntaxLength {
                    let remainder = NSRange(sourceCursor..<source.endIndex, in: source)
                    let empty = (source as NSString).range(of: "![](", range: remainder)
                    if empty.location != NSNotFound {
                        let start = empty.location + range.location
                        if let image = inlineImage(
                            in: raw, start: start, directory: directory, length: length,
                            url: run.imageURL, label: "", linked: false)
                        {
                            images.append(image)
                            sourceCursor = String.Index(utf16Offset: image.0.upperBound - range.location, in: source)
                        }
                    }
                }
                continue
            }
            // A title's underline can look like the rule of the next run.
            let title =
                block.heading != nil && rows.indices.contains(position.startLine - 1)
                && rows[position.startLine - 1].range(of: Self.heading, options: .regularExpression) == nil
            ruleStart = max(ruleStart, position.endLine + (title ? 1 : 0))
            if let table = block.table {
                if live, block.listItem == nil, block.quoteDepth == 0 {
                    let row = position.startLine - 1
                    let first = row - block.row - (block.tableHeader ? 0 : 1)
                    tables[table.id] = (first, max(first + 1, row), table.columns)
                }
            }
            guard var indices = MarkdownSourceLines.range(position, in: rows) else { continue }
            // A plain run immediately before a bare email can cover the entire
            // remaining paragraph. Keep the next run's search inside its own line.
            if !block.code, position.startLine == position.endLine,
                source[indices].contains("@") || (run.link != nil && !source[indices].hasPrefix("!["))
            {
                let content = String(parsed[run.range].characters)
                if !content.isEmpty, let exact = source[indices].range(of: content, options: .literal) {
                    indices = exact
                }
            }
            var span = NSRange(indices, in: source)
            span.location += range.location
            guard span.length > 0, span.upperBound <= range.upperBound else { continue }
            sourceCursor = max(sourceCursor, indices.upperBound)
            if live, title, block.quoteDepth == 0, block.listItem == nil, rows.indices.contains(position.endLine) {
                let underline = rows[position.endLine]
                if underline.range(of: Self.underline, options: .regularExpression) != nil {
                    var rule = NSRange(underline.startIndex..<underline.endIndex, in: source)
                    rule.location += range.location
                    mark(rule, font: mono, in: text)
                    text.addAttribute(Self.foldedRow, value: true, range: rule)
                }
            }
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
            if live, let directory = imageDirectory {
                if intent.contains(.blockHTML) || intent.contains(.inlineHTML) {
                    images += htmlImages(in: raw, span: span, directory: directory)
                } else if !intent.contains(.code), run.imageURL != nil || run.link != nil,
                    let length = imageSyntaxLength
                {
                    let start = run.imageURL != nil ? span.location - 2 : span.location
                    if start >= range.location, start >= (images.last?.0.upperBound ?? 0),
                        let image = inlineImage(
                            in: raw, start: start, directory: directory, length: length,
                            url: run.imageURL, label: String(parsed[run.range].characters), linked: run.link != nil)
                    {
                        images.append(image)
                    }
                }
            }
            if intent.contains(.blockHTML) {
                let html = raw.substring(with: span).lowercased()
                let end = FootnoteSection.htmlPairs.first { html.hasPrefix($0.0) }?.1
                let literal = LiteralBlock(
                    length: span.length, open: end.map { !html.contains($0) } ?? false, fenced: false)
                text.addAttribute(Self.verbatim, value: literal, range: span)
                if live {
                    if html.hasPrefix("<!--"), html.hasSuffix("-->"), !html.dropLast(3).contains("-->") {
                        mark(span, font: mono, in: text)
                        text.addAttribute(Self.foldedRow, value: true, range: span)
                    } else {
                        styleDisclosure(in: text, span: span)
                    }
                }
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
            guard position.startLine == position.endLine else {
                if intent.contains(.code) {
                    text.addAttributes(
                        ReaderTextStyle.attributes(
                            for: run, block: block, scale: scale,
                            sourceFont: live ? nil : mono), range: span)
                }
                continue
            }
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
                        listPrefix = (prefix, block)
                    }
                }
            }
            markGap(to: span.location)
            cursor = span.upperBound
            if intent.contains(.inlineHTML) {
                let tag = raw.substring(with: span).lowercased()
                if tag.hasPrefix("<!--"), tag.hasSuffix("-->") { mark(span, font: mono, in: text) }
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
            if live, intent.contains(.code) {
                let code = String(parsed[run.range].characters)
                if span.length == code.utf16.count + 2, raw.substring(with: span) == " " + code + " " {
                    for index in [span.location, span.upperBound - 1] {
                        let space = NSRange(location: index, length: 1)
                        text.removeAttribute(.backgroundColor, range: space)
                        mark(space, font: font, in: text)
                    }
                }
            } else if live, run.imageURL == nil, !intent.contains(.code), !intent.contains(.inlineHTML) {
                let visible = String(parsed[run.range].characters)
                styleSymbols(in: text, span: span, visible: visible, attributes: attributes, aliases: run.link == nil)
            }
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
                    if live {
                        references.append(ref)
                        if whole { noteNumbers[key] = notes.record(key).number }
                        if let number = noteNumbers[key] {
                            attrs[.font] = NSFont.systemFont(ofSize: 12 * scale, weight: .semibold)
                            substitute(String(number), in: text, span: ref, attributes: attrs)
                        }
                    }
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
        if whole {
            referenceRanges = references
        } else if live, !footnotes.isEmpty, references != referenceRanges.filter({ range.contains($0.location) }) {
            // Adding, removing or escaping a reference can renumber later notes.
            // Typing beside one leaves the rest of the document untouched.
            renumberNotes = true
        }
        for (span, image) in images {
            mark(span, font: mono, in: text)
            text.addAttributes([WritingIllustration.key: image, .toolTip: image.title], range: span)
            text.removeAttribute(.underlineStyle, range: span)
        }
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
            definitions = notes.removed.map { NSRange($0, in: source) }
            var links: [String] = []
            var needsContext = false
            var start = 0
            let snapshot = source as NSString
            while start < snapshot.length {
                let marker = snapshot.range(of: "]:", options: .literal, range: NSRange(start..<snapshot.length))
                guard marker.location != NSNotFound else { break }
                let line = snapshot.paragraphRange(for: marker)
                start = line.upperBound
                // The indentation before a code example may not itself be verbatim.
                guard text.attribute(Self.verbatim, at: marker.location, effectiveRange: nil) == nil else { continue }
                definitions.append(line)
                let definition = snapshot.substring(with: line)
                if text.attribute(Self.block, at: line.location, effectiveRange: nil) == nil,
                    definition.range(of: Self.standaloneDefinition, options: .regularExpression) != nil
                {
                    links.append(definition)
                } else {
                    needsContext = true
                }
            }
            standaloneLinks = needsContext ? nil : links.joined(separator: "\n")
        }
        if live {
            styleSeparators(in: text, rows: rows, range: range)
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
        pattern: #"(?im)^ {0,3}(?:<details(?:[ \t]+open)?>|</details>|<summary>([^<>\r\n]+)</summary>)[ \t]*$"#)

    private func styleDisclosure(in text: NSTextStorage, span: NSRange) {
        let html = text.mutableString.substring(with: span)
        guard
            html.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("<details")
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
                styleSymbols(
                    in: text, span: body, visible: "",
                    attributes: text.attributes(at: body.location, effectiveRange: nil), aliases: false)
                mark(NSRange(line.location..<body.location), font: mono, in: text)
                mark(NSRange(body.upperBound..<line.upperBound), font: mono, in: text)
            }
        }
    }

    // A blank source paragraph already occupies a line in TextKit. Use it
    // for the reader's inter-block gap instead of reserving that space twice.
    private func styleSeparators(in text: NSTextStorage, rows: [Substring], range: NSRange) {
        var offset = range.location
        let raw = text.mutableString
        for row in rows {
            guard offset < range.upperBound else { break }
            let start = offset
            offset += row.utf16.count
            if offset < range.upperBound, raw.character(at: offset) == 13 { offset += 1 }
            if offset < range.upperBound, raw.character(at: offset) == 10 { offset += 1 }
            guard row.allSatisfy({ $0.isWhitespace }), start >= bodyStart,
                text.attribute(Self.verbatim, at: start, effectiveRange: nil) == nil
            else { continue }
            var gap = ReaderTextStyle.afterParagraph * scale
            if start > 0 {
                let previous = raw.lineRange(for: NSRange(location: start - 1, length: 0))
                let style =
                    text.attribute(.paragraphStyle, at: previous.location, effectiveRange: nil) as? NSParagraphStyle
                if let style, style.headerLevel > 0 {
                    gap = style.paragraphSpacing
                    let heading = style.mutableCopy() as! NSMutableParagraphStyle
                    heading.paragraphSpacing = 0
                    text.addAttribute(.paragraphStyle, value: heading, range: previous)
                } else if text.attribute(MarkdownWritingBlocks.marker, at: previous.location, effectiveRange: nil)
                    != nil
                {
                    let next =
                        offset < text.length
                        ? text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle : nil
                    gap = ReaderTextStyle.afterList * scale
                    if let next, next.paragraphSpacingBefore > 0, offset < range.upperBound {
                        let following = next.mutableCopy() as! NSMutableParagraphStyle
                        following.paragraphSpacingBefore = max(0, next.paragraphSpacingBefore - gap)
                        let row = raw.lineRange(for: NSRange(location: offset, length: 0))
                        text.addAttribute(.paragraphStyle, value: following, range: row)
                    }
                }
            }
            let separator = NSMutableParagraphStyle()
            separator.minimumLineHeight = gap
            separator.maximumLineHeight = gap
            text.addAttribute(.paragraphStyle, value: separator, range: NSRange(start..<offset))
        }
    }

    private func styleLine(_ text: NSTextStorage, line: NSRange, block: MarkdownBlock) -> NSFont {
        if live {
            let first = line.location == bodyStart
            let style = ReaderTextStyle.paragraphStyle(for: block, first: first)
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

    private func styleList(_ text: NSTextStorage, prefix: NSRange, line: NSRange, block: MarkdownBlock) {
        let rest = NSRange(prefix.upperBound..<line.upperBound)
        let task = text.mutableString.range(of: #"^\[[ xX]\](?=\s|$)"#, options: .regularExpression, range: rest)
        let isTask = task.location != NSNotFound
        let checked = isTask && text.mutableString.character(at: task.location + 1) != 32
        if isTask {
            text.addAttribute(Self.taskState, value: checked, range: NSRange(location: task.location + 1, length: 1))
        }
        guard live else { return }
        if let item = block.listItem,
            let original = text.attribute(.paragraphStyle, at: prefix.location, effectiveRange: nil)
                as? NSParagraphStyle
        {
            var marker = block.ordered ? "\(item.ordinal)." : "•"
            var syntax = prefix
            if isTask {
                marker = (block.ordered ? marker + " " : "") + (checked ? "☑" : "☐")
                syntax = NSUnionRange(prefix, task)
                if syntax.upperBound < line.upperBound,
                    [9, 32].contains(text.mutableString.character(at: syntax.upperBound))
                {
                    syntax.length += 1
                }
            }
            let style = original.mutableCopy() as! NSMutableParagraphStyle
            let font = NSFont.systemFont(ofSize: ReaderTextStyle.bodySize)
            let width = ReaderTextStyle.markerWidth(marker, font: font) * scale
            style.firstLineHeadIndent += width
            style.headIndent = style.firstLineHeadIndent
            text.addAttribute(.paragraphStyle, value: style, range: line)
            text.addAttribute(MarkdownWritingBlocks.marker, value: marker, range: syntax)
            mark(syntax, font: .systemFont(ofSize: CGFloat(size.rawValue)), in: text)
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
                if closed, live {
                    text.addAttribute(Self.closedFence, value: block, range: span)
                }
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

extension MarkdownWritingStyle {
    private func inlineImage(
        in raw: NSString, start: Int, directory: URL, length: (String) -> Int?, url: URL?, label: String, linked: Bool
    ) -> (NSRange, WritingIllustration)? {
        guard start + 2 <= raw.length, raw.character(at: start) == 33, raw.character(at: start + 1) == 91 else {
            return nil
        }
        let line = raw.lineRange(for: NSRange(location: start, length: 0))
        let rest = raw.substring(with: NSRange(start..<line.upperBound))
        let editable = length(rest)
        var count = editable
        if count == nil, url != nil, rest.hasPrefix("![\(label)]") {
            let suffix = rest.dropFirst(label.count + 3)
            if suffix.first == "[", let end = suffix.firstIndex(of: "]") {
                count = rest[...end].utf16.count
            } else if suffix.first != "(" {
                count = label.utf16.count + 3
            }
        }
        guard let count, count > 0 else { return nil }
        let span = NSRange(location: start, length: count)
        let source = raw.substring(with: span)
        let alone = !linked && raw.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == source
        guard
            let item = WritingIllustration(
                source: source, directory: directory, editable: editable != nil,
                standalone: alone, reference: url, label: label, remote: loadedImage,
                reused: url.flatMap { reusedImages[$0] })
        else { return nil }
        if let url, let image = item.resolvedImage { reusedImages[url] = image }
        return (span, item)
    }

    private func htmlImages(in raw: NSString, span: NSRange, directory: URL) -> [(NSRange, WritingIllustration)] {
        let html = raw.substring(with: span)
        var images = [(NSRange, WritingIllustration)]()
        var picture: Int?
        let tags = ReaderHTMLTags.tokens(in: html, including: ["img", "picture", "code"])
        guard !tags.contains(where: { $0.hides || $0.name == "pre" || $0.name == "code" }) else { return [] }
        for tag in tags {
            if tag.name == "picture", !tag.closing {
                picture = tag.range.location
                continue
            }
            let start: Int
            if let opening = picture, tag.name == "picture", tag.closing {
                start = opening
                picture = nil
            } else if picture == nil, tag.name == "img", !tag.closing {
                start = tag.range.location
            } else {
                continue
            }
            let range = NSRange(location: span.location + start, length: tag.range.upperBound - start)
            let source = raw.substring(with: range)
            if let item = WritingIllustration(
                source: source, directory: directory, editable: false,
                standalone: html.trimmingCharacters(in: .whitespacesAndNewlines) == source,
                reference: nil, label: "", remote: loadedImage)
            {
                images.append((range, item))
            }
        }
        return images
    }

    package func refreshIllustrations(in view: NSTextView) {
        guard live, !applying, !view.hasMarkedText(), let storage, tableWidth > 0 else { return }
        applying = true
        storage.beginEditing()
        fitIllustrations(
            in: storage, range: NSRange(0..<storage.length), width: tableWidth, appearance: view.effectiveAppearance)
        storage.endEditing()
        applying = false
    }

    private func fitIllustrations(in text: NSTextStorage, range: NSRange, width: CGFloat, appearance: NSAppearance) {
        guard imageDirectory != nil, width > 0, range.length > 0 else { return }
        text.enumerateAttribute(WritingIllustration.key, in: range) { value, part, _ in
            guard let item = value as? WritingIllustration else { return }
            var span = NSRange()
            _ = text.attribute(
                WritingIllustration.key, at: part.location, longestEffectiveRange: &span, in: NSRange(0..<text.length))
            let first = NSRange(location: span.location, length: 1)
            let folded = NSIntersectionRange(focus, span).length == 0
            let paragraph = text.attribute(.paragraphStyle, at: span.location, effectiveRange: nil) as? NSParagraphStyle
            if let table = text.attribute(MarkdownWritingTable.key, at: span.location, effectiveRange: nil)
                as? MarkdownWritingTable
            {
                table.hasImage = true
            }
            if folded {
                item.fit(width: max(1, width - (paragraph?.firstLineHeadIndent ?? 0)), appearance: appearance)
                // Reserve the first collapsed character's advance and ascent. This keeps
                // the surrounding paragraph editable without inserting an attachment.
                // Reader attachments sit above the baseline, leaving the body font's descent below.
                let descent = floor(-NSFont.systemFont(ofSize: ReaderTextStyle.bodySize * scale).descender)
                text.addAttributes([.kern: item.size.width, .baselineOffset: item.size.height + descent], range: first)
            } else {
                text.removeAttribute(.kern, range: first)
                text.removeAttribute(.baselineOffset, range: first)
            }
            let row = NSIntersectionRange(text.mutableString.lineRange(for: first), span)
            guard row.upperBound < span.upperBound else { return }
            let style = NSMutableParagraphStyle()
            if folded { style.maximumLineHeight = 0.1 } else { style.minimumLineHeight = Self.liveLineHeight * scale }
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(row.upperBound..<span.upperBound))
        }
    }
}

extension MarkdownWritingStyle {
    private func substitute(
        _ value: String, in text: NSTextStorage, span: NSRange,
        attributes: [NSAttributedString.Key: Any]
    ) {
        let font = attributes[.font] as? NSFont ?? mono
        let color = attributes[.foregroundColor] as? NSColor ?? .labelColor
        let label = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])
        mark(span, font: font, in: text)
        text.addAttribute(MarkdownWritingBlocks.substitution, value: label, range: span)
        text.addAttribute(.kern, value: label.size().width, range: NSRange(location: span.location, length: 1))
    }

    private func styleSymbols(
        in text: NSTextStorage, span: NSRange, visible: String,
        attributes: [NSAttributedString.Key: Any], aliases: Bool
    ) {
        guard visible.isEmpty || visible.contains(":") || span.length != visible.utf16.count else { return }
        let raw = text.mutableString.substring(with: span)
        if aliases, visible.contains(":") {
            _ = EmojiAliases.expand(visible, in: raw, range: NSRange(0..<span.length)) { value, range in
                guard value != (raw as NSString).substring(with: range) else { return }
                let target = NSRange(location: span.location + range.location, length: range.length)
                substitute(value, in: text, span: target, attributes: attributes)
            }
        }
        guard raw.contains("&"), raw != visible else { return }
        for match in ReaderHTML.entities.matches(in: raw, range: NSRange(0..<span.length)) {
            let token = (raw as NSString).substring(with: match.range)
            guard let value = ReaderHTML.decodeEntity(token),
                match.range.location == 0 || (raw as NSString).character(at: match.range.location - 1) != 92
            else { continue }
            let target = NSRange(location: span.location + match.range.location, length: match.range.length)
            substitute(value, in: text, span: target, attributes: attributes)
        }
    }
}
