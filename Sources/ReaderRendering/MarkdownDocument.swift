import AppKit

public struct ReaderHeading: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let level: Int
}

@MainActor
final class MarkdownDocument {
    let source: String
    private var comparisonBlocks: [ComparisonBlock] = []
    private var comparison: DocumentComparison?
    private var rawInsertions: [NSRange] = []
    let documentProperties: ReaderDocumentProperties?
    let detachedFrontMatter: DocumentFrontMatter?
    private(set) var disclosures: [ReaderDisclosure] = []
    private lazy var sourceLines = MarkdownSourceLines(source)
    let text = NSMutableAttributedString()
    private(set) var headings: [ReaderHeading] = []
    private(set) var destinations: [String: NSRange] = [:]
    private(set) var downloads: [RemoteImageLoader.Request] = []
    private(set) var codeBlocks: [Int: ReaderCodeBlock] = [:]
    private(set) var themedMedia: [(attachment: MediaAttachment, range: NSRange)] = []
    private var diagramSources: [(source: NSRange, rendered: NSRange)] = []
    private enum SourceSpan {
        case markdown(AttributedString.MarkdownSourcePosition, skippedPrefix: Int)
        case literal(NSRange)
        case transformed(NSRange)
    }
    private var positions: [(rendered: NSRange, source: SourceSpan)] = []
    private var sourceIndex: [PassageSpan]?
    private(set) var tableRanges: [NSRange] = []

    /// Raw comparisons reuse the parser's source mappings and text styles, but
    /// never read nearby files, prepare downloads, or render diagrams.
    convenience init(raw source: String) throws {
        try self.init(source: source, directory: nil, allowsCodeCopy: false, showsInlineDocumentProperties: false)
        makeRaw()
    }

