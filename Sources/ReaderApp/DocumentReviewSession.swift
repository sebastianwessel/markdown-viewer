import AppKit
import ReaderRendering

/// Keeps the two independent presentation choices and review snapshots apart
/// from the ordinary reading view, including its selection and position.
@MainActor
final class DocumentReviewSession: NSViewController {
    private let reader: ReaderView
    private let headerView: NSView?
    private var accessories: (top: NSView, bottom: NSView)?

    /// Keep timeline and comparison controls out of the report's hit and
    /// accessibility regions without resetting the current revision.
    func coverForReview(_ covered: Bool) {
        accessories?.top.isHidden = covered
        accessories?.bottom.isHidden = covered
        reader.setAccessibilityHidden(covered)
        reviewSurface.setAccessibilityHidden(covered)
    }

    func installAccessories(on pane: NSSplitViewItem, fileBar: DocumentFileBar) {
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
        header.installFileBar(fileBar)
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
    private lazy var header = ComparisonHeader(path: headerView, controls: changesView.view)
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
    // A clean file shows its last commit. This remains the checkout it came from.
    private var working: GitSnapshot?
    private var snapshotID = UUID() {
        didSet { deferredRefresh = nil }
    }
    private var deferredRefresh: (@MainActor () -> Bool)?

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
    func passage(_ id: UUID, source: NSRange, earlier: Bool, citation: Bool = false) -> (ReaderView, NSRange)? {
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
    private var navigation = ComparisonChanges()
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
    var fitsSplit: Bool {
        // The connector gutter isn't reading space. Keep the existing
        // two-column measure for the pages, scaling up for larger type.
        let scale = CGFloat(reader.textSize.rawValue) / CGFloat(ReaderTextSize.standard.rawValue)
        return view.bounds.width - ComparisonGutter.width >= 500 * max(1, scale)
    }
    var requestsSplit: Bool { isReady && !automaticLayout && displayMode == .sideBySide }
    private var layoutRequest: Task<Void, Never>?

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

    func installExploreActions(owner: ReaderWindow) {
        comparison.selectionConflict = { [weak owner, weak comparison] in
            guard let owner, let comparison else { return nil }
            return owner.mergeConflictAction(in: comparison)
        }
        for surface in [previous, comparison] {
            surface.selectionRelated = { [weak owner, weak self, weak surface] in
                guard let self, let surface, let owner, owner.canExploreSelection,
                    let input = self.summaryInput,
                    let pane = self.reviewContexts.first(where: { $0.reader === surface }),
                    let bytes = pane.side == "previous" ? input.snapshot.old : input.snapshot.new,
                    bytes.count <= 512 * 1024, let selection = pane.selection,
                    surface.sourceRange(for: selection) != nil
                else { return nil }
                let revision = input.id
                let root = owner.exploreRoot
                surface.selectionRelatedHelp = owner.relatedPassages.selectionHelp
                return (
                    passageString("related"),
                    { [weak owner, weak self, weak surface] in
                        guard let owner, let self, let surface, self.summaryInput?.id == revision,
                            owner.exploreRoot == root,
                            self.reviewContexts.contains(where: { $0.reader === surface && $0.selection == selection }),
                            owner.window?.makeFirstResponder(surface.textView) == true
                        else { return }
                        owner.relatedPassages.show(explainSelection: true)
                    }
                )
            }
        }
    }

    func restoreExplorePassage(_ id: UUID, position: PassagePosition, earlier: Bool) -> Bool {
        guard let source = position.selection,
            let (surface, range) = passage(id, source: source, earlier: earlier, citation: true),
            surface.window?.makeFirstResponder(surface.textView) == true
        else { return false }
        position.restore(in: surface)
        if surface.selectedPassageRange != range {
            surface.textView.setSelectedRange(range)
            surface.revealRange(range)
        }
        followPassage(surface, range: range)
        return true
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
        let changes = surface === previous ? navigation.earlier : navigation.current
        if let index = changes.firstIndex(where: { NSIntersectionRange($0.range, range).length > 0 }),
            index != navigation.selected, navigation.current.indices.contains(index)
        {
            navigation.selected = index
            updateSelectedChange()
        }
        if displayMode == .sideBySide { scrollLink.synchronize(from: surface) }
    }

    // Only offer the one-click action for a continuous, verifiable passage.
    // A replacement targets Current. A removal belongs exclusively to Previous.
    func commentTarget(at index: Int) -> (reader: ReaderView, range: NSRange)? {
        guard isReady, !isCheckpoint, navigation.current.indices.contains(index) else { return nil }
        let removed = navigation.current[index].kind == .removed
        if removed && displayMode == .inline && !showsBefore { return nil }
        let useLeft = removed && displayMode == .sideBySide
        let changes = useLeft ? navigation.earlier : navigation.current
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
        let index = index ?? navigation.selected
        guard canStartComment?() == true, commentTarget(at: index) != nil else { return nil }
        return reviewControlsString(
            navigation.current[index].kind == .removed
                ? "reviewControls.commentPrevious" : "reviewControls.commentCurrent")
    }

    func commentOnChange(at index: Int? = nil) {
        let index = index ?? navigation.selected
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
        labels: (previous: String, current: String)? = nil, rendering: DocumentChangesView.RenderMode? = .raw,
        layout: DocumentChangesView.DisplayMode? = nil
    ) {
        _ = view
        if let layout { displayMode = layout }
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
        navigation.selected = 0
        header.showControls(true, split: !previous.isHidden)
        renderComparison(preserveViewport: false)
        if !excerpt.isEmpty {
            let location = (comparison.textView.string as NSString).range(of: excerpt, options: .literal)
            if location.location != NSNotFound { comparison.revealRange(location) }
        }
    }

    var displayedProperties: ReaderDocumentProperties? {
        isActive && snapshot != nil ? navigation.afterProperties : focusedReader.documentProperties
    }
    var propertyBaseline: ReaderDocumentProperties? { isActive ? navigation.beforeProperties : nil }
    var hasPropertyChanges: Bool {
        isActive && snapshot != nil && navigation.hasPropertyChanges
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
        if reader.propertiesButton != nil {
            surface.enablePropertiesHeader(title: localized("Document properties"))
        } else {
            surface.showsInlineDocumentProperties = reader.showsInlineDocumentProperties
        }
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

    var visibleReaders: [ReaderView] {
        if historyReader == nil, isReady, displayMode == .sideBySide { return [previous, comparison] }
        return [focusedReader]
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

    var isViewingBaseline: Bool {
        guard displayMode == .sideBySide, let window = view.window else { return false }
        return window.firstResponder === previous.textView
            || (window as? ReaderHostWindow)?.lastFocusedReader === previous
    }

    func restoreCurrentPassage(_ position: PassagePosition) {
        scrollLink.withoutLink { position.restore(in: comparison) }
        followPassage(comparison, range: comparison.textView.selectedRange())
    }

    func capturePassage(source: String) -> PassagePosition? {
        guard isReady, !revisions.isEmpty, let snapshot,
            MarkdownDraft.matches(snapshot.new, source: source)
        else { return nil }
        // Current already follows Previous's scroll through the change landmarks.
        // The active selection, however, may belong to a different revision.
        var position = PassagePosition.capture(comparison)
        if isViewingBaseline, let old = snapshot.old, let before = String(data: old, encoding: .utf8) {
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
    deinit {
        request?.cancel()
        layoutRequest?.cancel()
    }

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
        changesView.onNext = { [weak self] in if let self { select(navigation.selected + 1) } }
        changesView.onPrevious = { [weak self] in if let self { select(navigation.selected - 1) } }
        changesView.onSelectChange = { [weak self] in self?.select($0) }
        gutter.onSelect = { [weak self] in self?.select($0) }
        gutter.commentTitle = { [weak self] index in self?.commentTitle(at: index) }
        gutter.onComment = { [weak self] index in self?.commentOnChange(at: index) }
        addChild(changesView)

        // A hidden arranged subview can be detached by NSStackView. Keep the
        // readers, labels and gutter mounted with a stable common coordinate
        // system, including while switching files or reflowing an inline view.
        let container = DocumentDropView()
        let headerContainer = accessories?.top ?? container
        timeline.mount(in: accessories?.bottom ?? container, accessory: accessories != nil)
        timeline.bar.onWillExpand = { [weak self] in self?.keepLastLineVisible() }
        timeline.onDisplay = { [weak self] snapshot, range, refreshedWorking in
            guard let self, isReady, baseline == .workingTree else { return }
            if let refreshedWorking { working = refreshedWorking }
            snapshotID = UUID()
            self.snapshot = snapshot
            navigation.selected = 0
            footer?.setComparisonContext(options, baseline: baseline, snapshot: snapshot, dates: timeline.dates)
            renderComparison(preserveViewport: false)
            if let range {
                let responder = view.window?.firstResponder
                _ = revealSource(snapshotID, range: range, earlier: false, comment: false)
                if let slider = responder as? NSSlider { view.window?.makeFirstResponder(slider) }
            }
            if let refreshedWorking {
                onChangedFiles?(
                    ProjectChanges(markdown: refreshedWorking.changes, other: refreshedWorking.otherChanges))
            }
        }
        for surface in [reader, reviewSurface, header, guidance] {
            let parent = surface === header || surface === guidance ? headerContainer : container
            surface.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(surface)
            NSLayoutConstraint.activate([
                surface.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                surface.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            ])
        }
        header.topAnchor.constraint(equalTo: headerContainer.topAnchor).isActive = true
        guidance.topAnchor.constraint(equalTo: header.bottomAnchor).isActive = true
        if accessories != nil {
            guidance.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor).isActive = true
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
            for element in [label, choice] as [NSView] {
                element.translatesAutoresizingMaskIntoConstraints = false
            }
            if headerView != nil {
                reviewSurface.addSubview(label)
                reviewSurface.addSubview(choice)
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: ReaderChrome.inset),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: choice.leadingAnchor, constant: -4),
                    label.centerYAnchor.constraint(equalTo: reviewSurface.topAnchor, constant: 18),
                    choice.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
                    choice.centerYAnchor.constraint(equalTo: label.centerYAnchor),
                ])
            }
        }
        // A draft or checkpoint uses the same revision controls as the
        // main window, even without a split-view accessory to host them.
        if headerView == nil {
            header.installRevisions(leftLabel, leftRendering, rightLabel, rightRendering)
        }
        NSLayoutConstraint.activate([
            previous.leadingAnchor.constraint(equalTo: reviewSurface.leadingAnchor),
            previous.topAnchor.constraint(equalTo: reviewSurface.topAnchor, constant: headerView == nil ? 0 : 36),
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
        let next: DocumentChangesView.DisplayMode = fitsSplit ? .sideBySide : .inline
        guard next != displayMode else {
            cancelLayoutRequest()
            return
        }
        // There are only two layouts. As long as we stay across the same
        // boundary, subsequent layout passes need no new task or delay.
        guard layoutRequest == nil else { return }
        layoutRequest = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            layoutRequest = nil
            guard automaticLayout, isReady, displayMode != next, canAdaptLayout?() != false else { return }
            displayMode = next
            renderComparison(preserveViewport: true)
        }
    }

    private func cancelLayoutRequest() {
        layoutRequest?.cancel()
        layoutRequest = nil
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
            previous.unloadDocument()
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
        if isActive {
            stop()
            onChangedFiles?(nil)
            onModeChanged?()
        } else {
            isActive = true
            header.showControls(true, split: !previous.isHidden)
            refresh(for: url, restore: entry, baseline: override, root: root)
        }
    }

    /// Window teardown must also stop Git and deferred history discovery.
    /// Unlike returning to Read it must not start another status scan.
    func stop() {
        guard isActive else { return stopReadingHistory() }
        isActive = false
        request?.cancel()
        request = nil
        isLoading = false
        pendingDestination = nil
        nextPassage = nil
        nextFocus = nil
        header.showControls(false)
        reset()
        changesView.clear()
    }

    func updatePendingDestination(_ entry: ReaderHistory.Entry) {
        guard isLoading, entry.url == documentURL else { return }
        pendingDestination = entry
    }

    /// Follow a commit or save from another app without disturbing an unchanged
    /// comparison, a request in progress or an older version chosen on purpose.
    /// `allowed` is asked again after Git answers. A question or a comment can
    /// start in between, and a refresh would end it.
    func refreshIfSourceChanged(allowed: @escaping @MainActor () -> Bool) {
        guard isReady, !isLoading, !isCheckpoint, !timeline.selectingRevision, baseline == .workingTree,
            let documentURL, let snapshot,
            let working,
            !isHistorical || timeline.showsLatestLocalVersion(snapshot)
        else { return }
        deferredRefresh = nil
        guard allowed() else {
            deferredRefresh = allowed
            return
        }
        let id = snapshotID
        let branch = options?.source.map { "refs/heads/" + $0 }
        Task { [weak self, git] in
            let changed = await Task.detached(priority: .utility) {
                guard let source = try? git.timelineSource(documentURL) else { return false }
                return source.head != working.baseCommit || source.branch != branch || source.data != working.new
            }.value
            guard changed, let self, isReady, !isLoading, snapshotID == id, !timeline.selectingRevision,
                self.documentURL == documentURL
            else { return }
            guard allowed() else {
                deferredRefresh = allowed
                return
            }
            refresh(for: documentURL, root: repositoryRoot, automatic: allowed)
        }
    }

    func resumeDeferredRefresh() {
        guard let deferredRefresh, deferredRefresh() else { return }
        refreshIfSourceChanged(allowed: deferredRefresh)
    }

    /// Check again at the point where a background result would replace the
    /// visible revision. A user-selected revision always supersedes the request.
    private func mayInstall(_ revision: UUID?, automatic: (@MainActor () -> Bool)?) -> Bool {
        guard let revision else { return true }
        if revision == snapshotID && !timeline.selectingRevision {
            if let automatic {
                if automatic() { return true }
                deferredRefresh = automatic
            } else if !isHistorical && canLeaveRevision?() != false {
                return true
            }
        }
        isLoading = false
        pendingDestination = nil
        if let snapshot { showStatus(snapshot) }
        return false
    }

    func refresh(
        for url: URL, restore entry: ReaderHistory.Entry? = nil,
        baseline override: GitComparisonBaseline? = nil, root: URL? = nil,
        automatic: (@MainActor () -> Bool)? = nil
    ) {
        guard isActive else { return }
        deferredRefresh = nil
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
        // Leave the same comparison mounted until its new contents are known.
        let mounted =
            automatic != nil
                || (isReady && !revisions.isEmpty && !isHistorical && !isCheckpoint && documentURL == url
                    && !changedRoot && previousBaseline == baseline && focus == nil && desiredCommit == nil
                    && entryPassage == nil)
            ? snapshot : nil
        let revision = mounted == nil ? nil : snapshotID
        let viewport = focusedReader.contentView.bounds.origin
        documentURL = url
        pendingDestination = entry
        isLoading = true
        if mounted != nil {
            changesView.setStatus(localized("comparison.loading"))
        } else {
            reset()
            changesView.showLoading()
            footer?.setComparisonContext(options, baseline: baseline)
        }
        if changedRoot || previousBaseline != baseline || (entering && baseline != .workingTree) {
            onLoadingFiles?()
        }
        if mounted == nil { onModeChanged?() }
        request = Task { [weak self, git] in
            var loadedOptions = false
            do {
                try Task.checkCancellation()
                let context = try await git.comparisonOptions(for: url, root: root)
                try Task.checkCancellation()
                let branch = self?.options?.source
                let baseline: GitComparisonBaseline
                if automatic != nil {
                    baseline = .workingTree
                } else {
                    guard let applied = self?.apply(context, override: override, updatingFooter: mounted == nil)
                    else { return }
                    baseline = applied
                }
                loadedOptions = true
                let working = try await git.snapshot(for: url, baseline: baseline, context: context)
                try Task.checkCancellation()
                guard let self else { return }
                // Local edits are ready immediately. Only clean files and
                // explicit passage requests need history to pick their first diff.
                let withHistory = footer != nil && baseline == .workingTree
                let deferred = focus == nil && desiredCommit == nil && working.old != working.new
                let files = ProjectChanges(markdown: working.changes, other: working.otherChanges)
                if let mounted, mounted.showsSameContents(as: working) {
                    guard mayInstall(revision, automatic: automatic) else { return }
                    isLoading = false
                    let destination = pendingDestination
                    pendingDestination = nil
                    if !isHistorical {
                        options = context
                        self.working = working
                        self.snapshot = working
                        footer?.setComparisonContext(
                            context, baseline: baseline, snapshot: working, dates: timeline.dates)
                        follow(destination, from: viewport)
                    }
                    if let snapshot = self.snapshot { showStatus(snapshot) }
                    onChangedFiles?(files)
                    if withHistory, !isHistorical, timeline.count == 0 || branch != context.source {
                        await loadHistoryIfCurrent(url, working: working)
                    }
                    return
                }
                let needsHistory = withHistory && !deferred
                let history =
                    needsHistory
                    ? await timeline.prepare(url, working: working, focus: focus, commit: desiredCommit) : nil
                try Task.checkCancellation()
                guard mayInstall(revision, automatic: automatic) else { return }
                if automatic != nil {
                    repositoryRoot = context.root
                    options = context
                }
                if mounted != nil { timeline.reset() }
                if needsHistory { timeline.install(history, focus: focus, commit: desiredCommit) }
                let snapshot = history?.snapshot ?? working
                isLoading = false
                if mounted != nil { snapshotID = UUID() }
                self.working = working
                self.snapshot = snapshot
                footer?.setComparisonContext(context, baseline: baseline, snapshot: snapshot, dates: timeline.dates)
                let destination = pendingDestination
                pendingDestination = nil
                renderComparison(preserveViewport: mounted != nil, replacing: mounted)
                if mounted != nil {
                    follow(destination, from: viewport)
                } else if let entryPassage, destination == nil, isReady, !revisions.isEmpty,
                    MarkdownDraft.matches(snapshot.new, source: entryPassage.source)
                {
                    restoreCurrentPassage(entryPassage.position)
                } else if let passage = history?.range {
                    _ = revealSource(snapshotID, range: passage, earlier: false, comment: false)
                } else if let viewport = destination?.viewport {
                    focusedReader.restoreScrollPosition(viewport)
                } else if let fragment = destination?.fragment {
                    focusedReader.scrollToHeading(id: fragment)
                }
                if mounted == nil, displayMode == .sideBySide,
                    destination?.viewport != nil || destination?.fragment != nil
                {
                    scrollLink.synchronize(from: focusedReader)
                }
                onChangedFiles?(files)
                if withHistory && deferred && !Task.isCancelled && isReady {
                    await loadHistoryIfCurrent(url, working: working)
                }
            } catch {
                guard !Task.isCancelled, let self, mayInstall(revision, automatic: automatic) else { return }
                isLoading = false
                pendingDestination = nil
                if mounted != nil {
                    reset()
                    changesView.clear()
                }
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

    private func loadHistoryIfCurrent(_ url: URL, working: GitSnapshot) async {
        let revision = snapshotID
        let prepared = await timeline.prepare(url, working: working, focus: nil)
        guard !Task.isCancelled, revision == snapshotID, !timeline.selectingRevision, let prepared else { return }
        timeline.install(prepared)
    }

    /// A reload carries the position it started from. Only follow a different
    /// destination, so scrolling during the refresh is not undone.
    private func follow(_ destination: ReaderHistory.Entry?, from start: CGPoint) {
        if let viewport = destination?.viewport {
            guard viewport != start else { return }
            focusedReader.restoreScrollPosition(viewport)
        } else if let fragment = destination?.fragment {
            focusedReader.scrollToHeading(id: fragment)
        } else {
            return
        }
        if displayMode == .sideBySide { scrollLink.synchronize(from: focusedReader) }
    }

    private func apply(
        _ context: GitComparisonOptions, override: GitComparisonBaseline?, updatingFooter: Bool
    ) -> GitComparisonBaseline {
        if let repositoryRoot, repositoryRoot.path != context.root.path, override == nil { baseline = .workingTree }
        repositoryRoot = context.root
        options = context
        if updatingFooter { footer?.setComparisonContext(context, baseline: baseline) }
        return baseline
    }

    private func reset() {
        cancelLayoutRequest()
        dismissHistory()
        timeline.reset()
        snapshotID = UUID()
        snapshot = nil
        working = nil
        revisions = []
        navigation = ComparisonChanges()
        scrollLink.stop()
        let responder = view.window?.firstResponder
        reviewSurface.isHidden = true
        setSplit(false)
        comparison.unloadDocument()
        reader.isHidden = false
        if responder === previous.textView || responder === comparison.textView {
            view.window?.makeFirstResponder(reader.textView)
        }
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
        cancelLayoutRequest()
        automaticLayout = false
        displayMode = next
        renderComparison(preserveViewport: true)
    }

    private func renderComparison(
        preserveViewport: Bool, anchor: ReaderView? = nil, replacing replaced: GitSnapshot? = nil
    ) {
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
        if let replaced {
            for (side, before, after) in [
                ("previous", replaced.old, snapshot.old), ("current", replaced.new, snapshot.new),
            ] where before != after {
                let before = String(decoding: before ?? Data(), as: UTF8.self)
                let after = String(decoding: after ?? Data(), as: UTF8.self)
                positions[side] = positions[side]?.map { Self.currentRange($0, from: before, to: after) }
            }
        }
        let responder = view.window?.firstResponder
        let focusInText =
            responder === reader.textView || responder === comparison.textView || responder === previous.textView
        let prior = anchor ?? (!previous.isHidden && snapshot.new == nil ? previous : comparison)
        let fraction = ComparisonScrollLink.fraction(prior)
        let baselineURL = baselineURL(for: snapshot)
        let restoringSplit = previous.isHidden && displayMode == .sideBySide
        scrollLink.stop()
        do {
            setSplit(displayMode == .sideBySide)
            reader.isHidden = true
            reviewSurface.isHidden = false
            view.layoutSubtreeIfNeeded()
            let before = try markdown(snapshot.old)
            var next = ComparisonChanges()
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
                (next.earlier, next.current) = try ReaderView.showComparedPair(
                    before: before, at: baselineURL, in: previous, raw: leftRaw,
                    current: current, at: url, in: comparison, raw: rightRaw)
                next.beforeProperties = previous.documentProperties
                next.afterProperties = comparison.documentProperties
                // The empty pane already shows the missing-file notice. Keep
                // its heading short, with the full status available to VoiceOver.
                leftLabel.stringValue = checkpointLabels?.previous ?? localized("changes.before")
                rightLabel.stringValue = checkpointLabels?.current ?? localized("changes.current")
                header.updateRevisionSizes()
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
                next.current = try comparison.showComparedSnapshot(
                    before, at: baselineURL, against: current, otherURL: url, isCurrent: false, raw: renderMode == .raw)
                next.beforeProperties = comparison.documentProperties
                next.afterProperties = nil
            } else {
                if renderMode == .raw {
                    comparison.setAccessibilityLabel(DocumentChangesView.RenderMode.raw.title)
                    next.current = try comparison.showRawComparison(current, at: url, comparedWith: before)
                } else {
                    comparison.setAccessibilityLabel(DocumentChangesView.DisplayMode.inline.title)
                    next.current = try comparison.showDocument(
                        current, at: url, comparedWith: before, baselineURL: baselineURL)
                }
                next.beforeProperties = ReaderDocumentProperties(markdown: before)
                next.afterProperties = comparison.documentProperties
            }
            let prior = navigation
            navigation = next
            registerRevisions(snapshot, before: before, current: current)
            // Resolve the final header height before computing the scroll range.
            if preserveViewport {
                let includeProperties = includePropertiesChange
                navigation.restoreSelection(from: prior, includePropertiesChange: includeProperties)
            }
            updateControls()
            showStatus(snapshot)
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
                if restoringSplit {
                    // Inline unloads Previous. TextKit can retain the first
                    // estimated height until its viewport is laid out again.
                    previous.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
                }
                scrollLink.start(earlier: navigation.earlier, current: navigation.current)
                gutter.setChanges(earlier: navigation.earlier, current: navigation.current)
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
                changesView.clear(message: localized("comparison.unavailable"))
                onModeChanged?()
                return
            }
            navigation = ComparisonChanges()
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
            select(navigation.selected, showProperties: false)
        }
    }

    private func showStatus(_ snapshot: GitSnapshot) {
        if changeCount > 0 {
            changesView.select(navigation.selected)
        } else if snapshot.change.status == .renamed, let oldPath = snapshot.change.oldPath {
            changesView.setStatus(localized("comparison.renamed") + " · " + oldPath + " → " + snapshot.change.path)
        } else if snapshot.old == nil && snapshot.new == nil {
            changesView.setStatus(localized("comparison.fileNotInBranch"))
        } else if !snapshot.diff.isEmpty || (isCheckpoint && snapshot.old != snapshot.new) {
            changesView.setStatus(localized("comparison.sourceOnly"))
        } else {
            let message = baseline == .workingTree ? "comparison.clean" : "comparison.branchClean"
            changesView.setStatus(reviewControlsString("reviewControls.unchanged"), detail: localized(message))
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
    private var changeCount: Int { navigation.current.count + (includePropertiesChange ? 1 : 0) }

    private var selectedRibbon: Int? {
        displayMode == .sideBySide && navigation.current.indices.contains(navigation.selected)
            ? navigation.selected : nil
    }

    private func updateSelectedChange() {
        gutter.selectedIndex = selectedRibbon
        changesView.select(navigation.selected)
    }

    private func updateControls() {
        gutter.selectedIndex = selectedRibbon
        let titles = navigation.titles(includePropertiesChange: includePropertiesChange)
        changesView.onCheckTogether = parallelContext == nil ? nil : { [weak self] in self?.checkTogether() }
        changesView.update(
            renderMode: renderMode, displayMode: displayMode,
            current: titles.isEmpty ? nil : navigation.selected, changes: titles)
        header.updateLayout(for: view.bounds.width, split: !previous.isHidden)
    }

    private func select(_ index: Int, showProperties: Bool = true) {
        guard (0..<changeCount).contains(index) else { return }
        navigation.selected = index
        if index < navigation.current.count {
            scrollLink.withoutLink {
                comparison.revealRange(navigation.current[index].range)
                if displayMode == .sideBySide, navigation.earlier.indices.contains(index) {
                    previous.revealRange(navigation.earlier[index].range)
                    let panes = [
                        ChangePosition(in: previous, range: navigation.earlier[index].range),
                        ChangePosition(in: comparison, range: navigation.current[index].range),
                    ].compactMap { $0 }
                    // Align both starts. Let the taller change limit the shared
                    // context, and respect either pane reaching the document end.
                    let preferred = panes.map(\.context).max() ?? 0
                    let minimum = panes.map(\.minimum).max() ?? 0
                    let shared = min(max(preferred, minimum), panes.map(\.maximum).min() ?? 0)
                    for pane in panes { pane.reveal(context: shared) }
                }
            }
        } else if showProperties {
            onShowProperties?()
        }
        updateSelectedChange()
    }

    @MainActor private struct ChangePosition {
        let surface: ReaderView
        let top: CGFloat
        let minimum: CGFloat
        let maximum: CGFloat
        let context: CGFloat

        init?(in surface: ReaderView, range: NSRange) {
            let text = surface.textView.string as NSString
            guard range.location <= text.length else { return nil }
            let previous = text.rangeOfCharacter(
                from: .whitespacesAndNewlines.inverted, options: .backwards,
                range: NSRange(location: 0, length: range.location))
            var ranges = [range]
            if previous.location != NSNotFound {
                let start = text.paragraphRange(for: previous).location
                ranges.append(NSRange(location: start, length: previous.upperBound - start))
                ranges.append(previous)
            }
            // Measure the change, wrapped heading or paragraph and nearest
            // visual line together, after any collapsed content was opened.
            let spans = surface.verticalSpans(for: ranges)
            guard let change = spans[0] else { return nil }
            self.surface = surface
            top = change.lowerBound
            let height = surface.contentView.bounds.height - surface.contentInsets.top - surface.contentInsets.bottom
            minimum = max(0, top - ComparisonScrollLink.maximumOffset(surface))
            let room = max(0, height - (change.upperBound - change.lowerBound))
            maximum = min(top, room)
            let inset = surface.textView.textContainerInset.height
            let preceding = spans.dropFirst().compactMap { $0 }
            if let prior = preceding.first(where: { change.lowerBound - $0.lowerBound <= room }) {
                let gap = max(0, change.lowerBound - prior.upperBound)
                context = ceil(change.lowerBound - prior.lowerBound + min(inset, gap / 2))
            } else {
                context = previous.location == NSNotFound ? inset : 0
            }
        }

        func reveal(context: CGFloat) {
            surface.restoreScrollPosition(CGPoint(x: 0, y: top - context - surface.contentInsets.top))
        }
    }
}
