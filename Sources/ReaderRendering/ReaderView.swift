import AppKit

@MainActor
public final class ReaderView: NSScrollView, NSTextViewDelegate {
    public let textView: NSTextView = MediaTextView(usingTextLayoutManager: true)
    public var onCommentMarker: ((UUID) -> Void)?
    /// Only interactive readers opt in. Resolve availability for the active revision at invocation time.
    public var selectionActions: (() -> ReaderSelectionActions?)? {
        didSet {
            dismissSelectionActions()
            guard (oldValue == nil) != (selectionActions == nil) else { return }
            let inset = textView.textContainerInset
            updateReadingColumn()
            // AppKit may otherwise finish the reflow while building its
            // contextual menu, moving a clicked passage away from the pointer.
            if textView.window != nil, inset != textView.textContainerInset {
                textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            }
        }
    }
    var selectionToolbar: SelectionToolbar?
    var assistantHighlights: [NSRange] = []
    var focusedAssistantHighlight: NSRange?
    public var onOutline: (([ReaderHeading]) -> Void)?
    public var onMedia: ((ReaderMedia) -> Void)?
    public var onFullScreenMedia: ((ReaderMedia) -> Void)?
    public var onHeadingLink: ((String) -> Void)?
    public var onOpenDocument: ((URL, String?) -> Void)?
    private var fileURL: URL?
    public var onExternalLink: ((URL) -> Void)?
    public var allowsMediaInspection = true
    public var allowsCodeCopy = true
    public var showsInlineDocumentProperties = true
    public var documentProperties: ReaderDocumentProperties? { document?.documentProperties }
    /// The exact Markdown used to render this view, even if the file has since changed.
    public var rawMarkdown: String? { document?.source }
    public var headings: [ReaderHeading] { document?.headings ?? [] }

    public func heading(at offset: Int) -> String? {
        headingEntry(at: offset)?.title
    }

    /// Resolve repeated titles by their document IDs without laying out any
    /// offscreen paragraphs while the reader scrolls.
    public func headingID(at offset: Int) -> String? {
        headingEntry(at: offset)?.id
    }

