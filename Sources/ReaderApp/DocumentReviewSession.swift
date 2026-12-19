import AppKit
import ReaderRendering

/// Keeps the two independent presentation choices and review snapshots apart
/// from the ordinary reading view, including its selection and position.
@MainActor
final class DocumentReviewSession: NSViewController {
    private let reader: ReaderView
    private let headerView: NSView?
    private let footer: ComparisonFooter?
    private let comparison = ReaderView()
    private let previous = ReaderView()
    private let changesView = DocumentChangesView()
    private lazy var header = ReviewHeader(path: headerView, controls: changesView.view)
    private let reviewSurface = NSView()
    private var splitConstraints: [NSLayoutConstraint] = []
    private var inlineConstraints: [NSLayoutConstraint] = []
    private let leftLabel = NSTextField(labelWithString: localized("changes.before"))
    private let rightLabel = NSTextField(labelWithString: localized("changes.current"))
    private let leftAbsent = NSTextField(labelWithString: localized("comparison.fileAbsent"))
    private let rightAbsent = NSTextField(labelWithString: localized("comparison.fileAbsent"))
    private lazy var gutter = ComparisonGutter(earlier: previous, current: comparison)
    private lazy var scrollLink = ComparisonScrollLink(earlier: previous, current: comparison)
    private let git = GitInspection()
    private var request: Task<Void, Never>?
    private var documentURL: URL?
    private var repositoryRoot: URL?
    private var pendingDestination: ReaderHistory.Entry?
    private(set) var isLoading = false
    private var options: GitComparisonOptions?
    private(set) var baseline = GitComparisonBaseline.workingTree
    private var snapshot: GitSnapshot?
    private var changeList: [ReaderChange] = []
    private var earlierChanges: [ReaderChange] = []
    private(set) var renderMode: DocumentChangesView.RenderMode = .rendered
    private(set) var displayMode: DocumentChangesView.DisplayMode = .sideBySide
    private var selected = 0
    private var beforeProperties: ReaderDocumentProperties?
    private var afterProperties: ReaderDocumentProperties?

    private(set) var isActive = false
    var isReady: Bool { isActive && snapshot != nil && !reviewSurface.isHidden }
    var onLoadingFiles: (() -> Void)?
    var onChangedFiles: (([GitChange]?) -> Void)?
    var onModeChanged: (() -> Void)?
    var onShowProperties: (() -> Void)?

