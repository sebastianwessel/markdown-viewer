import AppKit
import ReaderRendering

extension GitSnapshot {
    func verifiedCommentLine(path: String, line: Int, startLine: Int? = nil, previous: Bool, head: String) -> (
        String, NSRange
    )? {
        let first = startLine ?? line
        guard currentCommit == head, change.path.utf8.elementsEqual(path.utf8),
            first > 0, first <= line,
            let (source, start) = sourceLine(first, previous: previous),
            let (_, end) = sourceLine(line, previous: previous),
            end.upperBound > start.location
        else { return nil }
        let range = NSRange(start.location..<end.upperBound)
        guard GitHubReviewPreview.lines(for: range, in: source, patch: diff, previous: previous) == first...line
        else { return nil }
        return (source, range)
    }

    /// Git counts LF only. Retain the CR in offsets but exclude it from the
    /// selected line, including for a file with mixed line endings.
    fileprivate func sourceLine(_ line: Int, previous: Bool) -> (String, NSRange)? {
        guard line > 0, let bytes = previous ? old : new,
            let source = String(data: bytes, encoding: .utf8)
        else { return nil }
        let text = source as NSString
        var start = 0
        for _ in 1..<line {
            let end = text.range(of: "\n", options: .literal, range: NSRange(start..<text.length))
            guard end.location != NSNotFound else { return nil }
            start = end.upperBound
        }
        let end = text.range(of: "\n", options: .literal, range: NSRange(start..<text.length))
        var limit = end.location == NSNotFound ? text.length : end.location
        if limit > start && text.character(at: limit - 1) == 13 { limit -= 1 }
        return (source, NSRange(start..<limit))
    }

    /// A citation is one line. Derive its side and column from the hunk,
    /// then verify the entire line against the captured blob. Matching by
    /// text alone would jump to the wrong occurrence of a repeated sentence.
    func assistantDiffPassage(_ range: NSRange) -> (range: NSRange, previous: Bool)? {
        let patch = diff as NSString
        guard range.location >= 0, range.length > 0, range.location <= patch.length,
            range.length <= patch.length - range.location, Range(range, in: diff) != nil
        else { return nil }
        var before = 0
        var after = 0
        var offset = 0
        while offset <= range.location {
            let end = patch.range(of: "\n", options: .literal, range: NSRange(offset..<patch.length))
            let limit = end.location == NSNotFound ? patch.length : end.location
            let line = patch.substring(with: NSRange(offset..<limit))
            if line.hasPrefix("@@ ") {
                let parts = line.split(separator: " ")
                guard parts.count >= 4, parts[3] == "@@", parts[1].first == "-", parts[2].first == "+",
                    let left = Int(parts[1].dropFirst().prefix { $0 != "," }), left >= 0, left <= (old?.count ?? 0) + 1,
                    let right = Int(parts[2].dropFirst().prefix { $0 != "," }), right >= 0,
                    right <= (new?.count ?? 0) + 1
                else { return nil }
                before = left
                after = right
            } else if before > 0 || after > 0, let marker = line.first, " +-".contains(marker) {
                if range.location < limit {
                    let previous = marker == "-"
                    let body = line.dropFirst().dropLast(line.last == "\r" ? 1 : 0)
                    guard let (source, row) = sourceLine(previous ? before : after, previous: previous),
                        (source as NSString).substring(with: row).utf8.elementsEqual(body.utf8)
                    else { return nil }
                    let column = max(0, range.location - offset - 1)
                    let stop = range.upperBound - offset - 1
                    guard column < stop, stop <= row.length else { return nil }
                    return (NSRange(location: row.location + column, length: stop - column), previous)
                }
                if marker != "+" { before += 1 }
                if marker != "-" { after += 1 }
            }
            offset = limit + 1
        }
        return nil
    }
}

/// Keeps the two independent presentation choices and review snapshots apart
/// from the ordinary reading view, including its selection and position.
@MainActor
final class DocumentReviewSession: NSViewController {
    private let reader: ReaderView
    private let headerView: NSView?
    private var accessories: (top: NSView, bottom: NSView)?

