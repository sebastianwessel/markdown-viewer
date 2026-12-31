import AppKit
import ReaderRendering

extension RelatedPassage.Reason {
    /// The list and the relationship map identify a source in the same way.
    var symbol: String {
        switch self {
        case .linked: "link"
        case .backlink: "arrow.uturn.backward"
        case .semantic: "point.3.connected.trianglepath.dotted"
        case .possible: "text.magnifyingglass"
        case .ambiguous: "questionmark.circle"
        case .selection: "text.quote"
        case .context: "text.alignleft"
        }
    }
}

/// A readable excerpt is the primary way to decide whether to follow a link.
/// Only the separately validated file action can navigate. Inline Markdown
/// never loads an image or supplies a destination to AppKit.
struct DiscoverExcerpt {
    let title: String
    let body: NSAttributedString
    let path: String
    let detail: String
    let metadata: String
    let symbol: String
    let selection: Bool

    let shared: String?
    let startsMore: Bool

    /// Avoid attaching a shared value to a longer number, another identifier
    /// or the fractional part of a decimal. Check the rendered text again.
    static func occurrence(_ token: String, in text: String) -> Range<String.Index>? {
        guard !token.isEmpty else { return nil }
        func connected(_ next: Substring, numeric: Bool) -> Bool {
            guard let first = next.first else { return false }
            if first.isLetter || first.isNumber || first == "_" { return true }
            guard numeric else { return false }
            if "%٪−+-".contains(first) { return true }
            return ".,٫".contains(first) && next.dropFirst().first?.isNumber == true
        }
        var rest = text.startIndex..<text.endIndex
        while !rest.isEmpty, let found = text.range(of: token, options: [.caseInsensitive, .literal], range: rest) {
            let before = String(text[..<found.lowerBound].suffix(2).reversed())
            if !connected(before[...], numeric: token.first?.isNumber == true)
                && !connected(text[found.upperBound...], numeric: token.last?.isNumber == true)
            {
                return found
            }
            rest = found.upperBound..<text.endIndex
        }
        return nil
    }

    /// The spans of a selection that another passage can repeat, longest run
    /// of words first. Prepare them once for a list with many passages.
    struct Wording {
        private let runs: [[String]]

        init(_ selection: String) {
            let focus = String(selection.prefix(512))
            let words = focus.matches(of: #/[\p{L}\p{M}\p{N}]+(?:[-_][\p{L}\p{M}\p{N}]+)*%?/#)
            runs = [4, 3, 2, 1].filter { words.count >= $0 }.map { length in
                (0...(words.count - length)).compactMap { i in
                    let token = String(focus[words[i].range.lowerBound..<words[i + length - 1].range.upperBound])
                    guard token.count <= 64,
                        token.count >= (length > 1 ? 8 : 7) || token.contains(where: \.isNumber) && token.count >= 2,
                        occurrence(token, in: focus) != nil
                    else { return nil }
                    return token
                }
            }
        }

        /// A highlight is a literal visual aid, never an inferred relationship.
        /// Keep word boundaries and exact punctuation. Never join separate spans.
        func shared(with text: String) -> String? {
            let candidate = String(text.prefix(2048))
            for tokens in runs {
                var best: String?
                for token in tokens where token.count > (best?.count ?? 0) && occurrence(token, in: candidate) != nil {
                    best = token
                }
                if best != nil { return best }
            }
            return nil
        }
    }

    static func sharedPhrase(in text: String, selection: String) -> String? {
        Wording(selection).shared(with: text)
    }