    private func headingEntry(at offset: Int) -> ReaderHeading? {
        guard let document else { return nil }
        let headings = document.headings
        var lower = 0
        var upper = headings.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if let range = document.destinations[headings[mid].id], range.location <= offset {
                lower = mid + 1
            } else {
                upper = mid
            }
        }
        return lower > 0 ? headings[lower - 1] : nil
    }
    public static let copyCodeBlockAction = #selector(MediaTextView.copyReaderCodeBlock(_:))
    public var textSize: ReaderTextSize = .standard {
        didSet {
            updateReadingColumn()
            if oldValue != textSize, let document, let storage = textView.textStorage {
                ReaderTextStyle.apply(textSize, original: document.text, to: storage)
            }
        }
    }

    private var disclosures: ReaderDisclosures?
    private var paragraphPresentation: ReaderParagraphPresentation?
    private var tableColumnWidth: CGFloat?
    private var document: MarkdownDocument?
    private var imageLoad: Task<Void, Never>?

    public init() {
        super.init(frame: .zero)
        hasVerticalScroller = true
        autohidesScrollers = true
        textView.clipsToBounds = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        if #available(macOS 15.0, *) {
            // Present summaries and rewrites in the system panel. The page and
            // both comparison snapshots keep their exact text and anchor ranges.
            textView.writingToolsBehavior = .limited
        }
        textView.usesAdaptiveColorMappingForDarkAppearance = false
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.usesFindBar = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: 24, height: 24)
        textView.backgroundColor = .textBackgroundColor
        textView.delegate = self
        documentView = textView
    }

    required init?(coder: NSCoder) { nil }
    deinit { imageLoad?.cancel() }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let document, let storage = textView.textStorage else { return }
        for (attachment, range) in document.themedMedia {
            if let image = attachment.media?.image(for: effectiveAppearance), image !== attachment.resolvedImage {
                attachment.install(image)
                storage.edited(.editedAttributes, range: range, changeInLength: 0)
            }
        }
        textView.needsDisplay = true
    }

    public override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if let selectionToolbar, selectionToolbar.viewport != clipView.bounds { dismissSelectionActions() }
        textView.needsLayout = true
    }

    public override func accessibilityChildren() -> [Any]? {
        let native = super.accessibilityChildren() ?? []
        let media = textView.subviews.compactMap { $0 as? MediaViewport }
            .sorted { $0.frame.minY == $1.frame.minY ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
        let copies = textView.subviews.compactMap { $0 as? CodeCopyButton }.sorted { $0.frame.minY < $1.frame.minY }
        let comments = textView.subviews.compactMap { $0 as? CommentMarkerButton }.sorted { $0.frame.minY < $1.frame.minY }
        let controls = selectionToolbar?.buttons ?? []
        return native + media + copies + comments + controls
    }

    public override func tile() {
        super.tile()
        updateReadingColumn()
    }

    private func updateReadingColumn() {
        let width = contentSize.width
        guard width > 0 else { return }
        let gutter = min(44, max(14, floor(width * 0.045)))
        let measure = CGFloat(textSize.rawValue) * 42
        // The first saved comment must not rewrap either pane and invalidate
        // the change connectors. Reserve the lane as soon as review is available.
        let interactive = selectionActions != nil || (textView as? MediaTextView)?.commentMargin.isEmpty == false
        let margin = interactive ? CommentMarkerButton.size.width + 6 : 0
        let inset = NSSize(width: max(gutter, margin, floor((width - measure) / 2)), height: max(24, gutter))
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        let column = width - 2 * inset.width
        if column != tableColumnWidth {
            tableColumnWidth = column
            refreshTableParagraphs()
        }
    }

    private func refreshTableParagraphs() {
        guard let document, let storage = textView.textStorage, storage.length == document.text.length else { return }
        storage.beginEditing()
        for range in document.tableRanges { storage.edited(.editedAttributes, range: range, changeInLength: 0) }
        storage.endEditing()
    }

    public func openDocument(at url: URL) throws {
        let source = try ReaderFileData.text(url.resolvingSymlinksInPath())
        try showDocument(source, at: url)
    }

    @discardableResult
    public func showDocument(_ source: String, at url: URL, comparedWith baseline: String? = nil,
                             baselineURL: URL? = nil) throws -> [ReaderChange] {
        let next = try MarkdownDocument(source: source, directory: url.deletingLastPathComponent(),
                                        appearance: effectiveAppearance, allowsCodeCopy: allowsCodeCopy,
                                        showsInlineDocumentProperties: showsInlineDocumentProperties)
        var changes: [ReaderChange] = []
        if let baseline {
            let previous = try MarkdownDocument(source: baseline,
                directory: (baselineURL ?? url).deletingLastPathComponent(),
                appearance: effectiveAppearance, allowsCodeCopy: false, showsInlineDocumentProperties: showsInlineDocumentProperties)
            changes = next.compare(with: previous)
        }
        install(next, at: url)
        return changes
    }

    public func showSourceDiff(_ diff: String, at url: URL) throws -> [NSRange] {
        let next = try MarkdownDocument(source: "", directory: url.deletingLastPathComponent(),
                                        appearance: effectiveAppearance, allowsCodeCopy: false)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        next.text.append(NSAttributedString(string: diff, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ]))
        let all = NSRange(location: 0, length: next.text.length)
        CodeHighlighter.highlight(next.text, range: all, language: "diff")
        let hunks = try NSRegularExpression(pattern: #"(?m)^@@[^\r\n]*"#)
        let ranges = hunks.matches(in: diff, range: all).map(\.range)
        if let first = ranges.first {
            let lines = try NSRegularExpression(pattern: #"(?m)^[+-][^\r\n]*"#)
            for match in lines.matches(in: diff, range: NSRange(first.location..<all.upperBound)) {
                let tone: ReaderChangeMark.Tone = next.text.mutableString.character(at: match.range.location) == 43 ? .added : .removed
                ReaderChangeMark.apply(tone, to: next.text, range: match.range)
            }
        }
        install(next, at: url)
        return ranges
    }

    public func showRawMarkdown(_ source: String, at url: URL) throws {
        let next = try MarkdownDocument(source: source, directory: url.deletingLastPathComponent(),
                                        appearance: effectiveAppearance, allowsCodeCopy: false, showsInlineDocumentProperties: false)
        next.makeRaw()
        install(next, at: url)
    }

    /// Two revisions in one raw reading surface; current source remains
    /// selectable with inserted old passages carrying deletion styling.
    @discardableResult
    public func showRawComparison(_ source: String, at url: URL, comparedWith baseline: String) throws -> [ReaderChange] {
        let next = try MarkdownDocument(source: source, directory: url.deletingLastPathComponent(), appearance: effectiveAppearance,
                                        allowsCodeCopy: false, showsInlineDocumentProperties: false)
        next.makeRaw()
        let previous = try MarkdownDocument(
            source: baseline, directory: url.deletingLastPathComponent(), appearance: effectiveAppearance,
            allowsCodeCopy: false, showsInlineDocumentProperties: false)
        previous.makeRaw()
        let changes = next.compareRaw(with: previous)
        if source.isEmpty, !baseline.isEmpty { next.useRemovedOutline(from: previous) }
        install(next, at: url)
        return changes
    }

    /// Install one intact revision of a comparison. The returned regions have
    /// the same edit order and kind in both readers, even when a region has no
    /// text on one side. This makes synchronized scrolling independent of
    /// how the two documents wrap or lay out their different content.
    @discardableResult
    public func showComparedSnapshot(
        _ source: String, at url: URL, against other: String,
        otherURL: URL, isCurrent: Bool, raw: Bool, otherRaw: Bool = false
    ) throws -> [ReaderChange] {
        let next = try MarkdownDocument(
            source: source, directory: url.deletingLastPathComponent(), appearance: effectiveAppearance,
            allowsCodeCopy: allowsCodeCopy && !raw,
            showsInlineDocumentProperties: !raw && showsInlineDocumentProperties)
        let edits: [SnapshotEdit]
        let otherText: String
        let projection: SnapshotProjection?
        if raw || otherRaw {
            // Both panes compare the same source lines. Only the rendered
            // pane needs to project those edits into its display coordinates.
            if raw { next.makeRaw() }
            otherText = other
            edits = DocumentComparison.rawEdits(
                current: isCurrent ? source : other, baseline: isCurrent ? other : source)
            projection = raw || edits.isEmpty ? nil : next.snapshotProjection()
        } else {
            projection = nil
            let previous = try MarkdownDocument(
                source: other, directory: otherURL.deletingLastPathComponent(),
                appearance: effectiveAppearance, allowsCodeCopy: allowsCodeCopy,
                showsInlineDocumentProperties: showsInlineDocumentProperties)
            otherText = previous.text.string
            edits = isCurrent ? next.snapshotEdits(with: previous) : previous.snapshotEdits(with: next)
        }
        let changes = edits.map { $0.change(isCurrent: isCurrent, projection: projection) }
        let ownText = projection == nil ? next.text.string : source
        let earlierText = (isCurrent ? otherText : ownText) as NSString
        let currentText = (isCurrent ? ownText : otherText) as NSString
        let marks = zip(changes, edits).map { change, edit -> ReaderChangeMark in
            let tone: ReaderChangeMark.Tone =
                change.kind == .added || (change.kind == .modified && isCurrent) ? .added : .removed
            ReaderChangeMark.apply(tone, to: next.text, range: change.range)
            if change.kind == .modified, change.range.length > 0,
                edit.before.length + edit.current.length <= 3200
            {
                let old = earlierText.substring(with: edit.before)
                let new = currentText.substring(with: edit.current)
                for detail in DocumentComparison.replacementDetails(
                    before: old, current: new, isCurrent: isCurrent)
                {
                    let start = isCurrent ? edit.current.location : edit.before.location
                    let range = NSRange(location: start + detail.location, length: detail.length)
                    let visible = projection?.detail(for: range) ?? range
                    if visible.length > 0, NSIntersectionRange(change.range, visible) == visible {
                        ReaderChangeMark.applyDetail(tone, to: next.text, range: visible)
                    }
                }
            }
            return ReaderChangeMark(range: change.range, tone: tone)
        }
        install(next, at: url)
        if let host = textView as? MediaTextView {
            host.changeMarks = marks
            host.needsDisplay = true
        }
        return changes
    }

    private func install(_ next: MarkdownDocument, at url: URL) {
        dismissSelectionActions()
        clearAssistantHighlights()
        imageLoad?.cancel()
        fileURL = url
        document = next
        setCommentMarkers([])
        prepareMedia(in: next)
        (textView as? MediaTextView)?.setCodeBlocks(next.codeBlocks, allowsCopy: allowsCodeCopy)
        let manager = textView.textLayoutManager?.textContentManager as? NSTextContentStorage
        manager?.delegate = nil
        textView.textStorage?.setAttributedString(next.text)
        if let host = textView as? MediaTextView {
            host.changeMarks = ReaderChangeMark.marks(in: next.text)
            host.needsDisplay = true
        }
        textView.setAccessibilityCustomActions(nil)
        disclosures = next.disclosures.isEmpty ? nil : ReaderDisclosures(next.disclosures, view: textView,
                                                                              expanded: !allowsMediaInspection)
        paragraphPresentation = ReaderParagraphPresentation(view: self, disclosures: disclosures)
        manager?.delegate = paragraphPresentation
        refreshTableParagraphs()
        if textSize != .standard, let storage = textView.textStorage {
            ReaderTextStyle.apply(textSize, original: next.text, to: storage)
        }
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
        onOutline?(next.headings)

        guard !next.downloads.isEmpty else { imageLoad = nil; return }
        imageLoad = Task { [weak self] in
            await RemoteImageLoader.fill(next.downloads) { range in
                guard let self, self.document === next else { return }
                self.textView.textStorage?.edited(.editedAttributes, range: range, changeInLength: 0)
            }
        }
    }

    private func prepareMedia(in document: MarkdownDocument) {
        guard let host = textView as? MediaTextView else { return }
        host.resetMedia()
        guard allowsMediaInspection else { return }
        let text = document.text
        let string = text.string as NSString
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let attachment = value as? MediaAttachment,
                  text.attribute(.link, at: range.location, effectiveRange: nil) == nil else { return }
            host.hasInteractiveMedia = true
            attachment.reader = self
            let paragraph = string.substring(with: string.paragraphRange(for: range))
            attachment.standsAlone = paragraph.trimmingCharacters(in: .whitespacesAndNewlines) == "\u{fffc}"
        }
    }

    public func printOperation(printInfo: NSPrintInfo = .shared) -> NSPrintOperation? {
        guard let document, let fileURL, let info = printInfo.copy() as? NSPrintInfo else { return nil }
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let view = ReaderPrintView(document: document, size: textSize, printInfo: info)
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = fileURL.deletingPathExtension().lastPathComponent
        return operation
    }

    public func scrollToHeading(id: String) {
        if let range = document?.destinations[id] {
            revealRange(range)
        }
    }

    /// Display open comments alongside all annotated passages, including
    /// standalone highlights. No text storage or source coordinates change.
    public func setCommentMarkers(
        _ markers: [ReaderCommentMarker], highlights: [NSRange] = [], comparison: Bool = false
    ) {
        guard let host = textView as? MediaTextView else { return }
        host.commentMargin.set(markers, highlights: highlights, comparison: comparison, in: host)
        updateReadingColumn()
    }

    public func revealRange(_ range: NSRange) {
        disclosures?.reveal(range)
        textView.scrollRangeToVisible(range)
    }

    /// The top of the visual line containing the anchor in document coordinates.
    /// Empty intervals use the following line, or the end of the last line.
    public func verticalPosition(for range: NSRange) -> CGFloat? {
        verticalSpans(for: [NSRange(location: range.location, length: 0)]).first.flatMap { $0?.lowerBound }
    }

    /// Bounds of the first and last *displayed* lines of each UTF-16 range.
    /// The batch ensures layout once; scroll-only changes don't alter the
    /// returned document coordinates. An empty range is a zero-height anchor.
    public func verticalSpans(for ranges: [NSRange]) -> [ClosedRange<CGFloat>?] {
        guard let storage = textView.textStorage, let layout = textView.textLayoutManager,
              let content = layout.textContentManager else { return ranges.map { _ in nil } }
        let length = storage.length
        layout.ensureLayout(for: content.documentRange)
        let origin = textView.textContainerOrigin.y
        func lineBounds(at offset: Int) -> ClosedRange<CGFloat>? {
            guard length > 0 else { return origin...origin }
            let anchor = min(offset, length - 1)
            guard let point = content.location(content.documentRange.location, offsetBy: anchor),
                  let fragment = layout.textLayoutFragment(for: point) else { return nil }
            let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let lines = fragment.textLineFragments
            guard let line = lines.first(where: { NSLocationInRange(anchor - start, $0.characterRange) }) ?? lines.last else { return nil }
            let y = origin + fragment.layoutFragmentFrame.minY
            let lineRect = line.typographicBounds.offsetBy(dx: 0, dy: y)
            return lineRect.minY...lineRect.maxY
        }
        return ranges.map { range in
            guard range.location >= 0, range.location <= length, range.length >= 0,
                  range.length <= length - range.location, let first = lineBounds(at: range.location) else { return nil }
            if range.length == 0 {
                let anchor = range.location == length ? first.upperBound : first.lowerBound
                return anchor...anchor
            }
            // End at the last included line, not at the following unchanged line.
            guard let last = lineBounds(at: range.upperBound - 1) else { return nil }
            return first.lowerBound...max(first.upperBound, last.upperBound)
        }
    }

    public func verticalPosition(forHeading id: String) -> CGFloat? {
        guard let range = document?.destinations[id] else { return nil }
        return verticalPosition(for: range)
    }

    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        commandSelector == #selector(NSResponder.insertNewline(_:)) && disclosures?.toggle(at: textView.selectedRange().location) == true
    }

    public func sourceRange(for range: NSRange) -> NSRange? { document?.sourceRange(for: range) }

    /// Returns only an exact, unambiguous representation in the current revision.
    public func displayRange(forSourceRange range: NSRange) -> NSRange? {
        document?.displayRange(forSourceRange: range)
    }

    /// A citation may include hidden Markdown delimiters at either edge.
    public func assistantDisplayRange(forSourceRange range: NSRange) -> NSRange? {
        document?.displayRange(forSourceRange: range, clippingToVisibleText: true)
    }

    public nonisolated static let markdownExtensions = ["md", "markdown", "mdown", "mkd"]

    public nonisolated static func isMarkdownFile(_ url: URL) -> Bool {
        markdownExtensions.contains(url.pathExtension.lowercased())
    }

    static func relativeDocument(_ link: URL, from file: URL) -> URL? {
        guard let parts = URLComponents(url: link, resolvingAgainstBaseURL: false),
              parts.scheme == nil, parts.host == nil,
              !parts.path.isEmpty, !parts.path.hasPrefix("/") else { return nil }
        let target = file.deletingLastPathComponent().appendingPathComponent(parts.path).standardizedFileURL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return landingDocument(in: target)
        }
        return isMarkdownFile(target) ? target : nil
    }

    public nonisolated static func landingDocument(in directory: URL) -> URL? {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return nil }
        let candidates = files.filter { isMarkdownFile($0) && (try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) == true }
        for stem in ["readme", "index"] {
            if let file = candidates.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == stem }) { return file }
        }
        return nil
    }

    public func restoreScrollPosition(_ position: CGPoint) {
        if let layout = textView.textLayoutManager, let content = layout.textContentManager {
            layout.ensureLayout(for: content.documentRange)
        }
        textView.layoutSubtreeIfNeeded()
        let visible = contentView.bounds.size
        let paper = textView.frame.size
        let point = CGPoint(x: min(max(0, position.x), max(0, paper.width - visible.width)),
                            y: min(max(0, position.y), max(0, paper.height - visible.height)))
        contentView.scroll(to: point)
        reflectScrolledClipView(contentView)
    }

    public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return true }
        if url == ReaderDisclosures.link {
            disclosures?.toggle(at: charIndex)
        } else if url.scheme == nil, url.host == nil, url.path.isEmpty, let fragment = url.fragment {
            let id = fragment.removingPercentEncoding ?? fragment
            if onHeadingLink != nil, !id.hasPrefix("footnote:"), document?.destinations[id] != nil {
                onHeadingLink?(id)
            } else {
                scrollToHeading(id: id)
            }
        } else if let fileURL, let target = Self.relativeDocument(url, from: fileURL) {
            onOpenDocument?(target, URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment)
        } else if let scheme = url.scheme?.lowercased(), ["https", "http", "mailto"].contains(scheme) {
            onExternalLink?(url)
        }
        // Consume all other URL schemes so document text cannot launch local applications.
        return true
    }
}
