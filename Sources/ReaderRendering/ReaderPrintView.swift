import AppKit

/// A separate TextKit layout for the paper width. Printing never moves the
/// reader's viewport or changes its disclosure state or annotation selection.
@MainActor
final class ReaderPrintView: NSView {
    private let document: MarkdownDocument
    private let size: ReaderTextSize
    private let paperAppearance = NSAppearance(named: .aqua)!
    private let typesetter = MediaTextView(usingTextLayoutManager: true)
    private let initialInfo: NSPrintInfo
    private var pageSize: CGSize = .zero
    private var pages: [CGRect] = []
    private var fragments: [NSTextLayoutFragment] = []
    override var isFlipped: Bool { true }

    init(document: MarkdownDocument, size: ReaderTextSize, printInfo: NSPrintInfo) {
        self.document = document
        self.size = size
        initialInfo = printInfo
        super.init(frame: .zero)
        clipsToBounds = true
        appearance = paperAppearance
        typesetter.appearance = paperAppearance
        typesetter.printTextSize = size
        typesetter.textContainerInset = .zero
        typesetter.textContainer?.lineFragmentPadding = 0
        typesetter.textContainer?.widthTracksTextView = false
        typesetter.isEditable = false
        typesetter.drawsBackground = false
        typesetter.usesAdaptiveColorMappingForDarkAppearance = false
        typesetter.setCodeBlocks(document.codeBlocks, allowsCopy: false)
    }

    required init?(coder: NSCoder) { nil }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        let info = NSPrintOperation.current?.printInfo ?? initialInfo
        let scale = max(0.01, info.scalingFactor)
        let area = CGSize(width: max(1, (info.paperSize.width - info.leftMargin - info.rightMargin) / scale),
                          height: max(1, (info.paperSize.height - info.topMargin - info.bottomMargin) / scale))
        if pageSize != area {
            pageSize = area
            paperAppearance.performAsCurrentDrawingAppearance { paginate() }
        }
        range.pointee = NSRange(location: 1, length: pages.count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        pages.indices.contains(page - 1) ? pages[page - 1] : .zero
    }

    private func paginate() {
        let width = pageSize.width
        let height = pageSize.height
        guard let storage = typesetter.textStorage, let layout = typesetter.textLayoutManager,
              let content = layout.textContentManager else { return }
        typesetter.frame = NSRect(x: 0, y: 0, width: width, height: height)
        typesetter.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        storage.setAttributedString(document.text)
        ReaderTextStyle.apply(size, original: document.text, to: storage)
        let all = NSRange(location: 0, length: storage.length)
        document.text.enumerateAttribute(.attachment, in: all) { value, range, _ in
            guard let media = value as? MediaAttachment else { return }
            let image = media.media?.image(for: self.paperAppearance) ?? media.image
            let copy = MediaAttachment(image: image, title: media.title)
            copy.displayWidth = media.displayWidth ?? image?.size.width
            copy.displayHeight = min(media.displayHeight ?? height, height * 0.9)
            storage.addAttribute(.attachment, value: copy, range: range)
        }
        for item in document.disclosures {
            // Disclosure controls are screen affordances. Retain the summary and
            // all body paragraphs in the printed document.
            storage.removeAttribute(.link, range: item.summary)
            if let marker = storage.attribute(.attachment, at: item.summary.location, effectiveRange: nil) as? NSTextAttachment,
               marker === item.marker {
                let position = NSRange(location: item.summary.location, length: 1)
                storage.removeAttribute(.attachment, range: position)
                storage.replaceCharacters(in: position, with: "\u{200B}")
            }
        }
        for table in document.tableRanges {
            document.text.enumerateAttribute(ReaderTextStyle.tableRow, in: table) { value, range, _ in
                guard let row = value as? ReaderTableRow else { return }
                let geometry = row.geometry(width: width, scale: CGFloat(self.size.rawValue) / ReaderTextStyle.bodySize)
                let paragraph = row.paragraph(storage.attributedSubstring(from: range), geometry: geometry)
                storage.replaceCharacters(in: range, with: paragraph.attributedString)
            }
        }

        if let properties = document.detachedFrontMatter {
            let prefix = NSTextStorage()
            let disclosure = DocumentProperties.append(properties, source: document.source, to: prefix) { _, _, _ in }
            prefix.removeAttribute(.link, range: disclosure.summary)
            prefix.deleteCharacters(in: NSRange(location: disclosure.summary.location, length: 1))
            ReaderTextStyle.apply(size, original: NSAttributedString(attributedString: prefix), to: prefix)
            storage.insert(prefix, at: 0)
        }

        layout.ensureLayout(for: content.documentRange)
        fragments.removeAll(keepingCapacity: true)
        var boundaries: [CGFloat] = [0]
        var bottom: CGFloat = 0
        layout.enumerateTextLayoutFragments(from: content.documentRange.location, options: [.ensuresLayout]) { fragment in
            self.fragments.append(fragment)
            let frame = fragment.layoutFragmentFrame
            bottom = max(bottom, frame.maxY)
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                let top = frame.minY + line.typographicBounds.minY
                // The first line's leading space belongs with it (including a code header).
                boundaries.append(line === fragment.textLineFragments.first ? frame.minY : top)
            }
            return true
        }
        bottom = max(1, ceil(bottom))
        pages.removeAll(keepingCapacity: true)
        var top: CGFloat = 0
        var next = 0
        while top < bottom {
            let limit = min(bottom, top + height)
            while next < boundaries.count && boundaries[next] <= limit { next += 1 }
            let lastBreak = next > 0 ? boundaries[next - 1] : limit
            let end = limit == bottom || lastBreak <= top ? limit : lastBreak
            pages.append(CGRect(x: 0, y: top, width: width, height: end - top))
            top = end
        }
        setFrameSize(NSSize(width: width, height: bottom))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        paperAppearance.performAsCurrentDrawingAppearance {
            NSColor.white.setFill()
            bounds.intersection(dirtyRect).fill()
            typesetter.drawMarkdownBlocks(in: dirtyRect)
            typesetter.drawCodePanels(in: dirtyRect)
            for fragment in fragments where fragment.layoutFragmentFrame.intersects(dirtyRect) {
                fragment.draw(at: fragment.layoutFragmentFrame.origin, in: ctx)
            }
        }
    }
}