    init(_ item: RelatedPassage, path: String, shared: String? = nil, startsMore: Bool = false) {
        self.shared = shared
        self.startsMore = startsMore
        selection = item.reason == .selection
        let label = passageString(item.reason.rawValue)
        title =
            selection
            ? [label, item.heading].compactMap { $0 }.joined(separator: " · ")
            : item.heading ?? item.url.lastPathComponent
        self.path = path
        metadata = item.metadata
        detail = label
        symbol = item.reason.symbol
        let source = String(item.quote.prefix(2048))
        var start = source.startIndex
        if !selection, let anchor = shared ?? item.evidence,
            let match = Self.occurrence(anchor, in: source),
            source.distance(from: source.startIndex, to: match.lowerBound) > 105
        {
            // Keep the surrounding condition, marking any omitted text.
            let prefix = source[..<match.lowerBound].suffix(84)
            start = prefix.firstIndex(where: { $0.isWhitespace }).map { source.index(after: $0) } ?? prefix.startIndex
        }
        let snippet = source[start...].prefix(512)
        let raw =
            (start == source.startIndex ? "" : "… ")
            + snippet.trimmingCharacters(in: .whitespacesAndNewlines)
            + (snippet.endIndex == source.endIndex && source.utf8.count == item.quote.utf8.count ? "" : " …")
        let plain = NSFont.preferredFont(forTextStyle: .body)
        let result = NSMutableAttributedString()
        if !ReaderMedia.isMermaidFile(item.url),
            let parsed = try? AttributedString(
                markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
            !parsed.characters.isEmpty
        {
            for run in parsed.runs {
                let font: NSFont
                if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                    font = .systemFont(ofSize: plain.pointSize, weight: .semibold)
                } else if run.inlinePresentationIntent?.contains(.code) == true {
                    font = .monospacedSystemFont(ofSize: plain.pointSize - 1, weight: .regular)
                } else {
                    font = plain
                }
                result.append(
                    NSAttributedString(string: String(parsed[run.range].characters), attributes: [.font: font]))
            }
        } else {
            result.append(NSAttributedString(string: raw, attributes: [.font: plain]))
        }
        let whole = NSRange(location: 0, length: result.length)
        result.addAttribute(.foregroundColor, value: NSColor.labelColor, range: whole)
        if let literal = shared ?? item.evidence, !literal.isEmpty {
            if let range = Self.occurrence(literal, in: result.string) {
                let match = NSRange(range, in: result.string)
                if shared != nil {
                    result.addAttribute(
                        .backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.14), range: match)
                }
                result.addAttribute(
                    .font, value: NSFont.systemFont(ofSize: plain.pointSize, weight: .semibold), range: match)
            }
        }
        body = result
    }