    init(
        source: String, directory: URL?, appearance: NSAppearance = .currentDrawing(), allowsCodeCopy: Bool = true,
        showsInlineDocumentProperties: Bool = true
    ) throws {
        self.source = source
        let html = ReaderHTML()
        let frontMatter = DocumentFrontMatter(source)
        documentProperties = frontMatter.map(ReaderDocumentProperties.init)
        detachedFrontMatter = showsInlineDocumentProperties ? nil : frontMatter
        if showsInlineDocumentProperties, let frontMatter {
            let disclosure = DocumentProperties.append(frontMatter, source: source, to: text) { rendered, raw, exact in
                self.positions.append((rendered, exact ? .literal(raw) : .transformed(raw)))
            }
            disclosures.append(disclosure)
        }
        let body = frontMatter?.maskingHeader(in: source) ?? source
        var footnotes = FootnoteSection(body, original: sourceLines)
        var math = MarkdownMath()
        let parsed = try math.parse(footnotes.body, original: sourceLines)
        var table: TableLayout?
        var seenQuotes = Set<Int>()
        var alerts: [Int: GitHubAlert] = [:]
        var sourceCursor = String.Index(utf16Offset: frontMatter?.headerRange.upperBound ?? 0, in: source)
        var identifiers = ReaderHeading.Identifiers()
        var markerWidths: [Int: CGFloat] = [:]
        var previousWasList = false
        var closingTags: [String: String.Index] = [:]
        func closesHTML(_ name: String, after start: String.Index) -> Bool {
            if let known = closingTags[name], known >= start { return known < source.endIndex }
            let next = source.range(of: "</" + name, options: .caseInsensitive, range: start..<source.endIndex)
            closingTags[name] = next?.lowerBound ?? source.endIndex
            return next != nil
        }
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let block = MarkdownBlock(intent)
            let style = ReaderTextStyle.paragraphStyle(for: block, first: text.length == 0)
            if previousWasList && block.listItem == nil { style.paragraphSpacingBefore = max(10, style.paragraphSpacingBefore) }
            previousWasList = block.listItem != nil
            let startsBlock = block.table == nil || table?.id != block.table?.id
            if table?.id != block.table?.id {
                if let range = table?.finish(in: text, sourceLines: sourceLines.rows) { tableRanges.append(range) }
                table = block.table.map { TableLayout(id: $0.id, columns: $0.columns) }
            }
            let comparisonStart = text.length
            if let table, let column = block.cell {
                table.beginCell(column: column, row: block.row, sourceLine: parsed[range].runs.first?.markdownSourcePosition?.startLine, in: text)
            }
            if let first = parsed[range].runs.first {
                let inline = first.inlinePresentationIntent ?? []
                if !inline.contains(.inlineHTML) && !inline.contains(.blockHTML) {
                    html.beginBody(in: text, base: [.font: bodyFont, .foregroundColor: NSColor.labelColor])
                }
            }
            let blockStart = text.length
            var taskPrefixLength = 0
            var skipFollowingTaskSpace = false
            if let item = block.listItem, let width = markerWidths[item.identity] {
                style.headIndent = style.firstLineHeadIndent + width
                style.firstLineHeadIndent = style.headIndent
            } else if let item = block.listItem {
                var marker = block.ordered ? "\(item.ordinal)." : "•"
                if block.isListParagraph, let first = parsed[range].runs.first,
                    let task = sourceLines.taskMarker(in: first, parsed: parsed, source: source)
                {
                    marker = (block.ordered ? "\(item.ordinal). " : "") + task.symbol
                    taskPrefixLength = task.prefixLength
                    skipFollowingTaskSpace = task.separateSpace
                }
                let width = max(27, ceil((marker as NSString).size(withAttributes: [.font: bodyFont]).width) + 8)
                markerWidths[item.identity] = width
                style.headIndent = style.firstLineHeadIndent + width
                style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
                append(marker + "\t", attributes: [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
            }
            let start = text.length
            let components = intent?.components ?? []
            let quote = components.last.flatMap { component -> Int? in
                if case .blockQuote = component.kind { return component.identity }
                return nil
            }
            var alertTitle: GitHubAlert?
            if let quote, seenQuotes.insert(quote).inserted, components.count == 2,
                case .paragraph = components[0].kind, let run = parsed[range].runs.first,
                let alert = GitHubAlert.marker(run, in: parsed, lines: sourceLines)
            {
                alerts[quote] = alert
                alertTitle = alert
            }
            var followsAlertTitle = false
            var codeToCopy = ""
            var fallbackStart: Int?
            var followsBreak = false
            var continuation: (line: Int, offset: Int)?
            for run in parsed[range].runs {
                if skipFollowingTaskSpace, taskPrefixLength == 0 {
                    if let first = parsed[run.range].characters.first, first == " " || first == "\t" { taskPrefixLength = 1 }
                    skipFollowingTaskSpace = false
                }
                var content = String(parsed[run.range].characters.dropFirst(taskPrefixLength))
                if let title = alertTitle {
                    appendAlertTitle(title, style: style)
                    alertTitle = nil
                    followsAlertTitle = true
                    continue
                }
                if followsAlertTitle {
                    if !(run.inlinePresentationIntent ?? []).intersection([.softBreak, .lineBreak]).isEmpty { content = "\n" }
                    followsAlertTitle = false
                }
                let base = ReaderTextStyle.attributes(for: run, block: block, style: style)
                let inline = run.inlinePresentationIntent ?? []
                let position: AttributedString.MarkdownSourcePosition?
                if run.markdownSourcePosition?.startLine == 0 {
                    // Foundation reports an empty position for the text after an email autolink.
                    // The match is already exact, so table and continuation offsets don't apply.
                    position = followingText(content, at: sourceCursor, until: source.endIndex).flatMap(
                        sourceLines.position)
                } else {
                    position = run.markdownSourcePosition.map { position in
                        if table != nil { return sourceLines.tablePosition(position) }
                        if followsBreak {
                            continuation = sourceLines.continuationOffset(
                                for: content, at: position, after: sourceCursor)
                        }
                        guard let continuation, position.startLine == continuation.line,
                            position.endLine == continuation.line
                        else { return position }
                        return .init(
                            startLine: position.startLine, startColumn: position.startColumn + continuation.offset,
                            endLine: position.endLine, endColumn: position.endColumn + continuation.offset)
                    }
                }
                followsBreak = !inline.intersection([.softBreak, .lineBreak]).isEmpty
                if inline.contains(.inlineHTML) || inline.contains(.blockHTML) {
                    var sourceRange = position.flatMap { self.sourceRange(of: $0) }
                    if inline.contains(.blockHTML) { sourceRange = completeHTML(content, at: sourceRange) }
                    if let sourceRange { sourceCursor = max(sourceCursor, sourceRange.upperBound) }
                    let htmlText = sourceRange.map { String(source[$0]) } ?? content
                    html.consume(htmlText, rawBase: sourceRange.map { NSRange($0, in: source).location },
                        base: base, in: text, inline: inline.contains(.inlineHTML),
                        closesLater: { name in
                            guard inline.contains(.inlineHTML) else {
                                return closesHTML(name, after: sourceRange?.upperBound ?? sourceCursor)
                            }
                            return parsed[run.range.upperBound..<range.upperBound].runs.contains {
                                $0.inlinePresentationIntent?.contains(.inlineHTML) == true
                                    && String(parsed[$0.range].characters).lowercased().hasPrefix("</" + name)
                            }
                        }
                    ) { image, link, attrs in
                        let start = self.text.length
                        let attachment: MediaAttachment
                        let variants = image.variants.compactMapValues { variant in
                            directory.flatMap { ReaderImage.local(variant.path, below: $0) }
                        }
                        if let available = variants[false] ?? variants[true] {
                            // Prefer local artwork over fetching a remote fallback. A lone
                            // variant can cover both appearances if the fallback is missing.
                            var fallback = available
                            if variants.count == 1, let directory, image.url.scheme == nil, image.url.host == nil,
                                !image.url.path.hasPrefix("/"),
                                let local = ReaderImage.local(image.url.path, below: directory)
                            {
                                fallback = local
                            }
                            let title = ReaderHeading.imageTitle(for: image.url, alt: image.alt)
                            attachment = self.addMedia(fallback, title: title, link: link, attributes: attrs)
                        } else {
                            self.addImage(
                                image.url, alt: image.alt, link: link, attributes: attrs, directory: directory)
                            guard self.text.length > start,
                                let media = self.text.attribute(.attachment, at: start, effectiveRange: nil)
                                    as? MediaAttachment
                            else { return }
                            attachment = media
                        }
                        attachment.displayWidth = image.width
                        attachment.displayHeight = image.height
                        if !image.variants.isEmpty, let fallback = attachment.resolvedImage {
                            attachment.appearanceImages = [
                                false: variants[false] ?? fallback, true: variants[true] ?? fallback,
                            ]
                            if let selected = attachment.media?.image(for: appearance) { attachment.install(selected) }
                            self.themedMedia.append((attachment, NSRange(location: start, length: 1)))
                        }
                    } map: { rendered, raw in
                        self.positions.append((rendered, .literal(raw)))
                    }
                    continue
                }
                if html.hidesContent { continue }
                html.beginBody(in: text, base: base)
                let attributes = html.styled(base)
                let offset = text.length
                if let literal = math.literal(run, at: position) {
                    let span = NSRange(literal, in: source)
                    var mathStyle = attributes
                    if source[literal].hasPrefix("$$") { mathStyle[ReaderTextStyle.displayMath] = offset }
                    append(String(source[literal]), attributes: mathStyle)
                    positions.append((NSRange(location: offset, length: span.length), .literal(span)))
                } else if let url = imageURL(for: run) {
                    addImage(url, alt: content, link: attributes[.link] as? URL, attributes: attributes, directory: directory)
                    if text.length > offset, text.attribute(.attachment, at: offset, effectiveRange: nil) == nil,
                        let position, let raw = sourceRange(of: position),
                        let label = source[raw].range(of: content, options: .literal),
                        source[label].utf16.count == text.length - offset
                    {
                        positions.append((NSRange(offset..<text.length), .literal(NSRange(label, in: source))))
                    }
                } else if directory != nil, block.isMermaid {
                    if appendDiagram(content, appearance: appearance, attributes: attributes) {
                        let start = text.length
                        fallbackStart = start
                        append(content, attributes: attributes)
                        codeToCopy =
                            run.markdownSourcePosition.map {
                                mapCodeLines(content, renderedAt: start, position: $0)
                            } ?? content
                    } else if let position, let raw = sourceRange(of: position) {
                        diagramSources.append((NSRange(raw, in: source), NSRange(location: offset, length: 1)))
                    }
                } else if !block.code, run.link == nil, !(run.inlinePresentationIntent ?? []).contains(.code),
                    appendReferences(content, position: position, notes: &footnotes, attributes: attributes)
                {
                    // Reference rendering records source ranges as it writes the replacement text.
                } else if !block.code, attributes[.link] == nil, !inline.contains(.code), content.contains(":"),
                    let position, let raw = sourceRange(of: position),
                    appendEmojiText(content, rawRange: NSRange(raw, in: source), attributes: attributes)
                {
                    // Each expanded alias retains its own original source span.
                } else {
                    append(content, attributes: attributes)
                    let rendered = NSRange(location: offset, length: text.length - offset)
                    if let recovered = autolinkRange(for: run, text: content, cursor: sourceCursor, excluding: footnotes.removed) {
                        positions.append((rendered, .literal(NSRange(recovered, in: source))))
                        sourceCursor = recovered.upperBound
                    } else if let position, rendered.length > 0 {
                        if block.code {
                            codeToCopy += mapCodeLines(content, renderedAt: offset, position: position)
                        } else if table != nil {
                            mapTableText(content, at: rendered, position: position)
                        } else {
                            positions.append((rendered, .markdown(position, skippedPrefix: taskPrefixLength)))
                        }
                    } else if block.code {
                        codeToCopy += content
                    }
                }
                if let position, let raw = sourceRange(of: position) {
                    let spelling = table == nil ? content : content.replacingOccurrences(of: "|", with: "\\|")
                    let end = [content, spelling].lazy.compactMap {
                        source[raw].range(of: $0, options: .literal)?.upperBound
                    }.first
                    sourceCursor = max(sourceCursor, end ?? raw.upperBound)
                }
                taskPrefixLength = 0
            }
            if let language = block.language, !block.isMermaid {
                CodeHighlighter.highlight(text, range: NSRange(location: start, length: text.length - start), language: language)
            }
            let codeStart = fallbackStart ?? blockStart
            if block.code, text.length > codeStart,
                text.attribute(.attachment, at: codeStart, effectiveRange: nil) == nil
            {
                let range = NSRange(location: codeStart, length: text.length - codeStart)
                codeBlocks[codeStart] = ReaderCodeBlock(language: block.language, contents: codeToCopy)
                ReaderTextStyle.styleCodeBlock(in: text, range: range, style: style,
                                               showHeader: allowsCodeCopy || block.language != nil)
            }
            if let level = block.heading {
                let renderedRange = NSRange(location: start, length: text.length - start)
                var title = ""
                text.enumerateAttribute(.attachment, in: renderedRange) { value, span, _ in
                    title += (value as? MediaAttachment)?.title ?? text.mutableString.substring(with: span)
                }
                let heading = identifiers.make(title: title, level: level)
                headings.append(heading)
                destinations[heading.id] = renderedRange
            }
            if let table, let column = block.cell {
                table.measure(in: text, range: NSRange(location: start, length: text.length - start), column: column)
            } else if text.length == start
                ? intent != nil : text.mutableString.character(at: text.length - 1) != 10
            {
                // Closing tags and comments form raw blocks that show nothing.
                append("\n", attributes: [.paragraphStyle: style, .font: bodyFont])
            }
            html.endBlock()
            if startsBlock && text.length > comparisonStart {
                let lines = parsed[range].runs.compactMap(\.markdownSourcePosition).filter { $0.startLine > 0 }
                let prose = !block.code && block.table == nil && !block.rule &&
                    !parsed[range].runs.contains { $0.imageURL != nil || $0.inlinePresentationIntent?.contains(.blockHTML) == true }
                let kind = prose ? ComparisonBlock.Prose(heading: block.heading, listDepth: block.listDepth,
                                                         quoteDepth: block.quoteDepth, ordered: block.ordered) : nil
                comparisonBlocks.append(ComparisonBlock(start: comparisonStart, prose: kind,
                                                       first: lines.first?.startLine, last: lines.last?.endLine))
            } else if !startsBlock, let line = parsed[range].runs.last?.markdownSourcePosition?.endLine, line > 0,
                !comparisonBlocks.isEmpty
            {
                comparisonBlocks[comparisonBlocks.count - 1].last = line
            }
            if let quote, let alert = alerts[quote], text.length > blockStart {
                text.addAttribute(ReaderTextStyle.quoteTint, value: alert.color, range: NSRange(location: blockStart, length: text.length - blockStart))
            }
            if block.quoteDepth > 0 {
                text.addAttribute(ReaderTextStyle.quotePath, value: Array(block.quoteIDs.reversed()),
                                  range: NSRange(location: blockStart, length: text.length - blockStart))
            }
        }
        if let range = table?.finish(in: text, sourceLines: sourceLines.rows) { tableRanges.append(range) }
        let footnoteStart = text.length
        try appendFootnotes(footnotes)
        if text.length > footnoteStart {
            comparisonBlocks.append(ComparisonBlock(start: footnoteStart, prose: nil, first: nil, last: nil))
        }
        destinations.merge(html.anchors) { heading, _ in heading }
        disclosures.append(contentsOf: html.disclosures)
        for item in disclosures {
            text.addAttribute(.link, value: ReaderDisclosures.link, range: item.summary)
            text.addAttribute(.foregroundColor, value: NSColor.linkColor, range: item.summary)
        }
    }

    /// The canonical ID of a heading or explicit anchor named by a link.
    func destination(forFragment fragment: String) -> String? {
        destinations[fragment] != nil ? fragment : ReaderHeading.named(fragment, in: headings)?.id
    }

    func compare(with baseline: MarkdownDocument) -> [ReaderChange] {
        let result = DocumentComparison(current: self, blocks: comparisonBlocks,
                                        baseline: baseline, previous: baseline.comparisonBlocks)
        comparison = result
        destinations = destinations.mapValues(result.displayRange)
        downloads = downloads.map { ($0.url, $0.attachment, result.displayRange($0.range)) }
        // Inline review can contain both snapshots' diagrams and pictures.
        // Resolve their final positions after inserting the removed passages.
        if !themedMedia.isEmpty || !baseline.themedMedia.isEmpty {
            themedMedia.removeAll()
            result.output.enumerateAttribute(.attachment, in: NSRange(location: 0, length: result.output.length)) { value, range, _ in
                guard let attachment = value as? MediaAttachment,
                      attachment.diagram != nil || !attachment.appearanceImages.isEmpty else { return }
                self.themedMedia.append((attachment, range))
            }
        }
        tableRanges = tableRanges.map(result.displayRange) + result.deletedTables
        disclosures = disclosures.map {
            ReaderDisclosure(marker: $0.marker, summary: result.displayRange($0.summary),
                             body: result.displayRange($0.body), initiallyOpen: true)
        }
        codeBlocks = result.codeBlocks
        text.setAttributedString(result.output)
        if source.isEmpty { useRemovedOutline(from: baseline) }
        return result.changes
    }

    // A wholly removed document is displayed intact. Its heading offsets
    // still apply, but its source ranges must remain unavailable for notes.
    func useRemovedOutline(from baseline: MarkdownDocument) {
        guard source.isEmpty, text.length == baseline.text.length else { return }
        headings = baseline.headings
        destinations = baseline.destinations
    }

    func snapshotEdits(with baseline: MarkdownDocument) -> [SnapshotEdit] {
        DocumentComparison.snapshotEdits(current: self, blocks: comparisonBlocks,
                                         baseline: baseline, previous: baseline.comparisonBlocks)
    }

    func snapshotProjection() -> SnapshotProjection {
        var spans: [SnapshotProjection.Span] = []
        // Include generated list markers and attachments, which have no
        // selectable text run of their own.
        let rows = sourceLines.rows
        let tables = Dictionary(uniqueKeysWithValues: tableRanges.map { ($0.location, $0) })
        for block in comparisonBlocks {
            guard let first = block.first, rows.indices.contains(first - 1) else { continue }
            let offset = rows[first - 1].startIndex.utf16Offset(in: source)
            spans.append(
                (NSRange(location: offset, length: 0), NSRange(location: block.start, length: 0)))
            if let table = tables[block.start] {
                text.enumerateAttribute(ReaderTextStyle.tableRow, in: table) { value, range, _ in
                    // Skip the header and the Markdown column alignment line.
                    guard let row = value as? ReaderTableRow, row.number > 0,
                        rows.indices.contains(first + row.number)
                    else { return }
                    let origin = rows[first + row.number].startIndex.utf16Offset(in: self.source)
                    spans.append(
                        (NSRange(location: origin, length: 0), NSRange(location: range.location, length: 0)))
                }
            } else if let last = block.last, last > first, rows.indices.contains(last - 1),
                let media = text.attribute(.attachment, at: block.start, effectiveRange: nil)
                    as? MediaAttachment,
                media.diagram != nil
            {
                let end = rows[last - 1].endIndex.utf16Offset(in: source)
                spans.append((NSRange(offset..<end), NSRange(location: block.start, length: 1)))
            }
        }
        for (rendered, origin) in positions {
            switch origin {
            case .literal(let raw), .transformed(let raw):
                spans.append((raw, rendered))
            case .markdown(let position, let skippedPrefix):
                guard let range = sourceRange(of: position) else { continue }
                let raw = NSRange(range, in: source)
                guard raw.length >= skippedPrefix else { continue }
                spans.append((NSRange((raw.location + skippedPrefix)..<raw.upperBound), rendered))
            }
        }
        return SnapshotProjection(spans, end: text.length)
    }

    /// Retain the document outline, but replace every laid-out Markdown run with
    /// its literal source. Do not retain media/disclosure coordinates from the
    /// rendered document: these have no meaning in the raw text.
    func makeRaw() {
        sourceIndex = nil
        let literal = source as NSString
        let lines = sourceLines.rows
        destinations = destinations.compactMapValues { range in
            if let mapped = sourceRange(for: range) {
                return literal.lineRange(for: mapped)
            }
            guard let block = comparisonBlocks.last(where: { $0.start <= range.location }),
                  let first = block.first, lines.indices.contains(first - 1) else { return nil }
            return literal.lineRange(for: NSRange(lines[first - 1].startIndex..<lines[first - 1].endIndex, in: source))
        }
        headings.removeAll { destinations[$0.id] == nil }
        text.setAttributedString(rawText())
        positions = [(NSRange(location: 0, length: literal.length), .literal(NSRange(location: 0, length: literal.length)))]
        downloads = []
        themedMedia = []
        diagramSources = []
        tableRanges = []
        codeBlocks = [:]
        disclosures = []
        comparisonBlocks = []
    }

    private func rawText() -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.lineBreakMode = .byWordWrapping
        let regular = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let raw = NSMutableAttributedString(
            string: source,
            attributes: [
                .font: regular, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
            ])
        // Use the parsed outline so a hash in a code fence remains literal.
        let headingInk = NSColor.readerColor(light: 0x174C98, dark: 0x96C5FF)
        let headingFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        for heading in headings {
            guard let line = destinations[heading.id] else { continue }
            raw.addAttributes([.font: headingFont, .foregroundColor: headingInk], range: line)
        }
        // Project the existing parse back onto source. Only copy visual traits:
        // delimiters, links, selection offsets and the monospaced grid stay literal.
        let bold = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        let italic = NSFontManager.shared.convert(regular, toHaveTrait: .italicFontMask)
        let boldItalic = NSFontManager.shared.convert(bold, toHaveTrait: .italicFontMask)
        for (rendered, origin) in positions where rendered.length > 0 {
            let attributes = text.attributes(at: rendered.location, effectiveRange: nil)
            if attributes[ReaderTextStyle.codeBlock] != nil {
                // Keep whole-block lexer context and do not style Markdown examples.
                guard case .literal(let line) = origin, line.length == rendered.length else { continue }
                raw.addAttribute(ReaderChangeMark.rawCode, value: true, range: line)
                text.enumerateAttribute(.foregroundColor, in: rendered) { value, token, _ in
                    guard let color = value as? NSColor, color != .labelColor else { return }
                    let start = line.location + token.location - rendered.location
                    raw.addAttribute(
                        .foregroundColor, value: color, range: NSRange(location: start, length: token.length))
                }
                continue
            }
            var visual: [NSAttributedString.Key: Any] = [:]
            if let font = attributes[.font] as? NSFont {
                let traits = NSFontManager.shared.traits(of: font)
                let strong = traits.contains(.boldFontMask)
                if traits.contains(.italicFontMask) {
                    visual[.font] = strong ? boldItalic : italic
                } else if strong {
                    visual[.font] = bold
                }
            }
            visual[.strikethroughStyle] = attributes[.strikethroughStyle]
            visual[.underlineStyle] = attributes[.underlineStyle]
            if attributes[.link] != nil { visual[.foregroundColor] = NSColor.linkColor }
            if attributes[.backgroundColor] as? NSColor == ReaderTextStyle.codeBackground {
                visual[.backgroundColor] = ReaderTextStyle.codeBackground
            }
            guard !visual.isEmpty, let range = span(for: (rendered, origin))?.source else { continue }
            raw.addAttributes(visual, range: range)
        }
        return raw
    }