    var displayedProperties: ReaderDocumentProperties? {
        isActive && snapshot != nil ? afterProperties : reader.documentProperties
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
              let source = String(data: bytes, encoding: .utf8) else { return nil }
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

    var focusedReader: ReaderView {
        guard isReady else { return reader }
        // The current document drives Outline and history. For a removed file,
        // its earlier version is the only meaningful reading destination.
        if displayMode == .sideBySide, showsBefore { return previous }
        return comparison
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
            if focusedReader === previous { reader.onHeadingLink?(id) }
            else { previous.scrollToHeading(id: id) }
        }
        changesView.onRenderModeChange = { [weak self] in self?.setRenderMode($0) }
        changesView.onDisplayModeChange = { [weak self] in self?.setDisplayMode($0) }
        footer?.onBaselineChange = { [weak self] baseline in
            guard let self, isActive, let documentURL, baseline != self.baseline else { return }
            refresh(for: documentURL, baseline: baseline, root: options?.root)
        }
        changesView.onNext = { [weak self] in if let self { select(selected + 1) } }
        changesView.onPrevious = { [weak self] in if let self { select(selected - 1) } }
        changesView.onSelectChange = { [weak self] in self?.select($0) }
        gutter.onSelect = { [weak self] in self?.select($0) }
        addChild(changesView)

        // A hidden arranged subview can be detached by NSStackView. Keep the
        // readers, labels and gutter mounted with a stable common coordinate
        // system, including while switching files or reflowing an inline view.
        let container = NSView()
        for surface in [reader, reviewSurface, header] {
            surface.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(surface)
            NSLayoutConstraint.activate([
                surface.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                surface.trailingAnchor.constraint(equalTo: container.trailingAnchor)
            ])
        }
        header.topAnchor.constraint(equalTo: container.topAnchor).isActive = true
        for surface in [reader, reviewSurface] {
            surface.topAnchor.constraint(equalTo: header.bottomAnchor).isActive = true
            surface.bottomAnchor.constraint(equalTo: container.bottomAnchor).isActive = true
        }

        for surface in [previous, comparison, gutter, leftLabel, rightLabel] as [NSView] {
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
                notice.widthAnchor.constraint(lessThanOrEqualTo: surface.widthAnchor, constant: -8)
            ])
        }
        for (label, surface) in [(leftLabel, previous), (rightLabel, comparison)] {
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.alignment = .center
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: reviewSurface.topAnchor, constant: 12),
                surface.bottomAnchor.constraint(equalTo: reviewSurface.bottomAnchor)
            ])
        }
        NSLayoutConstraint.activate([
            previous.leadingAnchor.constraint(equalTo: reviewSurface.leadingAnchor),
            previous.topAnchor.constraint(equalTo: reviewSurface.topAnchor, constant: 24),
            previous.trailingAnchor.constraint(equalTo: gutter.leadingAnchor),
            gutter.centerXAnchor.constraint(equalTo: reviewSurface.centerXAnchor),
            gutter.widthAnchor.constraint(equalToConstant: ComparisonGutter.width),
            gutter.topAnchor.constraint(equalTo: reviewSurface.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: reviewSurface.bottomAnchor),
            comparison.trailingAnchor.constraint(equalTo: reviewSurface.trailingAnchor)
        ])
        splitConstraints = [
            comparison.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            comparison.topAnchor.constraint(equalTo: previous.topAnchor)
        ]
        inlineConstraints = [
            comparison.leadingAnchor.constraint(equalTo: reviewSurface.leadingAnchor),
            comparison.topAnchor.constraint(equalTo: reviewSurface.topAnchor)
        ]
        view = container
        reviewSurface.isHidden = true
        setSplit(false)
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        // Resolve the header row before AppKit distributes height to the body.
        header.updateLayout(for: view.bounds.width)
    }

    private func setSplit(_ split: Bool) {
        NSLayoutConstraint.deactivate(split ? inlineConstraints : splitConstraints)
        NSLayoutConstraint.activate(split ? splitConstraints : inlineConstraints)
        for surface in [previous, gutter, leftLabel, rightLabel] as [NSView] {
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

    func toggle(for url: URL, baseline override: GitComparisonBaseline? = nil,
                restore entry: ReaderHistory.Entry? = nil, root: URL? = nil) {
        _ = view
        isActive.toggle()
        header.showControls(isActive)
        if isActive {
            refresh(for: url, restore: entry, baseline: override, root: root)
        } else {
            request?.cancel()
            isLoading = false
            pendingDestination = nil
            reset()
            onChangedFiles?(nil)
            onModeChanged?()
        }
    }

    func updatePendingDestination(_ entry: ReaderHistory.Entry) {
        guard isLoading, entry.url == documentURL else { return }
        pendingDestination = entry
    }

    func refresh(for url: URL, restore entry: ReaderHistory.Entry? = nil,
                 baseline override: GitComparisonBaseline? = nil, root: URL? = nil) {
        guard isActive else { return }
        request?.cancel()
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
                let snapshot = try await git.snapshot(for: url, baseline: baseline, context: context)
                try Task.checkCancellation()
                guard let self else { return }
                isLoading = false
                self.snapshot = snapshot
                footer?.setComparisonContext(context, baseline: baseline, snapshot: snapshot)
                let destination = pendingDestination
                pendingDestination = nil
                renderComparison(preserveViewport: false)
                if let viewport = destination?.viewport {
                    focusedReader.restoreScrollPosition(viewport)
                } else if let fragment = destination?.fragment {
                    focusedReader.scrollToHeading(id: fragment)
                }
                if displayMode == .sideBySide, destination?.viewport != nil || destination?.fragment != nil {
                    scrollLink.synchronize(from: focusedReader)
                }
                onChangedFiles?(snapshot.changes)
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
        snapshot = nil
        beforeProperties = nil
        afterProperties = nil
        changeList = []
        earlierChanges = []
        selected = 0
        scrollLink.stop()
        gutter.setChanges(earlier: [], current: [])
        let responder = view.window?.firstResponder
        reviewSurface.isHidden = true
        reader.isHidden = false
        if responder === previous.textView || responder === comparison.textView {
            view.window?.makeFirstResponder(reader.textView)
        }
        updateControls()
    }

    func setRenderMode(_ next: DocumentChangesView.RenderMode) {
        guard isReady, renderMode != next else { return }
        renderMode = next
        renderComparison(preserveViewport: true)
    }

    func setDisplayMode(_ next: DocumentChangesView.DisplayMode) {
        guard isReady, displayMode != next else { return }
        displayMode = next
        renderComparison(preserveViewport: true)
    }

    private func renderComparison(preserveViewport: Bool) {
        guard let snapshot else { return }
        let url = snapshot.change.url
        let responder = view.window?.firstResponder
        let focusInText = responder === reader.textView || responder === comparison.textView || responder === previous.textView
        let prior = !previous.isHidden && snapshot.new == nil ? previous : comparison
        let oldOffset = prior.contentView.bounds.origin.y
        let oldEnd = ComparisonScrollLink.maximumOffset(prior)
        let fraction = oldEnd > 0 ? oldOffset / oldEnd : 0
        let baselineURL = baselineURL(for: snapshot)
        scrollLink.stop()
        do {
            setSplit(displayMode == .sideBySide)
            reader.isHidden = true
            reviewSurface.isHidden = false
            view.layoutSubtreeIfNeeded()
            let before = try markdown(snapshot.old), current = try markdown(snapshot.new)
            beforeProperties = ReaderDocumentProperties(markdown: before)
            afterProperties = ReaderDocumentProperties(markdown: current)
            if displayMode == .sideBySide {
                let raw = renderMode == .raw
                earlierChanges = try previous.showComparedSnapshot(before, at: baselineURL, against: current,
                                                                    otherURL: url, isCurrent: false, raw: raw)
                changeList = try comparison.showComparedSnapshot(current, at: url, against: before,
                                                                 otherURL: baselineURL, isCurrent: true, raw: raw)
                leftLabel.stringValue = localized("changes.before") + (snapshot.old == nil ? " · " + localized("comparison.fileAbsent") : "")
                rightLabel.stringValue = localized("changes.current") + (snapshot.new == nil ? " · " + localized("comparison.fileAbsent") : "")
                previous.setAccessibilityLabel(leftLabel.stringValue)
                comparison.setAccessibilityLabel(rightLabel.stringValue)
                leftLabel.toolTip = previousVersionTitle
                rightLabel.toolTip = currentVersionTitle
                leftLabel.setAccessibilityHelp(previousVersionTitle)
                rightLabel.setAccessibilityHelp(currentVersionTitle)
            } else if renderMode == .raw {
                comparison.setAccessibilityLabel(DocumentChangesView.RenderMode.raw.title)
                changeList = try comparison.showRawComparison(current, at: url, comparedWith: before)
            } else {
                comparison.setAccessibilityLabel(DocumentChangesView.DisplayMode.inline.title)
                changeList = try comparison.showDocument(current, at: url, comparedWith: before, baselineURL: baselineURL)
            }
            // Resolve the final header height before computing the scroll range.
            selected = min(selected, max(0, changeCount - 1))
            updateControls()
            if changeCount == 0, snapshot.change.status == .renamed, let oldPath = snapshot.change.oldPath {
                changesView.setStatus(localized("comparison.renamed") + " · " + oldPath + " → " + snapshot.change.path)
            } else if changeCount == 0 {
                let message: String
                if snapshot.old == nil && snapshot.new == nil { message = "comparison.fileNotInBranch" }
                else if !snapshot.diff.isEmpty { message = "comparison.sourceOnly" }
                else if baseline == .workingTree { message = "comparison.clean" }
                else { message = "comparison.branchClean" }
                changesView.setStatus(localized(message))
            }
            if focusInText { view.window?.makeFirstResponder(focusedReader.textView) }
            view.layoutSubtreeIfNeeded()
            if displayMode == .sideBySide {
                // Establish both complete TextKit geometries before observing
                // scrolling; partial viewport heights otherwise cause the
                // first large scroll gesture to use different estimates.
                previous.restoreScrollPosition(.zero)
                comparison.restoreScrollPosition(.zero)
                scrollLink.start(earlier: earlierChanges, current: changeList)
                gutter.setChanges(earlier: earlierChanges, current: changeList)
            }
            if preserveViewport {
                // Force current layout before restoring the corresponding reading position.
                let primary = focusedReader
                primary.restoreScrollPosition(.zero)
                primary.restoreScrollPosition(CGPoint(x: 0, y: fraction * ComparisonScrollLink.maximumOffset(primary)))
                if displayMode == .sideBySide { scrollLink.synchronize(from: primary) }
            } else if changeCount > 0 {
                select(selected, showProperties: false)
            }
        } catch {
            // Retain a readable fallback for invalid Markdown/encoding.
            renderMode = .raw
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
    }

    private func baselineURL(for snapshot: GitSnapshot) -> URL {
        snapshot.change.oldPath.map { snapshot.change.root.appendingPathComponent($0) } ?? snapshot.change.url
    }

    private var currentVersionTitle: String {
        let branch = options?.source ?? localized("branchPicker.detached")
        return String(format: localized(baseline == .workingTree ? "branchPicker.workingCopy" : "branchPicker.source"), branch)
            + (snapshot?.currentCommit.map { " · " + String($0.prefix(8)) } ?? "")
    }

    private var previousVersionTitle: String {
        let name: String
        switch baseline {
        case .workingTree: name = localized("comparison.baseline")
        case let .branch(ref):
            name = options?.branches.first(where: { $0.ref == ref })?.name ?? ref
        }
        return name + (snapshot?.baseCommit.map { " · " + String($0.prefix(8)) } ?? "")
    }

    private func markdown(_ bytes: Data?) throws -> String {
        guard let bytes else { return "" }
        guard let source = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return source
    }

    private var changeCount: Int { changeList.count + (renderMode == .rendered && hasPropertyChanges ? 1 : 0) }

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
        if renderMode == .rendered, hasPropertyChanges { titles.append(localized("comparison.propertiesChanged")) }
        changesView.update(renderMode: renderMode, displayMode: displayMode,
                           current: titles.isEmpty ? nil : selected, changes: titles)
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
                    for (surface, range) in [(previous, earlierChanges[index].range), (comparison, changeList[index].range)] {
                        if let y = surface.verticalPosition(for: range) {
                            surface.restoreScrollPosition(CGPoint(x: 0, y: max(0, y - 16)))
                        }
                    }
                }
            }
        } else if showProperties { onShowProperties?() }
        updateControls()
    }
}