    func installAccessories(on pane: NSSplitViewItem) {
        let top = NSSplitViewItemAccessoryViewController()
        let bottom = NSSplitViewItemAccessoryViewController()
        for accessory in [top, bottom] {
            accessory.automaticallyAppliesContentInsets = false
            accessory.view = NSView()
        }
        // Each group protects its own labels. Let the document fade through
        // the spaces between groups instead of painting a full-width strip.
        if #available(macOS 26.1, *) {
            top.preferredScrollEdgeEffectStyle = .soft
            bottom.preferredScrollEdgeEffectStyle = .soft
        }
        accessories = (top.view, bottom.view)
        pane.addTopAlignedAccessoryViewController(top)
        pane.addBottomAlignedAccessoryViewController(bottom)
    }
    let timeline = TimelineController()
    var nextFocus: TimelineController.Focus?
    var isHistorical: Bool { baseline == .workingTree && snapshot?.currentCommit != nil && !isCheckpoint }

    private let footer: ComparisonFooter?
    private let comparison = ReaderView()
    private let previous = ReaderView()
    private let changesView = DocumentChangesView()
    #if !APP_STORE
        var parallelPull: (() -> GitHubReviewClient.Pull?)?
        private var parallelContext: ParallelContext? {
            guard isReady, !isCheckpoint, let snapshot, let options else { return nil }
            return ParallelContext(options: options, baseline: baseline, snapshot: snapshot, pull: parallelPull?())
        }
        var canCheckTogether: Bool { parallelContext != nil && view.window?.attachedSheet == nil }
        func checkTogether() {
            guard let window = view.window, window.attachedSheet == nil, let context = parallelContext else { return }
            let revision = snapshotID
            ParallelSheet.present(on: window, context: context) { [weak self] in
                self?.snapshotID == revision && self?.parallelContext != nil
            }
        }
    #endif
    private lazy var header = ReviewHeader(path: headerView, controls: changesView.view)
    let guidance = CommentGuidance()
    private let reviewSurface = NSView()
    private var splitConstraints: [NSLayoutConstraint] = []
    private var inlineConstraints: [NSLayoutConstraint] = []
    private let leftLabel = NSTextField(labelWithString: localized("changes.before"))
    private let rightLabel = NSTextField(labelWithString: localized("changes.current"))
    private let leftRendering = NSSegmentedControl()
    private let rightRendering = NSSegmentedControl()
    private let leftAbsent = NSTextField(labelWithString: localized("comparison.fileAbsent"))
    private let rightAbsent = NSTextField(labelWithString: localized("comparison.fileAbsent"))
    private lazy var gutter = ComparisonGutter(earlier: previous, current: comparison)
    private lazy var scrollLink = ComparisonScrollLink(earlier: previous, current: comparison)
    private let git = GitInspection()
    private var request: Task<Void, Never>?
    private var documentURL: URL?
    private var repositoryRoot: URL?
    private var pendingDestination: ReaderHistory.Entry?
    private var nextPassage: (position: PassagePosition, source: String)?
    private(set) var isLoading = false
    private var options: GitComparisonOptions?
    private(set) var baseline = GitComparisonBaseline.workingTree
    private var snapshot: GitSnapshot?
    private var snapshotID = UUID()

    var branchReviewScope: ReviewBranchScope? {
        guard isActive, !isCheckpoint, baseline != .workingTree else { return nil }
        return ReviewBranchScope(snapshot: isReady ? snapshot : nil)
    }

    var summaryInput: SummaryInput? {
        guard isReady, !isCheckpoint, let snapshot else { return nil }
        return SummaryInput(id: snapshotID, snapshot: snapshot)
    }

    /// Resolve evidence against exactly the blobs used to produce the summary.
    /// Markdown-only passages can require revealing the original source.
    @discardableResult
    func revealSummary(_ id: UUID, item: ReviewBrief.Item, comment: Bool) -> Bool {
        guard summaryInput?.id == id,
            let source = item.currentRange ?? item.beforeRange, source.length > 0
        else { return false }
        return revealSource(id, range: source, earlier: item.currentRange == nil, comment: comment)
    }

    /// GitHub numbers LF-delimited lines. Verify that the exact source line
    /// occurs in the local patch on the indicated side before navigating.
    func revealPullComment(path: String, line: Int, startLine: Int? = nil, previous: Bool, head: String) -> Bool {
        guard let input = summaryInput,
            let (_, range) = input.snapshot.verifiedCommentLine(
                path: path, line: line, startLine: startLine, previous: previous, head: head)
        else { return false }
        return revealSource(input.id, range: range, earlier: previous, comment: false)
    }

    private func revealSource(_ id: UUID, range source: NSRange, earlier: Bool, comment: Bool) -> Bool {
        guard !comment || canStartComment?() == true,
            let (surface, range) = passage(id, source: source, earlier: earlier),
            !comment || canStartComment?() == true
        else { return false }
        surface.window?.makeFirstResponder(surface.textView)
        surface.textView.setSelectedRange(range)
        surface.revealRange(range)
        followPassage(surface, range: range)
        return !comment || surface.commentOnSelection()
    }

    /// Resolve a source passage on its own revision. Only a deliberate jump
    /// can reveal a hidden revision or switch a pane to Markdown.
    private func passage(_ id: UUID, source: NSRange, earlier: Bool, citation: Bool = false) -> (ReaderView, NSRange)? {
        guard summaryInput?.id == id,
            let revision = revisions.first(where: { $0.side == (earlier ? "previous" : "current") }),
            source.location >= 0, source.length > 0, source.location <= revision.rawLength,
            source.length <= revision.rawLength - source.location, canLeaveRevision?() != false
        else { return nil }
        func projected(_ surface: ReaderView) -> NSRange? {
            citation
                ? surface.assistantDisplayRange(forSourceRange: source) : surface.displayRange(forSourceRange: source)
        }
        if displayMode == .inline && !showsBefore && (earlier || projected(comparison) == nil) {
            setDisplayMode(.sideBySide)
            guard displayMode == .sideBySide else { return nil }
        }
        let surface = earlier && displayMode == .sideBySide ? previous : comparison
        if projected(surface) == nil {
            if earlier { previousMode = .raw } else { currentMode = .raw }
            renderComparison(preserveViewport: true)
        }
        guard summaryInput?.id == id, let range = projected(surface) else { return nil }
        return (surface, range)
    }

    func assistantDiffPassage(_ range: NSRange, revision: UUID) -> (range: NSRange, previous: Bool)? {
        guard let input = summaryInput, input.id == revision else { return nil }
        return input.snapshot.assistantDiffPassage(range)
    }

    @discardableResult
    func showAssistantHighlights(
        _ ranges: [(range: NSRange, previous: Bool)], revision: UUID, selected: Int = 0, scroll: Bool = true
    ) -> Bool {
        guard summaryInput?.id == revision, ranges.indices.contains(selected) else { return false }
        let target = ranges[selected]
        if scroll, passage(revision, source: target.range, earlier: target.previous, citation: true) == nil {
            return false
        }
        clearAssistantHighlights()
        var focused = false
        for context in reviewContexts {
            let indices = ranges.indices.filter { ranges[$0].previous == (context.side == "previous") }
            guard !indices.isEmpty else { continue }
            let index = indices.firstIndex(of: selected)
            let visible = context.reader.showAssistantHighlights(
                indices.map { ranges[$0].range }, selected: index, scroll: scroll)
            if visible, index != nil {
                focused = true
                if scroll, let range = context.reader.assistantDisplayRange(forSourceRange: target.range) {
                    followPassage(context.reader, range: range)
                }
            }
        }
        return focused
    }

    func clearAssistantHighlights() {
        for surface in [reader, comparison, previous] { surface.clearAssistantHighlights() }
    }

    private var checkpointLabels: (previous: String, current: String)?
    private var isCheckpoint: Bool { checkpointLabels != nil }
    private var changeList: [ReaderChange] = []
    private var earlierChanges: [ReaderChange] = []
    private var previousMode: DocumentChangesView.RenderMode = .rendered
    private var currentMode: DocumentChangesView.RenderMode = .rendered
    // Inline follows the same revision as Outline. Switching layouts alone
    // preserves the pair of choices for the next side-by-side comparison.
    var renderMode: DocumentChangesView.RenderMode { showsBefore ? previousMode : currentMode }
    var hasMixedRendering: Bool {
        isReady && displayMode == .sideBySide && snapshot?.old != nil && snapshot?.new != nil
            && previousMode != currentMode
    }
    private(set) var displayMode: DocumentChangesView.DisplayMode = .sideBySide
    private var automaticLayout = true
    private var layoutRequest: Task<Void, Never>?
    private var selected = 0
    private var beforeProperties: ReaderDocumentProperties?
    private var afterProperties: ReaderDocumentProperties?

    private(set) var isActive = false
    var isReady: Bool { isActive && snapshot != nil && !reviewSurface.isHidden }
    var onLoadingFiles: (() -> Void)?
    var onChangedFiles: ((ProjectChanges?) -> Void)?
    var onModeChanged: (() -> Void)?
    var onShowProperties: (() -> Void)?
    var canStartComment: (() -> Bool)?
    var canLeaveRevision: (() -> Bool)?

    /// A hidden revision is eligible only inside the same verified snapshot.
    /// Keep digest work per render, not per annotation.
    private var revisions: [ReviewCaptureContext] = []

    var reviewContexts: [ReviewCaptureContext] {
        guard isReady else { return [] }
        return revisions.filter { displayMode == .sideBySide || $0.reader === comparison }
    }

    private func registerRevisions(_ snapshot: GitSnapshot, before: String, current: String) {
        revisions = []
        if snapshot.old != nil {
            revisions.append(
                .init(
                    reader: displayMode == .inline && showsBefore ? comparison : previous,
                    raw: before, side: "previous", commit: snapshot.baseCommit,
                    path: snapshot.change.oldPath ?? snapshot.change.path, comparisonHead: snapshot.currentCommit))
        }
        if snapshot.new != nil {
            revisions.append(
                .init(
                    reader: comparison, raw: current, commit: snapshot.currentCommit,
                    path: snapshot.change.path, comparisonHead: snapshot.currentCommit))
        }
    }

    func canRevealRevision(_ note: ReviewNote) -> Bool {
        guard isReady, !isCheckpoint, !note.isDocument, let range = note.source?.range,
            let context = revisions.first(where: { $0.matchesRevision(of: note) })
        else { return false }
        return range.location >= 0 && range.length > 0 && range.location <= context.rawLength
            && range.length <= context.rawLength - range.location
    }

    func revealRevision(_ note: ReviewNote) {
        guard canRevealRevision(note), let source = note.source else { return }
        if displayMode == .inline && !showsBefore { setDisplayMode(.sideBySide) }
        guard let context = reviewContexts.first(where: { $0.matchesRevision(of: note) }),
            context.range(for: note, comparing: true) == nil
        else { return }
        // A raw-only selection (such as a link destination) needs just one
        // source pane. Leave its partner's display preference intact.
        if source.side == "previous" {
            guard previousMode != .raw else { return }
            previousMode = .raw
        } else {
            guard currentMode != .raw else { return }
            currentMode = .raw
        }
        renderComparison(preserveViewport: true)
    }

    func followPassage(_ surface: ReaderView, range: NSRange) {
        guard isReady, surface === previous || surface === comparison else { return }
        let changes = surface === previous ? earlierChanges : changeList
        if let index = changes.firstIndex(where: { NSIntersectionRange($0.range, range).length > 0 }),
            index != selected, changeList.indices.contains(index)
        {
            selected = index
            updateControls()
        }
        if displayMode == .sideBySide { scrollLink.synchronize(from: surface) }
    }

    // Only offer the one-click action for a continuous, verifiable passage.
    // A replacement targets Current. A removal belongs exclusively to Previous.
    func commentTarget(at index: Int) -> (reader: ReaderView, range: NSRange)? {
        guard isReady, !isCheckpoint, changeList.indices.contains(index) else { return nil }
        let removed = changeList[index].kind == .removed
        if removed && displayMode == .inline && !showsBefore { return nil }
        let useLeft = removed && displayMode == .sideBySide
        let changes = useLeft ? earlierChanges : changeList
        let surface = useLeft ? previous : comparison
        guard changes.indices.contains(index) else { return nil }
        let range = changes[index].range
        let text = surface.textView.string as NSString
        guard range.length > 0, range.location >= 0, range.location <= text.length,
            range.length <= text.length - range.location
        else { return nil }
        let nonspace = CharacterSet.whitespacesAndNewlines.inverted
        let start = text.rangeOfCharacter(from: nonspace, options: [], range: range)
        guard start.location != NSNotFound else { return nil }
        let end = text.rangeOfCharacter(from: nonspace, options: .backwards, range: range)
        let trimmed = text.rangeOfComposedCharacterSequences(for: NSRange(start.location..<end.upperBound))
        guard surface.sourceRange(for: trimmed) != nil else { return nil }
        return (surface, trimmed)
    }

    func commentTitle(at index: Int? = nil) -> String? {
        let index = index ?? selected
        guard canStartComment?() == true, commentTarget(at: index) != nil else { return nil }
        return reviewControlsString(
            changeList[index].kind == .removed ? "reviewControls.commentPrevious" : "reviewControls.commentCurrent")
    }

    func commentOnChange(at index: Int? = nil) {
        let index = index ?? selected
        guard canStartComment?() == true, let target = commentTarget(at: index) else { return }
        if target.reader.selectionAnchorRect(for: target.range) == nil { select(index) }
        target.reader.window?.makeFirstResponder(target.reader.textView)
        target.reader.textView.setSelectedRange(target.range)
        followPassage(target.reader, range: target.range)
        target.reader.commentOnSelection()
    }

    /// This instance belongs to a read-only comparison sheet, independent of
    /// the reader's history, working copy and selected Git baseline.
    func showCheckpoint(
        root: URL, path: String, original: String?, current: String?, excerpt: String,
        labels: (previous: String, current: String)? = nil, rendering: DocumentChangesView.RenderMode? = .raw
    ) {
        _ = view
        isActive = true
        checkpointLabels = labels ?? (sidebarString("At handoff"), sidebarString("Now"))
        let renderingLabel = reviewControlsString("reviewControls.rendering")
        leftRendering.setAccessibilityLabel(previousVersionTitle + " · " + renderingLabel)
        rightRendering.setAccessibilityLabel(currentVersionTitle + " · " + renderingLabel)
        previous.allowsRemoteImages = reader.allowsRemoteImages
        comparison.allowsRemoteImages = reader.allowsRemoteImages
        let change = GitChange(
            root: root, path: path, oldPath: nil,
            status: current == nil ? .deleted : original == nil ? .added : .modified)
        snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: nil, currentCommit: nil,
            old: original.map { Data($0.utf8) }, new: current.map { Data($0.utf8) },
            diff: "")
        // Moving through the files in a checkpoint keeps each pane's display choice.
        if let rendering {
            previousMode = rendering
            currentMode = rendering
        }
        selected = 0
        header.showControls(true, split: !previous.isHidden)
        renderComparison(preserveViewport: false)
        if !excerpt.isEmpty {
            let location = (comparison.textView.string as NSString).range(of: excerpt, options: .literal)
            if location.location != NSNotFound { comparison.revealRange(location) }
        }
    }

    var displayedProperties: ReaderDocumentProperties? {
        isActive && snapshot != nil ? afterProperties : focusedReader.documentProperties
    }
    var propertyBaseline: ReaderDocumentProperties? { isActive ? beforeProperties : nil }
    var hasPropertyChanges: Bool {
        isActive && snapshot != nil && beforeProperties?.rawYAML != afterProperties?.rawYAML
    }

    var showsBefore: Bool { isReady && snapshot?.new == nil && snapshot?.old != nil }
    var canPrint: Bool { isReady && (snapshot?.new != nil || snapshot?.old != nil) }

    /// Print the intact version even when the visible comparison mixes revisions
    /// or contains raw Markdown. Never reopen an unrelated working copy.
    func printOperation() -> NSPrintOperation? {
        guard isReady, let snapshot, let bytes = snapshot.new ?? snapshot.old,
            let source = String(data: bytes, encoding: .utf8)
        else { return nil }
        let printReader = ReaderView()
        printReader.showsInlineDocumentProperties = false
        printReader.allowsMediaInspection = false
        printReader.textSize = comparison.textSize
        let url = showsBefore ? baselineURL(for: snapshot) : snapshot.change.url
        do {
            try printReader.showDocument(source, at: url)
            return printReader.printOperation()
        } catch { return nil }
    }

    private var historyReader: ReaderView?
    var isPreviewingHistory: Bool { historyReader != nil }

    func stopReadingHistory() {
        guard timeline.readingURL != nil || historyReader != nil else { return }
        dismissHistory()
        timeline.reset()
    }

    private func dismissHistory() {
        guard let surface = historyReader else { return }
        let restoreFocus = view.window?.firstResponder === surface.textView
        surface.removeFromSuperview()
        historyReader = nil
        reader.isHidden = false
        if restoreFocus { view.window?.makeFirstResponder(reader.textView) }
    }

    /// Keep the working document, its source mapping and scroll position intact.
    func preview(_ entry: DocumentTimeline.Entry?, range: NSRange?, url: URL) throws {
        guard let entry else {
            dismissHistory()
            if let range, let display = reader.displayRange(forSourceRange: range) {
                reader.revealRange(display)
            }
            return
        }
        let prior = focusedReader
        let fraction = ComparisonScrollLink.fraction(prior)
        let surface = historyReader ?? ReaderView()
        surface.textSize = reader.textSize
        surface.allowsMediaInspection = false
        surface.allowsRemoteImages = false
        surface.showsInlineDocumentProperties = reader.showsInlineDocumentProperties
        surface.onExternalLink = reader.onExternalLink
        surface.onOpenDocument = reader.onOpenDocument
        surface.onHeadingLink = { [weak surface] id in surface?.scrollToHeading(id: id) }
        try surface.showDocument(entry.after, at: url)
        if historyReader == nil {
            historyReader = surface
            surface.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(surface)
            NSLayoutConstraint.activate([
                surface.topAnchor.constraint(equalTo: reader.topAnchor),
                surface.bottomAnchor.constraint(equalTo: reader.bottomAnchor),
                surface.leadingAnchor.constraint(equalTo: reader.leadingAnchor),
                surface.trailingAnchor.constraint(equalTo: reader.trailingAnchor),
            ])
            let transfer = view.window?.firstResponder === reader.textView
            reader.isHidden = true
            if transfer { view.window?.makeFirstResponder(surface.textView) }
        }
        view.layoutSubtreeIfNeeded()
        if let range, let display = surface.displayRange(forSourceRange: range) {
            surface.textView.setSelectedRange(display)
            surface.revealRange(display)
        } else {
            surface.restoreScrollPosition(ComparisonScrollLink.position(surface, fraction: fraction))
        }
    }

    var focusedReader: ReaderView {
        if let historyReader { return historyReader }
        guard isReady else { return reader }
        // The current document drives Outline and history. For a removed file,
        // its earlier version is the only meaningful reading destination.
        if displayMode == .sideBySide, showsBefore { return previous }
        return comparison
    }

    /// Only the next Git request may consume this position. A later sidebar
    /// navigation, even to another file with identical text, starts afresh.
    func restorePassageOnEntry(_ position: PassagePosition, source: String) {
        nextPassage = (position, source)
    }

    func capturePassage(source: String) -> PassagePosition? {
        guard isReady, !isCheckpoint, !revisions.isEmpty, let snapshot,
            MarkdownDraft.matches(snapshot.new, source: source)
        else { return nil }
        // Current already follows Previous's scroll through the change landmarks.
        // The active selection, however, may belong to a different revision.
        var position = PassagePosition.capture(comparison)
        let host = view.window as? ReaderHostWindow
        if displayMode == .sideBySide,
            host?.lastFocusedReader === previous || view.window?.firstResponder === previous.textView,
            let old = snapshot.old, let before = String(data: old, encoding: .utf8)
        {
            position.selection = PassagePosition.capture(previous).selection.flatMap {
                Self.currentRange($0, from: before, to: source)
            }
        }
        return position
    }

    /// Require the surrounding source line(s) to survive uniquely on both
    /// sides. A deleted number must never jump to an unrelated matching value.
    private static func currentRange(_ range: NSRange, from before: String, to current: String) -> NSRange? {
        guard Range(range, in: before) != nil else { return nil }
        if before.utf8.elementsEqual(current.utf8) { return range }
        let text = before as NSString
        let paragraph = text.paragraphRange(for: range)
        let quote = text.substring(with: paragraph)
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.uniqueRange(of: quote) == paragraph, let match = (current as NSString).uniqueRange(of: quote),
            (current as NSString).paragraphRange(for: match) == match
        else { return nil }
        return NSRange(location: match.location + range.location - paragraph.location, length: range.length)
    }

    init(reader: ReaderView, headerView: NSView? = nil, footer: ComparisonFooter? = nil) {
        self.reader = reader
        self.headerView = headerView
        self.footer = footer
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }
    deinit { request?.cancel() }

    override func loadView() {
        for surface in [comparison, previous] {
            surface.allowsCodeCopy = false
            surface.allowsMediaInspection = false
            surface.showsInlineDocumentProperties = false
            surface.onOpenDocument = { [weak reader] in reader?.onOpenDocument?($0, $1) }
            surface.onExternalLink = { [weak reader] in reader?.onExternalLink?($0) }
        }
        comparison.onHeadingLink = { [weak reader] in reader?.onHeadingLink?($0) }
        previous.onHeadingLink = { [weak self] id in
            guard let self else { return }
            if focusedReader === previous { reader.onHeadingLink?(id) } else { previous.scrollToHeading(id: id) }
        }
        changesView.onRenderModeChange = { [weak self] in self?.setRenderMode($0) }
        changesView.onDisplayModeChange = { [weak self] in self?.setDisplayMode($0) }
        footer?.onBaselineChange = { [weak self] baseline in
            guard let self, isActive, let documentURL, baseline != self.baseline || isHistorical else { return }
            guard canLeaveRevision?() != false else {
                // NSPopUpButton selects first, before invoking its action.
                // Keep its displayed value on the still-visible comparison.
                footer?.setComparisonContext(
                    options, baseline: self.baseline, snapshot: snapshot, dates: timeline.dates)
                return
            }
            refresh(for: documentURL, baseline: baseline, root: options?.root)
        }
        changesView.onNext = { [weak self] in if let self { select(selected + 1) } }
        changesView.onPrevious = { [weak self] in if let self { select(selected - 1) } }
        changesView.onSelectChange = { [weak self] in self?.select($0) }
        gutter.onSelect = { [weak self] in self?.select($0) }
        gutter.commentTitle = { [weak self] index in self?.commentTitle(at: index) }
        gutter.onComment = { [weak self] index in self?.commentOnChange(at: index) }
        addChild(changesView)

        // A hidden arranged subview can be detached by NSStackView. Keep the
        // readers, labels and gutter mounted with a stable common coordinate
        // system, including while switching files or reflowing an inline view.
        let container = DocumentDropView()
        let navigation = accessories?.top ?? container
        timeline.mount(in: accessories?.bottom ?? container, accessory: accessories != nil)
        timeline.bar.onWillExpand = { [weak self] in self?.keepLastLineVisible() }
        timeline.onDisplay = { [weak self] snapshot, range in
            guard let self, isReady, baseline == .workingTree else { return }
            snapshotID = UUID()
            self.snapshot = snapshot
            selected = 0
            footer?.setComparisonContext(options, baseline: baseline, snapshot: snapshot, dates: timeline.dates)
            renderComparison(preserveViewport: false)
            if let range {
                let responder = view.window?.firstResponder
                _ = revealSource(snapshotID, range: range, earlier: false, comment: false)
                if let slider = responder as? NSSlider { view.window?.makeFirstResponder(slider) }
            }
        }
        for surface in [reader, reviewSurface, header, guidance] {
            let parent = surface === header || surface === guidance ? navigation : container
            surface.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(surface)
            NSLayoutConstraint.activate([
                surface.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                surface.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            ])
        }
        header.topAnchor.constraint(equalTo: navigation.topAnchor).isActive = true
        guidance.topAnchor.constraint(equalTo: header.bottomAnchor).isActive = true
        if accessories != nil {
            guidance.bottomAnchor.constraint(equalTo: navigation.bottomAnchor).isActive = true
        }
        for surface in [reader, reviewSurface] {
            let top = accessories == nil ? guidance.bottomAnchor : container.topAnchor
            let bottom = accessories == nil ? timeline.container.topAnchor : container.bottomAnchor
            surface.topAnchor.constraint(equalTo: top).isActive = true
            surface.bottomAnchor.constraint(equalTo: bottom).isActive = true
        }
        for surface in [previous, comparison, gutter] as [NSView] {
            surface.translatesAutoresizingMaskIntoConstraints = false
            reviewSurface.addSubview(surface)
        }
        // Missing versions still have an empty TextKit document for the
        // connector anchor. Keep the explanation outside the selectable text.
        for (notice, surface) in [(leftAbsent, previous), (rightAbsent, comparison)] {
            notice.translatesAutoresizingMaskIntoConstraints = false
            notice.textColor = .secondaryLabelColor
            notice.alignment = .center
            notice.isHidden = true
            notice.setAccessibilityElement(false)
            reviewSurface.addSubview(notice)
            NSLayoutConstraint.activate([
                notice.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
                notice.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
                notice.widthAnchor.constraint(lessThanOrEqualTo: surface.widthAnchor, constant: -8),
            ])
        }
        for (label, choice, surface) in [
            (leftLabel, leftRendering, previous), (rightLabel, rightRendering, comparison),
        ] {
            DocumentChangesView.configureRendering(
                choice, revision: label.stringValue,
                target: self, action: #selector(changeRevisionRendering(_:)))
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            surface.bottomAnchor.constraint(equalTo: reviewSurface.bottomAnchor).isActive = true
            let parent = accessories == nil ? reviewSurface : header
            for element in [label, choice] as [NSView] {
                element.translatesAutoresizingMaskIntoConstraints = false
                parent.addSubview(element)
            }
            if accessories == nil {
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: ReaderChrome.inset),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: choice.leadingAnchor, constant: -4),
                    label.centerYAnchor.constraint(equalTo: reviewSurface.topAnchor, constant: 18),
                    choice.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
                    choice.centerYAnchor.constraint(equalTo: label.centerYAnchor),
                ])
            }
        }
        if accessories != nil {
            header.installRevisions(leftLabel, leftRendering, rightLabel, rightRendering)
        }
        NSLayoutConstraint.activate([
            previous.leadingAnchor.constraint(equalTo: reviewSurface.leadingAnchor),
            previous.topAnchor.constraint(equalTo: reviewSurface.topAnchor, constant: accessories == nil ? 36 : 0),
            previous.trailingAnchor.constraint(equalTo: gutter.leadingAnchor),
            gutter.centerXAnchor.constraint(equalTo: reviewSurface.centerXAnchor),
            gutter.widthAnchor.constraint(equalToConstant: ComparisonGutter.width),
            gutter.topAnchor.constraint(equalTo: reviewSurface.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: reviewSurface.bottomAnchor),
            comparison.trailingAnchor.constraint(equalTo: reviewSurface.trailingAnchor),
        ])
        splitConstraints = [
            comparison.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            comparison.topAnchor.constraint(equalTo: previous.topAnchor),
        ]
        inlineConstraints = [
            comparison.leadingAnchor.constraint(equalTo: reviewSurface.leadingAnchor),
            comparison.topAnchor.constraint(equalTo: reviewSurface.topAnchor),
        ]
        view = container
        reviewSurface.isHidden = true
        setSplit(false)
    }

    // AppKit grows the bottom safe area without moving the clip origin.
    // Preserve the end only if the reader was already there before expanding.
    private func keepLastLineVisible() {
        let surface = focusedReader
        let scroll = surface.contentView.bounds
        guard ComparisonScrollLink.maximumOffset(surface) > 0,
            scroll.maxY >= surface.textView.frame.height - 1
        else { return }
        let revision = snapshotID
        DispatchQueue.main.async { [weak self, weak surface] in
            guard let self, let surface, self.snapshotID == revision, surface === self.focusedReader,
                let window = surface.window
            else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            var end = ComparisonScrollLink.position(surface, fraction: 1)
            end.x = scroll.minX
            surface.restoreScrollPosition(end)
        }
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        // Follow the mounted panes. A pending comparison may request a
        // split before either revision has loaded its label and controls.
        header.updateLayout(for: view.bounds.width, split: !previous.isHidden)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard footer != nil, automaticLayout, isReady else { return }
        layoutRequest?.cancel()
        let next: DocumentChangesView.DisplayMode = view.bounds.width < 500 ? .inline : .sideBySide
        guard next != displayMode else { return }
        layoutRequest = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, automaticLayout, isReady, displayMode != next,
                canAdaptLayout?() != false
            else { return }
            displayMode = next
            renderComparison(preserveViewport: true)
        }
    }

    var canAdaptLayout: (() -> Bool)?

    private func setSplit(_ split: Bool) {
        NSLayoutConstraint.deactivate(split ? inlineConstraints : splitConstraints)
        NSLayoutConstraint.activate(split ? splitConstraints : inlineConstraints)
        for surface in [previous, gutter, leftLabel, rightLabel, leftRendering, rightRendering]
            as [NSView]
        {
            surface.isHidden = !split
        }
        leftAbsent.isHidden = !split || snapshot?.old != nil
        rightAbsent.isHidden = !split || snapshot?.new != nil
        if !split {
            earlierChanges = []
            gutter.setChanges(earlier: [], current: [])
        }
    }

    func setTextSize(_ size: ReaderTextSize) {
        historyReader?.textSize = size
        scrollLink.withoutLink {
            comparison.textSize = size
            previous.textSize = size
            if isReady && displayMode == .sideBySide {
                for surface in [previous, comparison] {
                    surface.restoreScrollPosition(surface.contentView.bounds.origin)
                }
            }
        }
        gutter.invalidateGeometry()
        if isReady && displayMode == .sideBySide { scrollLink.synchronize(from: focusedReader) }
    }

    func toggle(
        for url: URL, baseline override: GitComparisonBaseline? = nil,
        restore entry: ReaderHistory.Entry? = nil, root: URL? = nil
    ) {
        _ = view
        isActive.toggle()
        header.showControls(isActive, split: !previous.isHidden)
        if isActive {
            refresh(for: url, restore: entry, baseline: override, root: root)
        } else {
            request?.cancel()
            isLoading = false
            pendingDestination = nil
            nextPassage = nil
            reset()
            onChangedFiles?(nil)
            onModeChanged?()
        }
    }

    func updatePendingDestination(_ entry: ReaderHistory.Entry) {
        guard isLoading, entry.url == documentURL else { return }
        pendingDestination = entry
    }

    func refresh(
        for url: URL, restore entry: ReaderHistory.Entry? = nil,
        baseline override: GitComparisonBaseline? = nil, root: URL? = nil
    ) {
        guard isActive else { return }
        request?.cancel()
        let desiredCommit = timeline.readingURL == url ? timeline.readingCommit : nil
        let focus = nextFocus
        nextFocus = nil
        let entryPassage = nextPassage
        nextPassage = nil
        let entering = !isLoading && !isReady
        let changedRoot = root != nil && repositoryRoot != nil && repositoryRoot?.path != root?.path
        if let root { repositoryRoot = root }
        let previousBaseline = baseline
        if changedRoot {
            options = nil
            baseline = .workingTree
        }
        if let override { baseline = override }
        documentURL = url
        pendingDestination = entry
        isLoading = true
        reset()
        changesView.showLoading()
        footer?.setComparisonContext(options, baseline: baseline)
        if changedRoot || previousBaseline != baseline || (entering && baseline != .workingTree) {
            onLoadingFiles?()
        }
        onModeChanged?()
        request = Task { [weak self, git] in
            var loadedOptions = false
            do {
                try Task.checkCancellation()
                let context = try await git.comparisonOptions(for: url, root: root)
                try Task.checkCancellation()
                guard let baseline = self?.apply(context, override: override) else { return }
                loadedOptions = true
                let working = try await git.snapshot(for: url, baseline: baseline, context: context)
                try Task.checkCancellation()
                guard let self else { return }
                var (snapshot, passage): (GitSnapshot, NSRange?) = (working, nil)
                // Local edits are ready immediately. Only clean files and
                // explicit passage requests need history to pick their first diff.
                let withHistory = footer != nil && baseline == .workingTree
                let deferred = focus == nil && desiredCommit == nil && working.old != working.new
                if withHistory && !deferred {
                    (snapshot, passage) = await timeline.load(
                        url, working: working, focus: focus, commit: desiredCommit)
                    try Task.checkCancellation()
                }
                isLoading = false
                self.snapshot = snapshot
                footer?.setComparisonContext(context, baseline: baseline, snapshot: snapshot, dates: timeline.dates)
                let destination = pendingDestination
                pendingDestination = nil
                renderComparison(preserveViewport: false)
                if let entryPassage, destination == nil, isReady, !revisions.isEmpty,
                    MarkdownDraft.matches(snapshot.new, source: entryPassage.source)
                {
                    scrollLink.withoutLink { entryPassage.position.restore(in: self.comparison) }
                    followPassage(comparison, range: comparison.textView.selectedRange())
                } else if let passage {
                    _ = revealSource(snapshotID, range: passage, earlier: false, comment: false)
                } else if let viewport = destination?.viewport {
                    focusedReader.restoreScrollPosition(viewport)
                } else if let fragment = destination?.fragment {
                    focusedReader.scrollToHeading(id: fragment)
                }
                if displayMode == .sideBySide, destination?.viewport != nil || destination?.fragment != nil {
                    scrollLink.synchronize(from: focusedReader)
                }
                onChangedFiles?(ProjectChanges(markdown: working.changes, other: working.otherChanges))
                if withHistory && deferred && !Task.isCancelled && isReady {
                    _ = await timeline.load(url, working: working, focus: nil)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                isLoading = false
                pendingDestination = nil
                if !loadedOptions { options = nil }
                let message: String
                switch error {
                case GitInspectionError.noCommonAncestor: message = "comparison.noCommonAncestor"
                case GitInspectionError.branchUnavailable: message = "comparison.branchUnavailable"
                default: message = "comparison.unavailable"
                }
                changesView.setStatus(localized(message))
                footer?.setComparisonContext(options, baseline: baseline, status: localized(message))
                onChangedFiles?(nil)
                onModeChanged?()
            }
        }
    }

    private func apply(_ context: GitComparisonOptions, override: GitComparisonBaseline?) -> GitComparisonBaseline {
        if let repositoryRoot, repositoryRoot.path != context.root.path, override == nil { baseline = .workingTree }
        repositoryRoot = context.root
        options = context
        footer?.setComparisonContext(context, baseline: baseline)
        return baseline
    }

    private func reset() {
        layoutRequest?.cancel()
        dismissHistory()
        timeline.reset()
        snapshotID = UUID()
        snapshot = nil
        revisions = []
        beforeProperties = nil
        afterProperties = nil
        changeList = []
        earlierChanges = []
        selected = 0
        scrollLink.stop()
        gutter.setChanges(earlier: [], current: [])
        let responder = view.window?.firstResponder
        reviewSurface.isHidden = true
        setSplit(false)
        reader.isHidden = false
        if responder === previous.textView || responder === comparison.textView {
            view.window?.makeFirstResponder(reader.textView)
        }
        updateControls()
    }

    func setRenderMode(_ next: DocumentChangesView.RenderMode) {
        guard isReady, previousMode != next || currentMode != next else { return }
        guard canLeaveRevision?() != false else { return updateControls() }
        previousMode = next
        currentMode = next
        renderComparison(preserveViewport: true)
    }

    @objc private func changeRevisionRendering(_ sender: NSSegmentedControl) {
        guard isReady, displayMode == .sideBySide, sender.isEnabled,
            let mode = DocumentChangesView.RenderMode(rawValue: sender.selectedSegment)
        else { return }
        let isPrevious = sender === leftRendering
        guard mode != (isPrevious ? previousMode : currentMode) else { return }
        guard canLeaveRevision?() != false else {
            sender.selectedSegment = (isPrevious ? previousMode : currentMode).rawValue
            return
        }
        if isPrevious { previousMode = mode } else { currentMode = mode }
        // Hold the opposite page still when its partner reflows. For a short
        // or missing partner preserve progress within the changed page instead.
        let partner = isPrevious ? comparison : previous
        let anchor =
            ComparisonScrollLink.maximumOffset(partner) > 0
            ? partner : (isPrevious ? previous : comparison)
        renderComparison(preserveViewport: true, anchor: anchor)
    }

    func setDisplayMode(_ next: DocumentChangesView.DisplayMode) {
        guard isReady, displayMode != next else { return }
        guard canLeaveRevision?() != false else { return updateControls() }
        automaticLayout = false
        displayMode = next
        renderComparison(preserveViewport: true)
    }

    private func renderComparison(preserveViewport: Bool, anchor: ReaderView? = nil) {
        guard let snapshot else { return }
        let url = snapshot.change.url
        // A presentation change reinstalls both TextKit documents. Preserve
        // each visible revision's own source anchor and selection.
        var positions: [String: PassagePosition] = [:]
        if preserveViewport {
            for context in revisions where !context.reader.isHidden {
                positions[context.side] = .capture(context.reader)
            }
        }
        let priorChange = changeList.indices.contains(selected) ? changeList[selected] : nil
        let responder = view.window?.firstResponder
        let focusInText =
            responder === reader.textView || responder === comparison.textView || responder === previous.textView
        let prior = anchor ?? (!previous.isHidden && snapshot.new == nil ? previous : comparison)
        let fraction = ComparisonScrollLink.fraction(prior)
        let baselineURL = baselineURL(for: snapshot)
        scrollLink.stop()
        do {
            setSplit(displayMode == .sideBySide)
            reader.isHidden = true
            reviewSurface.isHidden = false
            view.layoutSubtreeIfNeeded()
            let before = try markdown(snapshot.old)
            let current = try markdown(snapshot.new)
            if displayMode == .sideBySide {
                // A missing file has no independent representation. Its empty
                // anchor must use the same diff basis as the visible version.
                let leftRaw = (snapshot.old != nil ? previousMode : currentMode) == .raw
                let rightRaw = (snapshot.new != nil ? currentMode : previousMode) == .raw
                leftRendering.isEnabled = snapshot.old != nil
                rightRendering.isEnabled = snapshot.new != nil
                leftRendering.selectedSegment = leftRendering.isEnabled ? previousMode.rawValue : -1
                rightRendering.selectedSegment = rightRendering.isEnabled ? currentMode.rawValue : -1
                (earlierChanges, changeList) = try ReaderView.showComparedPair(
                    before: before, at: baselineURL, in: previous, raw: leftRaw,
                    current: current, at: url, in: comparison, raw: rightRaw)
                beforeProperties = previous.documentProperties
                afterProperties = comparison.documentProperties
                // The empty pane already shows the missing-file notice. Keep
                // its heading short, with the full status available to VoiceOver.
                leftLabel.stringValue = checkpointLabels?.previous ?? localized("changes.before")
                rightLabel.stringValue = checkpointLabels?.current ?? localized("changes.current")
                let missing = " · " + localized("comparison.fileAbsent")
                previous.setAccessibilityLabel(leftLabel.stringValue + (snapshot.old == nil ? missing : ""))
                comparison.setAccessibilityLabel(rightLabel.stringValue + (snapshot.new == nil ? missing : ""))
                leftLabel.toolTip = previousVersionTitle
                rightLabel.toolTip = currentVersionTitle
                leftLabel.setAccessibilityHelp(previousVersionTitle)
                rightLabel.setAccessibilityHelp(currentVersionTitle)
            } else if showsBefore {
                // A deleted file has a complete, unambiguous source in
                // Previous. Preserve its mapping in the single pane instead
                // of inserting an entire deletion into an empty Current file.
                comparison.setAccessibilityLabel(localized("changes.before"))
                changeList = try comparison.showComparedSnapshot(
                    before, at: baselineURL, against: current, otherURL: url, isCurrent: false, raw: renderMode == .raw)
                beforeProperties = comparison.documentProperties
                afterProperties = nil
            } else {
                if renderMode == .raw {
                    comparison.setAccessibilityLabel(DocumentChangesView.RenderMode.raw.title)
                    changeList = try comparison.showRawComparison(current, at: url, comparedWith: before)
                } else {
                    comparison.setAccessibilityLabel(DocumentChangesView.DisplayMode.inline.title)
                    changeList = try comparison.showDocument(
                        current, at: url, comparedWith: before, baselineURL: baselineURL)
                }
                beforeProperties = ReaderDocumentProperties(markdown: before)
                afterProperties = comparison.documentProperties
            }
            registerRevisions(snapshot, before: before, current: current)
            // Resolve the final header height before computing the scroll range.
            if preserveViewport { restoreChangeSelection(priorChange) }
            updateControls()
            if changeCount == 0, snapshot.change.status == .renamed, let oldPath = snapshot.change.oldPath {
                changesView.setStatus(localized("comparison.renamed") + " · " + oldPath + " → " + snapshot.change.path)
            } else if changeCount == 0 {
                if snapshot.old == nil && snapshot.new == nil {
                    changesView.setStatus(localized("comparison.fileNotInBranch"))
                } else if !snapshot.diff.isEmpty || (isCheckpoint && snapshot.old != snapshot.new) {
                    changesView.setStatus(localized("comparison.sourceOnly"))
                } else {
                    let message = baseline == .workingTree ? "comparison.clean" : "comparison.branchClean"
                    changesView.setStatus(reviewControlsString("reviewControls.unchanged"), detail: localized(message))
                }
            }
            if focusInText {
                // Preserve the text focus used by Find when the earlier pane
                // stays on screen. Outline and history still follow Current.
                let keepPrevious =
                    responder === previous.textView && !previous.isHidden && snapshot.old != nil
                view.window?.makeFirstResponder(keepPrevious ? previous.textView : focusedReader.textView)
            }
            view.layoutSubtreeIfNeeded()
            if displayMode == .sideBySide {
                // Establish both complete TextKit geometries before observing
                // scrolling; partial viewport heights otherwise cause the
                // first large scroll gesture to use different estimates.
                previous.restoreScrollPosition(ComparisonScrollLink.position(previous))
                comparison.restoreScrollPosition(ComparisonScrollLink.position(comparison))
                scrollLink.start(earlier: earlierChanges, current: changeList)
                gutter.setChanges(earlier: earlierChanges, current: changeList)
            }
            if preserveViewport {
                let primary = anchor ?? focusedReader
                scrollLink.withoutLink {
                    for context in reviewContexts {
                        positions[context.side]?.restore(in: context.reader)
                    }
                    // A single-pane rendering change holds the unchanged
                    // partner exactly still. Use progress only as a fallback
                    // when the viewport contains no source-backed text.
                    let side = primary === previous || showsBefore ? "previous" : "current"
                    if anchor != nil || positions[side]?.anchor == nil {
                        primary.restoreScrollPosition(ComparisonScrollLink.position(primary, fraction: fraction))
                    }
                }
                if displayMode == .sideBySide { scrollLink.synchronize(from: primary) }
            }
        } catch {
            revisions = []
            // Retain a readable fallback for invalid Markdown/encoding.
            previousMode = .raw
            currentMode = .raw
            displayMode = .inline
            setSplit(false)
            comparison.setAccessibilityLabel(DocumentChangesView.RenderMode.raw.title)
            do {
                _ = try comparison.showSourceDiff(snapshot.diff, at: url)
            } catch {
                reset()
                changesView.showLoading()
                changesView.setStatus(localized("comparison.unavailable"))
                onModeChanged?()
                return
            }
            earlierChanges = []
            changeList = []
            reviewSurface.isHidden = false
            reader.isHidden = true
            if focusInText { view.window?.makeFirstResponder(comparison.textView) }
            updateControls()
            changesView.setStatus(localized("comparison.sourceOnly"))
        }
        onModeChanged?()
        // Docking Assistant changes both TextKit widths. Reveal the change
        // against the final geometry, after the inspector has taken its space.
        if !preserveViewport && changeCount > 0 {
            view.window?.contentView?.layoutSubtreeIfNeeded()
            select(selected, showProperties: false)
        }
    }

    private func baselineURL(for snapshot: GitSnapshot) -> URL {
        snapshot.change.oldPath.map { snapshot.change.root.appendingPathComponent($0) } ?? snapshot.change.url
    }

    private var currentVersionTitle: String {
        if let checkpointLabels { return checkpointLabels.current }
        if isHistorical { return timelineString("revision") + " · " + (snapshot?.currentCommit ?? "") }
        let branch: String
        if case .pair(let source, _) = baseline {
            branch = source.name
        } else {
            branch = options?.source ?? localized("branchPicker.detached")
        }
        return String(
            format: localized(baseline == .workingTree ? "branchPicker.workingCopy" : "branchPicker.source"), branch)
            + (snapshot?.currentCommit.map { " · " + String($0.prefix(8)) } ?? "")
    }

    private var previousVersionTitle: String {
        if let checkpointLabels { return checkpointLabels.previous }
        if isHistorical { return snapshot?.baseCommit ?? timelineString("created") }
        let name: String
        switch baseline {
        case .workingTree: name = localized("comparison.baseline")
        case .pair(_, let target): name = target.name
        case .branch(let ref):
            name = options?.branches.first(where: { $0.ref == ref })?.name ?? ref
        }
        return name + (snapshot?.baseCommit.map { " · " + String($0.prefix(8)) } ?? "")
    }

    private func markdown(_ bytes: Data?) throws -> String {
        guard let bytes else { return "" }
        guard let source = String(data: bytes, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return source
    }

    // Mixed comparisons already show YAML changes on their Markdown side.
    private var includePropertiesChange: Bool {
        renderMode == .rendered && !hasMixedRendering && hasPropertyChanges
    }
    private var changeCount: Int { changeList.count + (includePropertiesChange ? 1 : 0) }

    /// Rendered edits can group several source lines, and the Properties
    /// entry moves from the end of the list to the start in Markdown.
    private func restoreChangeSelection(_ prior: ReaderChange?) {
        func isProperty(_ change: ReaderChange) -> Bool {
            let properties = change.kind == .removed ? beforeProperties : afterProperties
            guard let line = change.sourceLine, let properties else { return false }
            return line <= properties.sourceLineCount
        }
        guard let prior else {
            // A selected Properties row has no corresponding text range.
            if includePropertiesChange {
                selected = changeList.count
            } else {
                selected = changeList.firstIndex(where: isProperty) ?? 0
            }
            return
        }
        if includePropertiesChange, isProperty(prior) {
            selected = changeList.count
            return
        }
        func score(_ index: Int) -> (Int, Int, Int) {
            let next = changeList[index]
            let distance: Int
            if let a = prior.sourceLine, let b = next.sourceLine {
                distance = abs(a - b)
            } else {
                distance = .max
            }
            let titleMatches = prior.kind == next.kind && prior.title == next.title
            return (distance, titleMatches ? 0 : 1, abs(index - selected))
        }
        selected = changeList.indices.min { score($0) < score($1) } ?? 0
    }

    private func updateControls() {
        gutter.selectedIndex = displayMode == .sideBySide && changeList.indices.contains(selected) ? selected : nil
        var titles = changeList.map { change in
            let key: String
            switch change.kind {
            case .added: key = "comparison.added"
            case .removed: key = "comparison.removed"
            case .modified: key = "comparison.modified"
            }
            return localized(key) + " · " + change.title
        }
        if includePropertiesChange { titles.append(localized("comparison.propertiesChanged")) }
        #if !APP_STORE
            changesView.onCheckTogether = parallelContext == nil ? nil : { [weak self] in self?.checkTogether() }
        #endif
        changesView.update(
            renderMode: renderMode, displayMode: displayMode,
            current: titles.isEmpty ? nil : selected, changes: titles)
        header.updateLayout(for: view.bounds.width, split: !previous.isHidden)
    }

    private func select(_ index: Int, showProperties: Bool = true) {
        guard (0..<changeCount).contains(index) else { return }
        selected = index
        if index < changeList.count {
            scrollLink.withoutLink {
                comparison.revealRange(changeList[index].range)
                if displayMode == .sideBySide, earlierChanges.indices.contains(index) {
                    previous.revealRange(earlierChanges[index].range)
                    // Align the change boundary in each pane even when its size differs.
                    for (surface, range) in [
                        (previous, earlierChanges[index].range), (comparison, changeList[index].range),
                    ] {
                        if let y = surface.verticalPosition(for: range) {
                            surface.restoreScrollPosition(CGPoint(x: 0, y: max(0, y - 16) - surface.contentInsets.top))
                        }
                    }
                }
            }
        } else if showProperties {
            onShowProperties?()
        }
        updateControls()
    }
}

/// The comparison bar shares the breadcrumb's row when the reading pane is
/// wide enough. Narrow windows retain a complete clickable path on its own row.
@MainActor
private final class ReviewHeader: NSView {
    private let path: NSView?
    private let controls: NSView
    private enum Layout: Equatable {
        case reading
        case shared(CGFloat)
        case stacked
        case accessory(Bool, Bool)
    }
    private var revisions: [NSView] = []
    private var layoutMode: Layout?
    private var modeConstraints: [NSLayoutConstraint] = []

    init(path: NSView?, controls content: NSView) {
        self.path = path
        controls = ReaderChrome.glass(around: content, radius: 16)
        super.init(frame: .zero)
        controls.translatesAutoresizingMaskIntoConstraints = false
        if let path {
            path.translatesAutoresizingMaskIntoConstraints = false
            addSubview(path)
            path.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            path.topAnchor.constraint(equalTo: topAnchor).isActive = true
        }
        guard path != nil else {
            showControls(false)
            return
        }
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
        ])
        showControls(false)
    }

    required init?(coder: NSCoder) { nil }

    func installRevisions(
        _ left: NSTextField, _ first: NSSegmentedControl, _ right: NSTextField, _ second: NSSegmentedControl
    ) {
        // A split accessory sits over two different scroll views. The
        // system's window edge alone can leave lines sharp between groups.
        // Fade the in-window material to clear before the first visible line.
        let fade = NSVisualEffectView()
        fade.material = .contentBackground
        fade.blendingMode = .withinWindow
        fade.state = .active
        fade.maskImage = NSImage(size: NSSize(width: 2, height: 44), flipped: false) { rect in
            NSGradient(colors: [.clear, .black.withAlphaComponent(0.7), .black])?.draw(in: rect, angle: 90)
            return true
        }
        fade.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fade, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            fade.leadingAnchor.constraint(equalTo: leadingAnchor),
            fade.trailingAnchor.constraint(equalTo: trailingAnchor),
            fade.topAnchor.constraint(equalTo: topAnchor),
            fade.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for (label, choice) in [(left, first), (right, second)] {
            let width = 12 + 6 + 2 * ReaderChrome.actionSize + 5 + ceil(label.intrinsicContentSize.width)
            let group = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 32))
            label.textColor = .labelColor
            group.addSubview(label)
            group.addSubview(choice)
            let surface = ReaderChrome.glass(around: group, radius: 16)
            surface.translatesAutoresizingMaskIntoConstraints = false
            surface.isHidden = true
            addSubview(surface)
            revisions.append(surface)
            // AppKit can measure the segmented control as zero while the
            // accessory is hidden. Reserve both hit targets before showing it.
            let preferredWidth = surface.widthAnchor.constraint(equalToConstant: width)
            preferredWidth.priority = .init(999)
            NSLayoutConstraint.activate([
                preferredWidth,
                choice.widthAnchor.constraint(equalToConstant: 2 * ReaderChrome.actionSize),
                surface.heightAnchor.constraint(equalToConstant: 32),
                label.leadingAnchor.constraint(equalTo: group.leadingAnchor, constant: 12),
                label.centerYAnchor.constraint(equalTo: group.centerYAnchor),
                choice.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
                choice.centerYAnchor.constraint(equalTo: group.centerYAnchor),
                choice.trailingAnchor.constraint(equalTo: group.trailingAnchor, constant: -5),
            ])
        }
        NSLayoutConstraint.activate([
            revisions[0].leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            revisions[1].trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            revisions[0].centerYAnchor.constraint(equalTo: revisions[1].centerYAnchor),
            revisions[0].trailingAnchor.constraint(lessThanOrEqualTo: revisions[1].leadingAnchor, constant: -6),
        ])
    }

    func showControls(_ show: Bool, split: Bool = false) {
        // Unmount the glass and its content together. Inactive controls
        // must never draw, accept keys or reserve a row in Read or Edit.
        if show && controls.superview == nil {
            addSubview(controls)
            if path != nil { controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8).isActive = true }
        } else if !show {
            controls.removeFromSuperview()
        }
        updateLayout(for: bounds.width, split: split)
    }

    func updateLayout(for width: CGFloat, split: Bool) {
        // The split layout moves a segmented control to each pane. Return
        // that space to the breadcrumb before wrapping onto a second row.
        let controlsWidth: CGFloat = split ? 228 : 304
        let share = path != nil && width >= 304 + controlsWidth
        let mode: Layout
        if controls.superview == nil {
            mode = .reading
        } else if !revisions.isEmpty {
            mode = .accessory(split, split && width < 548)
        } else {
            mode = share ? .shared(controlsWidth) : .stacked
        }
        guard layoutMode != mode else { return }
        layoutMode = mode
        for revision in revisions { revision.isHidden = !split || controls.superview == nil }
        NSLayoutConstraint.deactivate(modeConstraints)
        let pathBottom = path?.bottomAnchor ?? topAnchor
        if case .accessory(let paired, let wrap) = mode {
            modeConstraints = [
                heightAnchor.constraint(equalToConstant: wrap ? 76 : 44),
                controls.centerXAnchor.constraint(equalTo: centerXAnchor),
                controls.centerYAnchor.constraint(equalTo: topAnchor, constant: 22),
                controls.heightAnchor.constraint(equalToConstant: 32),
                controls.widthAnchor.constraint(equalToConstant: controlsWidth),
                revisions[0].centerYAnchor.constraint(equalTo: bottomAnchor, constant: wrap ? -18 : -22),
            ]
            if paired && !wrap {
                modeConstraints += [
                    revisions[0].trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -6),
                    revisions[1].leadingAnchor.constraint(greaterThanOrEqualTo: controls.trailingAnchor, constant: 6),
                ]
            }
        } else if case .shared(let width) = mode, let path {
            modeConstraints = [
                path.trailingAnchor.constraint(equalTo: controls.leadingAnchor),
                controls.widthAnchor.constraint(equalToConstant: width),
                controls.centerYAnchor.constraint(equalTo: centerYAnchor),
                controls.heightAnchor.constraint(equalToConstant: 32),
                bottomAnchor.constraint(equalTo: pathBottom),
            ]
        } else if mode == .reading {
            modeConstraints = [bottomAnchor.constraint(equalTo: pathBottom)]
            if let path { modeConstraints.append(path.trailingAnchor.constraint(equalTo: trailingAnchor)) }
        } else {
            modeConstraints = [
                controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                controls.topAnchor.constraint(equalTo: pathBottom),
                controls.heightAnchor.constraint(equalToConstant: 32),
                bottomAnchor.constraint(equalTo: controls.bottomAnchor, constant: 4),
            ]
            if let path { modeConstraints.append(path.trailingAnchor.constraint(equalTo: trailingAnchor)) }
        }
        NSLayoutConstraint.activate(modeConstraints)
    }
}