    /// Inline raw comparison shows the old and current Markdown, with exact
    /// source bytes decoded as text. Newlines belong to the changed regions;
    /// an unterminated removed line is separated from following current text.
    func compareRaw(with baseline: MarkdownDocument) -> [ReaderChange] {
        sourceIndex = nil
        let edits = DocumentComparison.rawEdits(current: source, baseline: baseline.source)
        let original = NSAttributedString(attributedString: text)
        let output = NSMutableAttributedString()
        positions = []
        var cursor = 0
        var changes: [ReaderChange] = []
        func appendCurrent(to end: Int, marked: Bool = false) {
            guard end > cursor else { return }
            let range = NSRange(cursor..<end)
            let displayed = NSRange(location: output.length, length: range.length)
            output.append(original.attributedSubstring(from: range))
            if marked { ReaderChangeMark.apply(.added, to: output, range: displayed, inline: true) }
            positions.append((displayed, .literal(range)))
            cursor = end
        }
        for edit in edits {
            appendCurrent(to: edit.current.location)
            let start = output.length
            if edit.before.length > 0 {
                output.append(baseline.text.attributedSubstring(from: edit.before))
                // Bridging the whole output for each edit is quadratic in a long comparison.
                let last = output.length - 1
                if edit.current.location < original.length, last >= 0,
                    ![10, 11, 12, 13, 0x2028, 0x2029, 0x85].contains(output.mutableString.character(at: last))
                {
                    let attributes = output.attributes(at: last, effectiveRange: nil)
                    output.append(NSAttributedString(string: "\n", attributes: attributes))
                }
                let inserted = NSRange(start..<output.length)
                rawInsertions.append(inserted)
                ReaderChangeMark.apply(.removed, to: output, range: inserted, inline: true)
            }
            appendCurrent(to: edit.current.upperBound, marked: true)
            changes.append(
                ReaderChange(
                    kind: edit.kind, title: edit.title, range: NSRange(start..<output.length),
                    sourceLine: edit.sourceLine))
        }
        appendCurrent(to: original.length)
        destinations = destinations.mapValues { range in
            var display = range
            for insertion in rawInsertions {
                if insertion.location <= display.location { display.location += insertion.length }
                else if insertion.location < display.upperBound { display.length += insertion.length }
            }
            return display
        }
        text.setAttributedString(output)
        return changes
    }