/// The comparison bar shares the breadcrumb's row when the reading pane is
/// wide enough. Narrow windows retain a complete clickable path on its own row.
@MainActor
private final class ReviewHeader: NSView {
    private let path: NSView?
    private let controls: NSView
    private enum Layout { case reading, shared, stacked }
    private var layoutMode: Layout?
    private var modeConstraints: [NSLayoutConstraint] = []

    init(path: NSView?, controls: NSView) {
        self.path = path
        self.controls = controls
        super.init(frame: .zero)
        for item in [path, controls].compactMap({ $0 }) {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        if let path {
            path.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            path.topAnchor.constraint(equalTo: topAnchor).isActive = true
        }
        controls.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        showControls(false)
    }

    required init?(coder: NSCoder) { nil }

    func showControls(_ show: Bool) {
        controls.isHidden = !show
        updateLayout(for: bounds.width)
    }

    func updateLayout(for width: CGFloat) {
        let share = path != nil && width >= 680
        let mode: Layout = controls.isHidden ? .reading : (share ? .shared : .stacked)
        guard layoutMode != mode else { return }
        layoutMode = mode
        NSLayoutConstraint.deactivate(modeConstraints)
        let pathBottom = path?.bottomAnchor ?? topAnchor
        if mode == .shared, let path {
            // Either the path or a wrapped status message may be taller.
            let fitPath = bottomAnchor.constraint(equalTo: pathBottom)
            fitPath.priority = .defaultLow
            modeConstraints = [
                path.trailingAnchor.constraint(equalTo: controls.leadingAnchor),
                controls.widthAnchor.constraint(equalToConstant: 288),
                controls.topAnchor.constraint(equalTo: topAnchor),
                bottomAnchor.constraint(equalTo: controls.bottomAnchor),
                bottomAnchor.constraint(greaterThanOrEqualTo: pathBottom),
                fitPath
            ]
        } else {
            modeConstraints = [
                controls.leadingAnchor.constraint(equalTo: leadingAnchor),
                controls.topAnchor.constraint(equalTo: pathBottom),
                bottomAnchor.constraint(equalTo: mode == .reading ? pathBottom : controls.bottomAnchor)
            ]
            if let path { modeConstraints.append(path.trailingAnchor.constraint(equalTo: trailingAnchor)) }
        }
        NSLayoutConstraint.activate(modeConstraints)
    }
}