    func height(width: CGFloat) -> CGFloat {
        let size = body.boundingRect(
            with: NSSize(width: max(80, width - 42), height: 1000),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let font = NSFont.preferredFont(forTextStyle: .body)
        let line = ceil(font.ascender - font.descender + font.leading)
        return (startsMore ? 26 : 0) + 81 + min(line * 3, ceil(size.height))
    }
}

@MainActor
final class DiscoverPassageCell: NSTableCellView {
    private let section = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let quote = NSTextField(wrappingLabelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private var badgeOptions: [(text: String, width: CGFloat)] = []
    private let icon = NSImageView()
    private let detail = NSTextField(labelWithString: "")
    private let go = NSButton()
    private let check: NSButton
    private let excerpt: DiscoverExcerpt
    private let follow: () -> Void
    private var tracking: NSTrackingArea?
    private var hover = false { didSet { if hover != oldValue { needsDisplay = true } } }

    init(_ excerpt: DiscoverExcerpt, check: NSButton, follow: @escaping () -> Void) {
        self.check = check
        self.excerpt = excerpt
        self.follow = follow
        super.init(frame: .zero)
        textField = title
        title.stringValue = excerpt.title
        if excerpt.startsMore {
            section.stringValue = passageString("otherMatches")
            section.font = .preferredFont(forTextStyle: .headline)
            section.textColor = .secondaryLabelColor
            addSubview(section)
        }
        title.font = .preferredFont(forTextStyle: excerpt.selection ? .callout : .headline)
        title.textColor = excerpt.selection ? .secondaryLabelColor : .labelColor
        quote.attributedStringValue = excerpt.body
        quote.lineBreakMode = .byWordWrapping
        quote.maximumNumberOfLines = 3
        quote.cell?.truncatesLastVisibleLine = true
        icon.image = NSImage(systemSymbolName: excerpt.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(textStyle: .body, scale: .medium)
        icon.contentTintColor = excerpt.selection ? .controlAccentColor : .secondaryLabelColor
        icon.setAccessibilityElement(false)
        badge.stringValue = excerpt.metadata
        badge.toolTip = excerpt.metadata.isEmpty ? nil : excerpt.metadata
        detail.stringValue = excerpt.detail
        for line in [detail, badge] {
            line.font = .preferredFont(forTextStyle: .caption1)
            line.textColor = .secondaryLabelColor
            line.isHidden = excerpt.selection || line.stringValue.isEmpty
        }
        // Preserve the passage heading before showing an owner or other secondary fields.
        if !badge.isHidden {
            let full = badge.stringValue
            var variants = [full]
            if let separator = full.range(of: " · ") {
                variants.append(String(full[..<separator.lowerBound]))
            }
            badgeOptions = variants.map { text in
                let size = (text as NSString).size(withAttributes: [
                    .font: NSFont.preferredFont(forTextStyle: .caption1)
                ])
                return (text, ceil(size.width) + ReaderChrome.gap)
            }
        }
        badge.lineBreakMode = .byTruncatingTail
        title.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = .byTruncatingTail
        ReaderChrome.configureAction(
            go, title: passageString(excerpt.selection ? "pin" : "open") + " · " + excerpt.path,
            symbol: excerpt.selection ? "arrow.uturn.backward" : "arrow.up.forward")
        go.identifier = .init("DiscoverOpenSource")
        go.isEnabled = check.isEnabled
        go.title = excerpt.selection ? passageString("pin") : "⁨" + excerpt.path + "⁩"
        go.font = .preferredFont(forTextStyle: .callout)
        go.isBordered = false
        go.alignment = .natural
        go.lineBreakMode = .byTruncatingMiddle
        go.imagePosition = .imageTrailing
        go.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        go.target = self
        go.action = #selector(jump)
        go.contentTintColor = .controlAccentColor
        addSubview(check)
        addSubview(icon)
        for field in [title, quote, badge, detail] { addSubview(field) }
        addSubview(go)
        quote.toolTip = excerpt.body.string + "\n" + excerpt.path
        title.toolTip = badgeOptions.isEmpty ? excerpt.title : excerpt.title + "\n" + excerpt.metadata
        title.setAccessibilityLabel(excerpt.title)
        let context = excerpt.selection ? [] : [excerpt.detail, excerpt.metadata]
        setAccessibilityLabel(
            ([excerpt.title, excerpt.body.string, excerpt.path] + context).filter {
                !$0.isEmpty
            }.joined(separator: ". "))
    }

    required init?(coder: NSCoder) { nil }

    @objc private func jump() { follow() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
            self.tracking = nil
        }
        guard let window, !isHiddenOrHasHiddenAncestor else {
            hover = false
            return
        }
        hover = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }

    override func resetCursorRects() {
        super.resetCursorRects()
        if go.isEnabled && !go.isHidden { addCursorRect(go.frame, cursor: .pointingHand) }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let offset: CGFloat = excerpt.startsMore ? 26 : 0
        let height = bounds.height - offset
        func place(_ child: NSView, _ leading: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            let top = top + offset
            let x = userInterfaceLayoutDirection == .rightToLeft ? width - leading - w : leading
            child.frame = NSRect(
                x: x, y: isFlipped ? top : bounds.height - top - h, width: max(0, w), height: max(0, h))
        }
        let inset: CGFloat = 15
        let trailing = check.isHidden ? inset : inset + ReaderChrome.actionSize
        let headingWidth = width - inset - 22 - trailing
        let available = headingWidth - ceil(title.intrinsicContentSize.width) - ReaderChrome.inset - ReaderChrome.gap
        let option = badgeOptions.first { $0.width <= available }
        if let option, option.text != badge.stringValue { badge.stringValue = option.text }
        badge.isHidden = option == nil
        let labelWidth = option?.width ?? 0
        if excerpt.startsMore { place(section, 6, -23, width - 12, 20) }
        place(
            check, width - inset - ReaderChrome.actionSize, 21 - ReaderChrome.actionSize / 2,
            ReaderChrome.actionSize, ReaderChrome.actionSize)
        place(icon, inset, 13, 16, 16)
        place(title, inset + 22, 11, headingWidth - (option == nil ? 0 : labelWidth + ReaderChrome.gap), 20)
        place(badge, width - trailing - labelWidth, 13, labelWidth, 16)
        place(quote, inset, 35, width - 2 * inset, height - 77)
        let linkWidth = min(excerpt.selection ? width - 2 * inset : width * 0.58, go.fittingSize.width + 4)
        place(go, inset, height - 40, linkWidth, 28)
        place(detail, inset + linkWidth + 6, height - 34, width - linkWidth - 2 * inset - 6, 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        var card = bounds.insetBy(dx: 2, dy: 4)
        if excerpt.startsMore {
            card.size.height -= 26
            if isFlipped { card.origin.y += 26 }
        }
        let shape = NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12)
        let active = (superview as? NSTableRowView)?.isSelected == true
        let tint = NSColor.controlAccentColor
        // Use the same opaque material behind labels and links for every
        // source. The quote glyph already identifies the original passage.
        NSColor.controlBackgroundColor.setFill()
        shape.fill()
        if hover, go.isEnabled, window?.isKeyWindow == true, let accent = tint.usingColorSpace(.sRGB) {
            accent.withAlphaComponent(0.08).setFill()
            shape.fill()
        }
        if active {
            let contrast = ReaderChrome.increasedContrast(in: self)
            (contrast ? NSColor.labelColor : tint).setStroke()
            shape.lineWidth = contrast ? 2 : 1.5
            shape.stroke()
        }
        super.draw(dirtyRect)
    }
}