    func sourceRange(of position: AttributedString.MarkdownSourcePosition) -> Range<String.Index>? {
        MarkdownSourceLines.range(position, in: sourceLines.rows)
    }

    /// Foundation can end the position of a multi-line raw block before its closing line.
    private func completeHTML(_ content: String, at range: Range<String.Index>?) -> Range<String.Index>? {
        guard let range else { return nil }
        let block = content.hasSuffix("\n") ? String(content.dropLast()) : content
        if let whole = followingText(block, at: range.lowerBound, until: source.endIndex) {
            return whole
        }
        // Without a matching range, prefer all of the content to a partial mapping.
        let lines = block.count(where: \.isNewline)
        return source[range].count(where: \.isNewline) < lines ? nil : range
    }

    private func mapTableText(
        _ content: String, at rendered: NSRange, position: AttributedString.MarkdownSourcePosition
    ) {
        // The position of text before an email autolink also covers the email.
        guard content.contains("|"), let whole = sourceRange(of: position),
            let origin = source[whole].range(
                of: content.replacingOccurrences(of: "|", with: "\\|"), options: [.anchored, .literal])
        else {
            positions.append((rendered, .markdown(position, skippedPrefix: 0)))
            return
        }
        // Keep text on either side selectable independently.
        var display = rendered.location
        var raw = NSRange(origin, in: source).location
        for (index, part) in content.split(separator: "|", omittingEmptySubsequences: false).enumerated() {
            if index > 0 {
                positions.append(
                    (NSRange(location: display, length: 1), .transformed(NSRange(location: raw, length: 2))))
                display += 1
                raw += 2
            }
            let length = part.utf16.count
            if length > 0 {
                positions.append(
                    (NSRange(location: display, length: length), .literal(NSRange(location: raw, length: length))))
                display += length
                raw += length
            }
        }
    }

    private func autolinkRange(for run: AttributedString.Runs.Run, text: String, cursor: String.Index,
        excluding removed: [Range<String.Index>] = [], until end: String.Index? = nil
    ) -> Range<String.Index>? {
        // Foundation supplies the extended autolink URL, but www and email runs can
        // lack source positions entirely. Only infer offsets for an actual autolink.
        guard let link = run.link, !text.isEmpty,
              [text, "http://" + text, "mailto:" + text].contains(link.absoluteString),
              run.markdownSourcePosition == nil else { return nil }
        var next = cursor
        let limit = end ?? source.endIndex
        while next < limit, let match = source[next..<limit].range(of: text, options: .literal) {
            guard let skipped = removed.first(where: { $0.contains(match.lowerBound) }) else { return match }
            next = skipped.upperBound
        }
        return nil
    }

    private func followingText(_ text: String, at cursor: String.Index, until end: String.Index) -> Range<String.Index>?
    {
        let rest = source.utf8[cursor...]
        guard !text.isEmpty, cursor <= end, rest.starts(with: text.utf8),
            let last = rest.index(cursor, offsetBy: text.utf8.count, limitedBy: end)
        else { return nil }
        return cursor..<last
    }

    private func appendAlertTitle(_ alert: GitHubAlert, style: NSParagraphStyle) {
        let title = NSLocalizedString(alert.title, comment: "Markdown alert kind")
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                                                         .paragraphStyle: style, .foregroundColor: alert.color]
        if let symbol = NSImage(systemSymbolName: alert.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(hierarchicalColor: alert.color)) {
            let icon = NSTextAttachment()
            icon.image = symbol
            icon.bounds = NSRect(x: 0, y: -2, width: 15, height: 15)
            var attached = attributes
            attached[.attachment] = icon
            append("\u{fffc}", attributes: attached)
            append(" ", attributes: attributes)
        }
        append(title, attributes: attributes)
    }

    private func appendReferences(
        _ content: String, position: AttributedString.MarkdownSourcePosition?,
        notes: inout FootnoteSection, attributes: [NSAttributedString.Key: Any]
    ) -> Bool {
        guard let position, let span = sourceRange(of: position) else { return false }
        let references = notes.references(in: content, raw: source[span])
        guard !references.isEmpty else { return false }
        let visible = content as NSString
        let raw = String(source[span]) as NSString
        let rawStart = NSRange(span, in: source).location
        func appendProse(_ range: NSRange, sourceRange: NSRange) {
            guard range.length > 0 else { return }
            let start = text.length
            let part = visible.substring(with: range)
            let origin = raw.range(of: part, options: .literal, range: sourceRange)
            if origin.location != NSNotFound, appendEmojiText(part, rawRange: NSRange(location: rawStart + origin.location,
                                                                                       length: origin.length), attributes: attributes) { return }
            append(part, attributes: attributes)
            if origin.location != NSNotFound {
                positions.append((NSRange(location: start, length: range.length),
                                  .literal(NSRange(location: rawStart + origin.location, length: origin.length))))
            }
        }
        var previous = 0
        var rawPrevious = 0
        for ref in references {
            appendProse(NSRange(location: previous, length: ref.visible.location - previous),
                        sourceRange: NSRange(location: rawPrevious, length: ref.raw.location - rawPrevious))
            let (number, occurrence) = notes.record(ref.label)
            let address = FootnoteSection.anchor(number: number)
            let start = text.length
            var superscript = attributes
            superscript[.font] = NSFont.systemFont(ofSize: 12, weight: .semibold)
            superscript[.baselineOffset] = 4
            superscript[.link] = URL(string: "#" + address)!
            superscript[.foregroundColor] = NSColor.linkColor
            append(String(number), attributes: superscript)
            let rendered = NSRange(location: start, length: text.length - start)
            destinations[FootnoteSection.anchor(number: number, occurrence: occurrence)] = rendered
            positions.append((rendered, .literal(NSRange(location: rawStart + ref.raw.location, length: ref.raw.length))))
            previous = NSMaxRange(ref.visible)
            rawPrevious = NSMaxRange(ref.raw)
        }
        appendProse(NSRange(location: previous, length: visible.length - previous),
                    sourceRange: NSRange(location: rawPrevious, length: raw.length - rawPrevious))
        return true
    }

    private func appendFootnotes(_ notes: FootnoteSection) throws {
        guard !notes.order.isEmpty else { return }
        let headerStyle = NSMutableParagraphStyle()
        headerStyle.headerLevel = 2
        headerStyle.paragraphSpacingBefore = 16
        headerStyle.paragraphSpacing = 6
        append(NSLocalizedString("Footnotes", comment: "Footnote list heading") + "\n",
               attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.labelColor,
                            .paragraphStyle: headerStyle])
        for (index, label) in notes.order.enumerated() {
            guard let note = notes.definitions[label], let firstLine = note.lines.first, let lastLine = note.lines.last
            else { continue }
            // Definitions can render in a different order than they occur in the file.
            var cursor = firstLine.startIndex
            let number = index + 1
            let style = NSMutableParagraphStyle()
            style.headIndent = 28
            style.tabStops = [NSTextTab(textAlignment: .left, location: 28)]
            style.paragraphSpacing = 6
            let base: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
            let start = text.length
            append("\(number).\t", attributes: base)
            destinations[FootnoteSection.anchor(number: number)] = NSRange(location: start, length: text.length - start)
            let parsed = try AttributedString(markdown: note.source, options: .init(appliesSourcePositionAttributes: true))
            var first = true
            for (intent, range) in parsed.runs[\.presentationIntent] {
                if !first { append("\n", attributes: base) }
                first = false
                for run in parsed[range].runs {
                    let content = String(parsed[run.range].characters)
                    guard (run.inlinePresentationIntent ?? []).intersection([.inlineHTML, .blockHTML]).isEmpty else { continue }
                    let offset = text.length
                    append(
                        content,
                        attributes: ReaderTextStyle.attributes(for: run, block: MarkdownBlock(intent), style: style))
                    let origin = run.markdownSourcePosition.flatMap { MarkdownSourceLines.range($0, in: note.lines) }
                    if let literal = origin.flatMap({ source[$0].range(of: content, options: .literal) })
                        ?? (run.markdownSourcePosition?.startLine == 0
                            ? followingText(content, at: cursor, until: lastLine.endIndex) : nil)
                        ?? autolinkRange(for: run, text: content, cursor: cursor, until: lastLine.endIndex)
                    {
                        positions.append((NSRange(location: offset, length: text.length - offset), .literal(NSRange(literal, in: source))))
                        cursor = literal.upperBound
                    }
                }
            }
            for occurrence in 1...(notes.counts[label] ?? 1) {
                append(" ", attributes: base)
                var backlink = base
                backlink[.link] = URL(string: "#" + FootnoteSection.anchor(number: number, occurrence: occurrence))!
                backlink[.foregroundColor] = NSColor.linkColor
                backlink[.toolTip] = NSLocalizedString("Return to reference", comment: "Footnote backlink")
                append(occurrence == 1 ? "↩" : "↩\(occurrence)", attributes: backlink)
            }
            append("\n", attributes: base)
        }
    }

    private func appendEmojiText(_ content: String, rawRange: NSRange, attributes: [NSAttributedString.Key: Any]) -> Bool {
        EmojiAliases.expand(content, in: source, range: rawRange) { value, range in
            let start = text.length
            append(value, attributes: attributes)
            positions.append((NSRange(location: start, length: text.length - start), .literal(range)))
        }
    }

    // Only the endpoints need a source position. Synthesized separators and Markdown
    // punctuation between formatted runs remain inside the resulting source interval.
    func sourceRange(for selection: NSRange) -> NSRange? {
        guard !rawInsertions.contains(where: { NSIntersectionRange(selection, $0).length > 0 }) else { return nil }
        var range = selection
        if let comparison {
            guard let mapped = comparison.originalRange(selection) else { return nil }
            range = mapped
        }
        guard range.location >= 0, range.length > 0, range.location <= text.length - range.length,
              let first = sourceOffset(at: range.location, after: false),
              let last = sourceOffset(at: NSMaxRange(range) - 1, after: true), last >= first else { return nil }
        return NSRange(location: first, length: last - first)
    }

    private struct PassageSpan {
        let source: NSRange
        let rendered: NSRange
        let literal: Bool
    }

    private func span(for run: (rendered: NSRange, source: SourceSpan)) -> PassageSpan? {
        switch run.source {
        case .literal(let raw):
            return PassageSpan(source: raw, rendered: run.rendered, literal: raw.length == run.rendered.length)
        case .transformed(let raw):
            return PassageSpan(source: raw, rendered: run.rendered, literal: false)
        case .markdown(let position, let skippedPrefix):
            guard let sourceRange = sourceRange(of: position) else { return nil }
            let raw = String(source[sourceRange].dropFirst(skippedPrefix)) as NSString
            let visible = (comparison?.original ?? text).attributedSubstring(from: run.rendered).string
            let base = NSRange(sourceRange, in: source).location + skippedPrefix
            if let match = raw.range(of: visible, options: .literal).nonempty {
                return PassageSpan(
                    source: NSRange(location: base + match.location, length: match.length),
                    rendered: run.rendered, literal: true)
            }
            // Only whole-run endpoints are known for entities and escapes.
            return PassageSpan(
                source: NSRange(location: base, length: raw.length), rendered: run.rendered, literal: false)
        }
    }

    private func sourceOffset(at index: Int, after: Bool) -> Int? {
        // The parser appends runs in display order, even for moved footnotes.
        guard let run = Self.covering(index, in: positions, range: { $0.rendered }),
            let span = span(for: run)
        else { return nil }
        let delta = index - span.rendered.location + (after ? 1 : 0)
        if delta == 0 { return span.source.location }
        if delta == span.rendered.length { return span.source.upperBound }
        return span.literal ? span.source.location + delta : nil
    }

    private static func upperBound<T>(_ index: Int, in spans: [T], range: (T) -> NSRange) -> Int {
        var low = 0
        var high = spans.count
        while low < high {
            let mid = low + (high - low) / 2
            if range(spans[mid]).location <= index { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func covering<T>(_ index: Int, in spans: [T], range: (T) -> NSRange) -> T? {
        let low = upperBound(index, in: spans, range: range)
        guard low > 0, NSLocationInRange(index, range(spans[low - 1])) else { return nil }
        return spans[low - 1]
    }

    /// Build the inverse index only when an annotation needs to cross a
    /// presentation boundary. Detached Markdown syntax has no visible anchor.
    func displayRange(forSourceRange range: NSRange, clippingToVisibleText: Bool = false) -> NSRange? {
        guard range.location >= 0, range.length > 0, range.location <= source.utf16.count - range.length else {
            return nil
        }
        // A rendered diagram can reveal a cited line without inventing a
        // reversible text selection or changing ordinary annotation anchors.
        if clippingToVisibleText,
            let diagram = diagramSources.first(where: { NSIntersectionRange($0.source, range) == range })
        {
            return comparison?.displayRange(diagram.rendered) ?? diagram.rendered
        }
        if sourceIndex == nil {
            sourceIndex = positions.compactMap(span(for:)).sorted { $0.source.location < $1.source.location }
        }
        guard let sourceIndex else { return nil }
        var range = range
        if clippingToVisibleText {
            // Only clip inside this quote. Never jump to an identical phrase elsewhere
            // or to the adjacent text for an entirely invisible link destination.
            let afterStart = Self.upperBound(range.location, in: sourceIndex, range: { $0.source })
            let afterEnd = Self.upperBound(range.upperBound - 1, in: sourceIndex, range: { $0.source })
            guard afterEnd > 0 else { return nil }
            let end = min(range.upperBound, sourceIndex[afterEnd - 1].source.upperBound)
            let start: Int
            if afterStart > 0, sourceIndex[afterStart - 1].source.upperBound > range.location {
                start = range.location
            } else {
                guard afterStart < afterEnd else { return nil }
                start = sourceIndex[afterStart].source.location
            }
            guard end > start else { return nil }
            range = NSRange(start..<end)
        }
        guard let first = Self.covering(range.location, in: sourceIndex, range: { $0.source }),
            let last = Self.covering(range.upperBound - 1, in: sourceIndex, range: { $0.source }),
            first.literal || range.location == first.source.location,
            last.literal || range.upperBound == last.source.upperBound
        else { return nil }
        let start = first.rendered.location + (range.location - first.source.location)
        let end = last.rendered.upperBound - (last.source.upperBound - range.upperBound)
        guard end > start else { return nil }
        let display = comparison?.displayRange(NSRange(start..<end)) ?? NSRange(start..<end)
        // Reject ranges crossing a deletion or a synthesized source pair.
        return sourceRange(for: display) == range ? display : nil
    }

    // Foundation reports a single range including both fences. It normalizes newlines
    // and removes the list/quote or indentation prefix from each code line.
    private func mapCodeLines(_ code: String, renderedAt start: Int, position: AttributedString.MarkdownSourcePosition) -> String {
        guard let range = sourceRange(of: position) else { return code }
        let raw = String(source[range]) as NSString
        let base = NSRange(range, in: source).location
        var sourceLines: [(body: NSRange, ending: NSRange)] = []
        var cursor = 0
        let lineEndings = CharacterSet(charactersIn: "\r\n")
        while cursor < raw.length {
            let separator = raw.rangeOfCharacter(from: lineEndings, range: NSRange(location: cursor, length: raw.length - cursor))
            let end = separator.location == NSNotFound ? raw.length : separator.location
            var next = end
            if next < raw.length {
                next += 1
                if raw.character(at: end) == 13, next < raw.length, raw.character(at: next) == 10 { next += 1 }
            }
            sourceLines.append((NSRange(location: cursor, length: end - cursor), NSRange(location: end, length: next - end)))
            cursor = next
        }
        var lines = code.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let fenced = sourceLines.count > lines.count && (raw.hasPrefix("```") || raw.hasPrefix("~~~"))
        let renderedEnd = start + (code as NSString).length
        var offset = start
        var copy = ""
        for (line, origin) in zip(lines, sourceLines.dropFirst(fenced ? 1 : 0)) {
            copy += line
            let length = (line as NSString).length
            if length > 0, raw.substring(with: origin.body).hasSuffix(line) {
                let sourceStart = base + NSMaxRange(origin.body) - length
                positions.append((NSRange(location: offset, length: length), .literal(NSRange(location: sourceStart, length: length))))
            }
            offset += length
            if offset < renderedEnd {
                copy += raw.substring(with: origin.ending)
                positions.append((NSRange(location: offset, length: 1), .literal(NSRange(location: base + origin.ending.location,
                                                                                         length: origin.ending.length))))
                offset += 1
            }
        }
        return offset == renderedEnd ? copy : code
    }

    private func imageURL(for run: AttributedString.Runs.Run) -> URL? {
        if let url = run.imageURL { return url }
        // In a link whose label is an image, Foundation keeps the outer link URL and
        // the inner image's source span. Parse just that span to recover its destination.
        guard run.link != nil, let position = run.markdownSourcePosition,
              let range = sourceRange(of: position), source[range].hasPrefix("!["),
              let nested = try? AttributedString(markdown: String(source[range])), nested.runs.count == 1
        else { return nil }
        return nested.runs.first?.imageURL
    }

    private var bodyFont: NSFont { NSFont.systemFont(ofSize: ReaderTextStyle.bodySize) }

    /// Return true when the source needs to remain visible. Keep generated
    /// explanations outside the copy range and the Markdown source map.
    private func appendDiagram(
        _ source: String, appearance: NSAppearance,
        attributes: [NSAttributedString.Key: Any]
    ) -> Bool {
        let issues: [MermaidRenderingError]
        do {
            let diagram = try DiagramArtwork(source: source, appearance: appearance)
            let image = try diagram.requiredImage(for: appearance)
            let offset = text.length
            let attachment = addMedia(image, title: diagram.accessibilityDescription, attributes: attributes)
            attachment.diagram = diagram
            themedMedia.append((attachment, NSRange(location: offset, length: 1)))
            guard !diagram.warnings.isEmpty else { return false }
            append("\n", attributes: attributes)
            issues = diagram.warnings
        } catch {
            issues = [error as? MermaidRenderingError ?? MermaidRenderingError(message: diagramString("draw"))]
        }
        var shown = Set<String>()
        for issue in issues where shown.insert(issue.message).inserted {
            append(
                issue.diagnostic + "\n",
                attributes: [
                    .font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: attributes[.paragraphStyle] ?? NSParagraphStyle.default,
                ])
        }
        return true
    }

    private func append(_ value: String, attributes: [NSAttributedString.Key: Any]) {
        text.append(NSAttributedString(string: value, attributes: attributes))
    }

    @discardableResult
    private func addMedia(_ image: NSImage?, title: String, link: URL? = nil,
                          attributes: [NSAttributedString.Key: Any]) -> MediaAttachment {
        let attachment = MediaAttachment(image: image, title: title)
        var attrs = attributes
        attrs.removeValue(forKey: .underlineStyle)
        attrs[.attachment] = attachment
        attrs[.link] = link
        attrs[.toolTip] = title
        append("\u{fffc}", attributes: attrs)
        return attachment
    }

    private func addImage(
        _ url: URL, alt: String, link: URL?, attributes: [NSAttributedString.Key: Any], directory: URL?
    ) {
        let title = ReaderHeading.imageTitle(for: url, alt: alt)
        guard let directory else { return append(title, attributes: attributes) }
        if RemoteImageLoader.allows(url) {
            let offset = text.length
            let attachment = addMedia(nil, title: title, link: link, attributes: attributes)
            downloads.append((url, attachment, NSRange(location: offset, length: 1)))
        } else if url.scheme == nil, url.host == nil, !url.path.hasPrefix("/"),
            let image = ReaderImage.local(url.path, below: directory)
        {
            addMedia(image, title: title, link: link, attributes: attributes)
        } else {
            append(title, attributes: attributes)
        }
    }
}

extension ReaderTextStyle {
    static func attributes(
        for run: AttributedString.Runs.Run, block: MarkdownBlock,
        style: NSParagraphStyle? = nil, scale: CGFloat = 1, sourceFont: NSFont? = nil
    ) -> [NSAttributedString.Key: Any] {
        let inline = run.inlinePresentationIntent ?? []
        let mono = block.code || inline.contains(.code)
        let size = block.heading.map(ReaderTextStyle.headingSize) ?? (mono ? 14 : ReaderTextStyle.bodySize)
        let heavy = block.heading != nil || inline.contains(.stronglyEmphasized) || block.tableHeader
        var font: NSFont
        if let sourceFont {
            font =
                inline.contains(.stronglyEmphasized)
                ? NSFont.monospacedSystemFont(ofSize: sourceFont.pointSize, weight: .bold) : sourceFont
        } else if mono {
            font = .monospacedSystemFont(ofSize: size * scale, weight: heavy ? .bold : .regular)
        } else {
            font = .systemFont(ofSize: size * scale, weight: block.heading == 1 ? .bold : heavy ? .semibold : .regular)
        }
        if inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        var attrs: [NSAttributedString.Key: Any] = [.font: font]
        attrs[.paragraphStyle] = style
        if sourceFont == nil {
            attrs[.foregroundColor] = block.heading == 6 ? NSColor.secondaryLabelColor : NSColor.labelColor
        }
        if block.rule { attrs[ReaderTextStyle.rule] = true; attrs[.foregroundColor] = NSColor.clear }
        if mono && !block.code { attrs[.backgroundColor] = ReaderTextStyle.codeBackground }
        if inline.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link {
            attrs[.link] = link
            attrs[.foregroundColor] = NSColor.linkColor
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    static func styleHeading(_ paragraph: NSMutableParagraphStyle, level: Int, first: Bool) {
        paragraph.headerLevel = level
        paragraph.minimumLineHeight = ceil(headingSize(level) * 1.25)
        paragraph.paragraphSpacingBefore = first ? 0 : (level <= 2 ? 14 : 8)
        paragraph.paragraphSpacing = level <= 2 ? 10 : 6
    }

    static func paragraphStyle(for block: MarkdownBlock, first: Bool) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = 24
        p.paragraphSpacing = block.listItem == nil ? 14 : 3
        if let level = block.heading { styleHeading(p, level: level, first: first) }
        if block.rule { p.minimumLineHeight = 14; p.paragraphSpacing = 12 }
        if block.code { p.minimumLineHeight = 0; p.lineSpacing = 3; p.headIndent = 12; p.firstLineHeadIndent = 12; p.paragraphSpacing = 2 }
        if block.quoteDepth > 0 {
            p.headIndent += CGFloat(block.quoteDepth) * 20
            p.firstLineHeadIndent += CGFloat(block.quoteDepth) * 20
        }
        if block.listItem != nil {
            p.firstLineHeadIndent += CGFloat(block.listDepth - 1) * 22
        }
        return p
    }
}

extension MarkdownSourceLines {
    // Foundation exposes task markers as literal text. Check the original spelling so
    // escaped brackets, links and inline code at the start of an item stay literal.
    func taskMarker(
        in run: AttributedString.Runs.Run, parsed: AttributedString, source: String
    ) -> (symbol: String, prefixLength: Int, separateSpace: Bool)? {
        guard run.imageURL == nil, (run.inlinePresentationIntent ?? []).isEmpty,
            let position = run.markdownSourcePosition, let range = Self.range(position, in: rows)
        else { return nil }
        let visible = parsed[run.range].characters
        if run.link != nil {
            // A document-wide [x]: URL definition can make Foundation treat the task
            // marker as a shortcut reference. The list marker still takes precedence.
            guard ["x", "X"].contains(String(visible)), source[range] == String(visible),
                range.lowerBound > source.startIndex, source[source.index(before: range.lowerBound)] == "[",
                range.upperBound < source.endIndex, source[range.upperBound] == "]"
            else { return nil }
            let following = source[source.index(after: range.upperBound)...].first
            guard following == nil || following?.isWhitespace == true else { return nil }
            return ("☑", 1, true)
        }
        let marker = String(visible.prefix(3))
        guard ["[ ]", "[x]", "[X]"].contains(marker), source[range].hasPrefix(marker) else { return nil }
        let afterMarker = source[range.lowerBound...].dropFirst(3).first
        guard afterMarker == nil || afterMarker?.isWhitespace == true else { return nil }
        let separator = visible.dropFirst(3).first
        return (marker == "[ ]" ? "☐" : "☑", separator == " " || separator == "\t" ? 4 : 3, false)
    }

    /// The inverse of `range(_:in:)` for text on a single line.
    func position(of range: Range<String.Index>) -> AttributedString.MarkdownSourcePosition? {
        var low = 0
        var high = rows.count
        while low < high {
            let mid = low + (high - low) / 2
            if rows[mid].startIndex <= range.lowerBound { low = mid + 1 } else { high = mid }
        }
        guard low > 0, range.upperBound <= rows[low - 1].endIndex else { return nil }
        let line = rows[low - 1].utf8
        return .init(
            startLine: low, startColumn: line.distance(from: line.startIndex, to: range.lowerBound) + 1,
            endLine: low, endColumn: line.distance(from: line.startIndex, to: range.upperBound))
    }
}

extension FootnoteSection {
    /// Skip escaped references, images and labels without a definition.
    func references(in content: String, raw source: Substring) -> [(visible: NSRange, raw: NSRange, label: String)] {
        guard !definitions.isEmpty, content.contains("[^") else { return [] }
        let visible = content as NSString
        let raw = String(source) as NSString
        var references: [(visible: NSRange, raw: NSRange, label: String)] = []
        var cursor = 0
        for match in Self.reference.matches(in: content, range: NSRange(location: 0, length: visible.length)) {
            let spelling = visible.substring(with: match.range)
            let label = visible.substring(with: match.range(at: 1)).lowercased()
            let origin = raw.range(of: spelling, options: .literal, range: NSRange(cursor..<raw.length))
            guard origin.location != NSNotFound else { continue }
            cursor = NSMaxRange(origin)
            var slash = origin.location
            while slash > 0, raw.character(at: slash - 1) == 92 { slash -= 1 }
            guard (origin.location - slash).isMultiple(of: 2), definitions[label] != nil,
                origin.location == 0 || raw.character(at: origin.location - 1) != 33
            else { continue }
            references.append((match.range, origin, label))
        }
        return references
    }
}

struct MarkdownBlock {
    var heading: Int?
    var code = false
    var language: String?
    var isMermaid: Bool { language == "mermaid" }
    var isListParagraph = false
    var quoteIDs: [Int] = []
    var quoteDepth: Int { quoteIDs.count }
    var rule = false
    var listItem: (identity: Int, ordinal: Int)?
    var listDepth = 0
    var ordered = false
    var table: (id: Int, columns: [PresentationIntent.TableColumn])?
    var cell: Int?
    var row = 0
    var tableHeader = false

    init(_ intent: PresentationIntent?) {
        if let components = intent?.components, components.count >= 2,
           case .paragraph = components[0].kind, case .listItem = components[1].kind {
            isListParagraph = true
        }
        for component in intent?.components ?? [] {
            switch component.kind {
            case let .header(level): heading = level
            case let .codeBlock(hint):
                code = true
                language = hint.flatMap(CodeHighlighter.normalizedHint)
            case .blockQuote: quoteIDs.append(component.identity)
            case .thematicBreak: rule = true
            case let .listItem(ordinal): if listItem == nil { listItem = (component.identity, ordinal) }
            case .orderedList: if listDepth == 0 { ordered = true }; listDepth += 1
            case .unorderedList: listDepth += 1
            case let .table(columns): table = (component.identity, columns)
            case let .tableCell(index): cell = index
            case let .tableRow(index): row = index
            case .tableHeaderRow: tableHeader = true
            default: break
            }
        }
    }
}

extension NSRange {
    fileprivate var nonempty: Self? { location != NSNotFound && length > 0 ? self : nil }
}
