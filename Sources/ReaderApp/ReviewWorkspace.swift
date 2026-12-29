import AppKit
import ReaderRendering
import UniformTypeIdentifiers

private final class ReviewBackground: NSView {
    var onWidthChange: ((Bool) -> Void)?
    private var wide = false

    override func layout() {
        super.layout()
        let split = bounds.width >= 780
        if split != wide {
            wide = split
            onWidthChange?(wide)
        }
    }

}

@MainActor
final class ReviewWorkspace: NSWindowController, NSMenuItemValidation {
    private let prefersGitHub: Bool
    var onGitHub: ((NSWindow, [ReviewDraft], @escaping ([ReviewDraft], Bool) -> Void) -> Void)?
    var onReturnFeedback: ((String) throws -> Void)?
    var onCompare: ((NSWindow, ReviewCheckpoint, ReviewEvidence) -> Void)?
    var onDecision: ((ReviewItem, ReviewDecision) throws -> Void)?
    var onClose: (() -> Void)?
    var activeDocumentURL: URL?

    private var selection: ReviewSelection
    private let branch: ReviewBranchScope?
    private let store: ReviewCheckpointStore
    private var history: [ReviewCheckpoint] = []
    private var evidence: [ReviewEvidence] = []
    private var widePreview = false
    private var current: Int?
    private var checking: Bool { mode.selectedSegment == 1 }
    private var followUp: ReviewCheckpoint?
    private var following: Bool { followUp != nil }
    private var reviewedFiles: Set<URL>
    private var checkpoint: ReviewCheckpoint? {
        history.indices.contains(dates.indexOfSelectedItem) ? history[dates.indexOfSelectedItem] : nil
    }
    private var loading: Task<Void, Never>?
    private var handoff: Task<Void, Never>?

    private lazy var mode = NSSegmentedControl(
        labels: [workspaceString("Prepare Review"), workspaceString("Check Changes")],
        trackingMode: .selectOne, target: self, action: #selector(changeReviewMode))
    private lazy var previewMode = NSSegmentedControl(
        labels: [workspaceString("Overview"), "Markdown"],
        trackingMode: .selectOne, target: self, action: #selector(changePreview))
    private var previewRanges: [UUID: NSRange] = [:]
    private var payload: String { following ? text.string : selection.markdown }
    private let profiles = NSPopUpButton()
    private let dates = NSPopUpButton()
    private let handoffDate = NSTextField(wrappingLabelWithString: "")
    private let list = ReviewWorkspaceList()
    private var aboveDecisions: NSLayoutConstraint!
    private var fullDetail: NSLayoutConstraint!
    private let titleField = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let destination = NSTextField(labelWithString: sidebarString("Agent waiting"))
    private let text = NSTextView()
    private let progress = NSProgressIndicator.smallSpinner()
    private let status = NSTextField(wrappingLabelWithString: "")
    private lazy var all = button("Select All", #selector(selectAllRequests))
    private lazy var refresh = button("Refresh", #selector(recheck), symbol: "arrow.clockwise")
    private lazy var responses = button("Import Responses…", #selector(importFile), symbol: "square.and.arrow.down")
    private lazy var trash = button("Delete Review…", #selector(confirmDeletion), symbol: "trash", destructive: true)
    private lazy var sourceMenu: NSButton = {
        let title = reviewSourceString("sources")
        let button = ReaderActionButton(title: title, target: self, action: #selector(sourceActions))
        ReviewSheetLayout.symbol(button, title: title, image: "link")
        return button
    }()
    private lazy var compare = button("Compare File", #selector(compareFile), symbol: "rectangle.split.2x1")
    private lazy var keep = button("Keep Open", #selector(keepOpen))
    private lazy var resolve = button("Resolve", #selector(accept))
    private lazy var copy = button("Copy Markdown", #selector(copyMarkdown))
    private lazy var export = button("Export…", #selector(exportFile))
    private lazy var github = button("GitHub PR…", #selector(openGitHub))
    private lazy var send = button("Return Feedback", #selector(returnFeedback))
    private lazy var follow = button("Follow-up", #selector(toggleFollowUp))
    private lazy var next = button("Next Unchecked", #selector(advance))
    private lazy var done = button("Done", #selector(dismiss))
    private lazy var decisions = NSStackView(views: [compare, NSView(), keep, resolve])

    init(
        root: URL, drafts: [ReviewDraft], checking: Bool = false, store: ReviewCheckpointStore? = nil,
        branch: ReviewBranchScope? = nil, prefersGitHub: Bool = false
    ) {
        self.prefersGitHub = prefersGitHub
        self.branch = branch
        let requests = drafts.filter { branch?.accepts($0.note, at: $0.url) != false }
        selection = ReviewSelection(root: root, drafts: requests)
        reviewedFiles = Set(drafts.map(\.url))
        self.store = store ?? ReviewCheckpointStore(root: root)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 565),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.isReleasedWhenClosed = false
        panel.title = root.lastPathComponent
        mode.selectedSegment = checking ? 1 : 0
        layout(in: panel)
        panel.contentMinSize = NSSize(width: 520, height: 360)
    }

    required init?(coder: NSCoder) { nil }

    func present(in parent: NSWindow) {
        guard let panel = window, parent.attachedSheet == nil else { return }
        changeReviewMode()
        let size = parent.contentLayoutRect.size
        panel.setContentSize(
            NSSize(
                width: max(520, min(900, size.width - 24)),
                height: max(360, min(565, size.height - 28))))
        parent.beginSheet(panel) { [self] _ in
            loading?.cancel()
            handoff?.cancel()
            onClose?()
        }
        panel.makeFirstResponder(list)
    }

    @objc private func dismiss() {
        guard let panel = window, handoff == nil else { return }
        panel.sheetParent?.endSheet(panel)
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        if validateMenuItem(sender) { text.performTextFinderAction(sender) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(findInDocument(_:)) else { return true }
        return window?.attachedSheet == nil && text.allowsFindAction(item)
    }

    private func button(
        _ key: String, _ action: Selector, symbol: String? = nil, destructive: Bool = false
    ) -> NSButton {
        let title = workspaceString(key)
        guard let symbol else { return NSButton(title: title, target: self, action: action) }
        let button = ReaderActionButton(title: title, target: self, action: action)
        ReviewSheetLayout.symbol(button, title: title, image: symbol, destructive: destructive)
        return button
    }

    private func layout(in panel: NSPanel) {
        let root = ReviewBackground()
        root.onWidthChange = { [weak self] wide in
            guard let self else { return }
            widePreview = wide
            compare.imagePosition = wide ? .imageLeading : .imageOnly
            compare.bezelStyle = wide ? .push : .accessoryBarAction
            compare.showsBorderOnlyWhileMouseInside = !wide
            guard checking, !following, let current, evidence.indices.contains(current), let checkpoint else { return }
            let change = evidence[current]
            let selection = text.selectedRange()
            text.textStorage?.setAttributedString(
                change.preview(response: checkpoint.responses[change.id], split: wide))
            text.setSelectedRange(selection)
        }
        panel.contentView = root
        mode.setAccessibilityLabel(workspaceString("Review"))
        profiles.addItems(withTitles: ReviewProfile.allCases.map(\.title))
        profiles.target = self
        profiles.action = #selector(changeProfile)
        profiles.toolTip = workspaceString("Add a focus to the Markdown instructions")
        profiles.setAccessibilityLabel(profiles.toolTip)
        dates.controlSize = .small
        dates.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        dates.target = self
        dates.action = #selector(selectDate)
        dates.setAccessibilityLabel(workspaceString("Review history"))
        for popup in [profiles, dates] {
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            popup.cell?.lineBreakMode = .byTruncatingTail
        }

        list.onToggle = { [weak self] index in
            guard let self, !checking, handoff == nil else { return }
            selection.toggle(index)
            prepare()
        }
        list.onSelect = { [weak self] index in
            guard let self else { return }
            if checking {
                showChange(index)
            } else {
                revealRequest(index)
            }
        }
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .withinWindow
        sidebar.wantsLayer = true
        sidebar.layer?.cornerRadius = ReaderChrome.inset
        sidebar.layer?.cornerCurve = .continuous
        sidebar.layer?.masksToBounds = true
        folder.stringValue = selection.root.lastPathComponent
        folder.font = ReviewSheetLayout.headingFont
        folder.lineBreakMode = .byTruncatingMiddle
        folder.toolTip = selection.root.path
        folder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = list
        let detail = NSScrollView()
        detail.hasVerticalScroller = true
        detail.autohidesScrollers = true
        detail.drawsBackground = false
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isAutomaticLinkDetectionEnabled = false
        text.usesFindBar = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        detail.documentView = text
        titleField.font = .preferredFont(forTextStyle: .title3)
        previewMode.selectedSegment = 0
        previewMode.setAccessibilityLabel(workspaceString("Review preview"))
        previewMode.setToolTip(workspaceString("See the exact text to copy, export or return."), forSegment: 1)
        let heading = NSStackView(views: [titleField, NSView(), previewMode, sourceMenu])
        status.font = .preferredFont(forTextStyle: .callout)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        titleField.lineBreakMode = .byTruncatingTail
        for field in [titleField, status] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        done.keyEquivalent = "\u{1b}"
        send.bezelColor = .controlAccentColor
        send.image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil)
        send.imagePosition = .imageLeading
        send.setContentCompressionResistancePriority(.required, for: .horizontal)
        export.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        export.toolTip = export.title + " (⌘S)"
        export.setAccessibilityLabel(export.title)

        export.keyEquivalent = "s"
        export.keyEquivalentModifierMask = [.command]
        next.keyEquivalent = "]"
        next.keyEquivalentModifierMask = [.command]
        next.toolTip = next.title + " (⌘])"
        resolve.keyEquivalent = "\r"
        resolve.keyEquivalentModifierMask = [.command]
        keep.keyEquivalent = "\r"
        keep.keyEquivalentModifierMask = [.command, .shift]
        github.toolTip = workspaceString("Preview selected requests on GitHub without Markdown focus instructions.")
        for control in [dates, refresh, trash, responses] { control.isHidden = true }
        destination.isHidden = true
        destination.font = ReviewSheetLayout.headingFont
        let header = NSStackView(views: [mode, destination, NSView(), profiles, refresh, responses, trash])
        header.spacing = ReaderChrome.gap
        let host = NSView()
        let bar = ReaderChrome.glass(around: host, radius: 20)
        header.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(header)
        let footerButtons: [NSView] =
            prefersGitHub ? [follow, next, export, copy, github, send] : [github, follow, next, export, copy, send]
        let footer = NSStackView(views: [done, progress, NSView()] + footerButtons)
        footer.spacing = ReaderChrome.gap
        decisions.spacing = ReaderChrome.gap
        let bottom = NSBox()
        bottom.boxType = .separator
        // Keep room for the review date even at the minimum width in German.
        // The folder and its handoff history occupy the same sidebar slot.
        handoffDate.font = .preferredFont(forTextStyle: .callout)
        handoffDate.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let sidebarHeading = NSStackView(views: [folder, handoffDate, dates])
        sidebarHeading.orientation = .vertical
        sidebarHeading.alignment = .leading
        sidebarHeading.spacing = 0
        let sidebarColumn = NSStackView(views: [sidebarHeading, scroll, all])
        sidebarColumn.orientation = .vertical
        sidebarColumn.alignment = .centerX
        sidebarColumn.spacing = ReaderChrome.gap
        for view in [
            bar, sidebar, sidebarColumn, heading, detail, decisions, bottom, status, footer,
        ] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let width = sidebar.widthAnchor.constraint(equalTo: root.widthAnchor, multiplier: 0.26, constant: 35)
        width.priority = .defaultHigh
        let inset = bar.bottomAnchor
        let lower = bottom.topAnchor
        aboveDecisions = detail.bottomAnchor.constraint(equalTo: decisions.topAnchor, constant: -10)
        fullDetail = detail.bottomAnchor.constraint(equalTo: lower, constant: -12)
        actions(preview: true, ready: false)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: ReaderChrome.inset),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: ReaderChrome.inset),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -ReaderChrome.inset),
            bar.heightAnchor.constraint(equalToConstant: 40),
            header.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: ReaderChrome.gap),
            header.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -ReaderChrome.gap),
            header.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 1),
            sidebar.topAnchor.constraint(equalTo: inset, constant: ReaderChrome.inset),
            sidebar.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: lower, constant: -ReaderChrome.inset),
            width, sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: 170),
            sidebar.widthAnchor.constraint(lessThanOrEqualToConstant: 315),
            sidebarColumn.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: ReaderChrome.inset),
            sidebarColumn.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarColumn.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarColumn.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -ReaderChrome.inset),
            sidebarHeading.widthAnchor.constraint(equalTo: sidebar.widthAnchor, constant: -2 * ReaderChrome.inset),
            scroll.widthAnchor.constraint(equalTo: sidebar.widthAnchor),
            heading.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 16),
            heading.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            heading.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 8),
            detail.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            detail.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 12),
            decisions.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            decisions.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            decisions.bottomAnchor.constraint(equalTo: lower, constant: -12),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: bottom.bottomAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            footer.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10),
            footer.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
    }

    private func message(_ value: String) {
        status.stringValue = value
        status.toolTip = value
        status.setAccessibilityValue(value)
    }

    private func display(_ title: String, _ body: String, markdown: Bool = false) {
        let font = markdown ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 15)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        display(
            title,
            NSAttributedString(
                string: body,
                attributes: [
                    .font: font, .paragraphStyle: style, .foregroundColor: NSColor.labelColor,
                ]))
    }

    private func display(_ title: String, _ body: NSAttributedString) {
        titleField.stringValue = title
        titleField.toolTip = title
        text.setAccessibilityLabel(title)
        text.textStorage?.setAttributedString(body)
        let start = NSRange(location: 0, length: 0)
        text.setSelectedRange(start)
        text.scrollRangeToVisible(start)
    }

    @objc private func changeReviewMode() {
        loading?.cancel()
        progress.indicate(nil)
        let returning = onReturnFeedback != nil
        if returning { mode.selectedSegment = 0 }
        mode.isHidden = returning
        destination.isHidden = !returning
        done.title = workspaceString(returning ? "Back" : "Done")
        export.imagePosition = returning ? .imageOnly : .noImage
        folder.stringValue =
            checking || branch == nil ? selection.root.lastPathComponent : workspaceString("This comparison")
        refresh.isHidden = !checking
        updateHistoryControls(available: false)
        if checking {
            loadHistory(preferred: nil)
        } else {
            if !history.isEmpty { selection.removeStaleRequests() }
            prepare()
        }
    }

    @objc private func changeProfile() {
        selection.instructions = ReviewProfile.allCases[profiles.indexOfSelectedItem].instructions
        prepare()
        if previewMode.selectedSegment == 1, selection.instructions != nil, !selection.included.isEmpty {
            text.scrollRangeToVisible(NSRange(location: text.string.utf16.count, length: 0))
        }
    }

    @objc private func selectAllRequests() {
        selection.toggleAll()
        prepare()
    }

    private func actions(preview: Bool, ready: Bool) {
        previewMode.isHidden = checking || !ready
        decisions.isHidden = preview || !ready
        sourceMenu.isHidden = true
        if decisions.isHidden {
            aboveDecisions.isActive = false
            fullDetail.isActive = true
        } else {
            fullDetail.isActive = false
            aboveDecisions.isActive = true
        }
        let empty = !checking && selection.drafts.isEmpty
        profiles.isHidden = checking || empty
        all.isHidden = checking || selection.drafts.count < 2
        copy.isHidden = !preview || empty
        export.isHidden = !preview || empty
        send.isHidden = checking || onReturnFeedback == nil
        github.isHidden = checking || empty || onGitHub == nil || onReturnFeedback != nil
        next.isHidden = preview || !ready || evidence.count < 2
        follow.isHidden = !checking || !ready
        follow.title = workspaceString(following ? "Back" : "Follow-up")
        copy.title = workspaceString(following ? "Copy Follow-up" : "Copy Markdown")
        let useGitHub = prefersGitHub && !github.isHidden
        github.keyEquivalent = useGitHub ? "\r" : ""
        github.keyEquivalentModifierMask = [.command]
        copy.keyEquivalent = useGitHub ? "" : "\r"
        copy.keyEquivalentModifierMask = [.command]
        copy.toolTip = useGitHub ? nil : copy.title + " (⌘↩)"
        for button in [copy, export, send, github] { button.isEnabled = ready }
    }

    private func prepare() {
        followUp = nil
        list.display(selection)
        let count = selection.included.count
        all.isEnabled = !selection.drafts.isEmpty
        all.title = workspaceString(count == selection.drafts.count && count > 0 ? "Deselect All" : "Select All")
        actions(preview: true, ready: count > 0)
        if count == 0 {
            if selection.drafts.isEmpty, let branch {
                display(
                    workspaceString("No requests in this comparison"),
                    branch.isReady
                        ? workspaceString(
                            "Add a question, change or preserve request on a changed file. Leave Compare to prepare a review for the whole folder."
                        )
                        : workspaceString("Wait for the comparison to load, then reopen Prepare Review."))
            } else if selection.drafts.isEmpty {
                display(
                    workspaceString("No open requests"),
                    workspaceString("Close this sheet and add a question, change or preserve request from Review."))
            } else {
                display(workspaceString("Review preview"), workspaceString("Select a request to preview the Markdown."))
            }
        } else {
            changePreview()
        }
        message(count == 0 ? "" : workspaceString("handoffPrivacy"))
    }

    @objc private func changePreview() {
        let count = selection.included.count
        let title = count == 1 ? workspaceString("1 request") : workspaceString("%d requests", count)
        if previewMode.selectedSegment == 0 {
            let overview = ReviewOverview(selection)
            previewRanges = overview.ranges
            display(title, overview.text)
        } else {
            let preview = selection.markdownPreview
            previewRanges = preview.ranges
            display(title, preview.text, markdown: true)
        }
        if let index = list.selectedRequest { revealRequest(index) }
    }

    private func revealRequest(_ index: Int) {
        guard selection.included.contains(index), let range = previewRanges[selection.drafts[index].id] else { return }
        text.enclosingScrollView?.layoutSubtreeIfNeeded()
        text.layoutManager?.ensureLayout(forCharacterRange: range)
        text.scrollRangeToVisible(range)
    }

    @objc private func copyMarkdown() {
        let markdown = payload
        deliver(success: workspaceString("Copied to the clipboard.")) {
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(markdown, forType: .string) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }

    @objc private func exportFile() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = following ? "follow-up.md" : "review.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let markdown = payload
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            deliver(success: workspaceString("Markdown saved.")) { [self] in
                guard self.canExport(to: url) else { throw ExportConflict() }
                try markdown.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    private struct ExportConflict: LocalizedError {
        var errorDescription: String? {
            workspaceString("Choose a different file to avoid replacing a reviewed document.")
        }
    }

    func canExport(to destination: URL) -> Bool {
        let target = destination.standardizedFileURL.resolvingSymlinksInPath()
        let identity = try? target.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        var sources = reviewedFiles
        if let activeDocumentURL { sources.insert(activeDocumentURL) }
        return !sources.contains { source in
            let original = source.standardizedFileURL.resolvingSymlinksInPath()
            if original.path == target.path { return true }
            guard let identity,
                let other = try? original.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            else { return false }
            return identity.isEqual(other)
        }
    }

    @objc private func returnFeedback() {
        guard !checking, let onReturnFeedback else { return }
        let markdown = payload
        deliver(success: workspaceString("Feedback returned."), close: true) { try onReturnFeedback(markdown) }
    }

    @objc private func openGitHub() {
        guard let window, !checking, handoff == nil, !selection.included.isEmpty else { return }
        do {
            try ReviewDraft.validate(selection.selected)
            onGitHub?(window, selection.selected) { [weak self] delivered, pending in
                guard let self, !checking, !delivered.isEmpty else { return }
                selection.excludeDelivered(delivered)
                selection.removeStaleRequests()
                prepare()
                message(pending ? gitHubReviewString("created") : workspaceString("GitHub review sent."))
            }
        } catch {
            selection.removeStaleRequests()
            prepare()
            report(error)
        }
    }

    // Freeze the selected files immediately before handing out the preview. If
    // delivery fails, remove the unused checkpoint. Follow-ups keep the same baseline.
    private func deliver(
        success: String, close: Bool = false,
        operation: @escaping @MainActor () throws -> Void
    ) {
        guard handoff == nil else { return }
        if let followUp {
            checkFollowUp(followUp) { owner, _ in
                do {
                    try operation()
                    owner.message(success)
                } catch { owner.report(error) }
            }
            return
        }
        guard !checking, !selection.included.isEmpty else { return }
        let requests = selection.selected
        let instructions = selection.instructions
        let controls: [NSControl] = [mode, done, send, copy, export, self.github, profiles, previewMode, all, list]
        for control in controls { control.isEnabled = false }
        message(workspaceString("Saving local snapshot…"))
        progress.indicate(status.stringValue)
        handoff = Task { [weak self, store] in
            let result = await Task.detached(priority: .userInitiated) {
                try ReviewDraft.validate(requests)
                return try store.capture(requests, instructions: instructions)
            }.result
            guard let self, !Task.isCancelled else {
                if case .success(let saved) = result { try? store.delete(saved) }
                return
            }
            handoff = nil
            progress.indicate(nil)
            for control in controls { control.isEnabled = true }
            do {
                let saved = try result.get()
                do {
                    try ReviewDraft.validate(requests)
                    try operation()
                } catch {
                    try store.delete(saved)
                    throw error
                }
                let hint =
                    mode.isHidden ? "" : " " + workspaceString("Choose Check Changes to compare with this snapshot.")
                message(success + hint)
                if close { dismiss() }
            } catch {
                selection.removeStaleRequests()
                prepare()
                report(error)
            }
        }
    }

    @objc private func recheck() {
        let request = current.flatMap { evidence.indices.contains($0) ? evidence[$0].id : nil }
        loadHistory(preferred: checkpoint?.id, request: request)
    }

    @objc private func selectDate() { loadHistory(preferred: checkpoint?.id) }

    private func updateHistoryControls(available: Bool) {
        // Agent previews already identify their one file in the request list.
        folder.isHidden = available || onReturnFeedback != nil
        for view in [responses, trash] { view.isHidden = !available }
        dates.isHidden = !available || history.count < 2
        dates.toolTip = available ? dates.selectedItem?.toolTip : nil
        handoffDate.isHidden = !available || history.count != 1
        if !handoffDate.isHidden, let checkpoint {
            handoffDate.stringValue = checkpoint.created.formatted(date: .numeric, time: .shortened)
            handoffDate.alignment = handoffDate.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
            handoffDate.toolTip = dates.toolTip
            handoffDate.setAccessibilityLabel(workspaceString("Review history"))
            handoffDate.setAccessibilityValue(dates.toolTip)
        }
    }

    private func loadHistory(preferred: UUID?, request: UUID? = nil) {
        loading?.cancel()
        followUp = nil
        evidence = []
        current = nil
        list.display([], decisions: [:], selected: nil)
        actions(preview: false, ready: false)
        for control in [dates, responses, trash] { control.isEnabled = false }
        display(workspaceString("Since handoff"), workspaceString("Checking files…"))
        message(selection.root.lastPathComponent)
        progress.indicate(workspaceString("Checking files…"))
        loading = Task { [weak self, store] in
            let read = Task.detached(priority: .userInitiated) {
                var saved = try store.history()
                try Task.checkCancellation()
                let index = saved.firstIndex { $0.id == preferred } ?? 0
                let rows = saved.isEmpty ? [] : store.verify(&saved[index])
                return (saved, index, rows)
            }
            let result = await withTaskCancellationHandler(
                operation: { await read.result }, onCancel: { read.cancel() })
            guard let self, !Task.isCancelled else { return }
            progress.indicate(nil)
            dates.removeAllItems()
            updateHistoryControls(available: false)
            do {
                let (saved, index, rows) = try result.get()
                for row in rows {
                    for source in row.sources.sources {
                        reviewedFiles.insert(selection.root.appendingPathComponent(source.path))
                    }
                    reviewedFiles.insert(selection.root.appendingPathComponent(row.path))
                    if let previous = row.previousPath {
                        reviewedFiles.insert(selection.root.appendingPathComponent(previous))
                    }
                }
                history = saved
                evidence = rows
                guard !saved.isEmpty, !rows.isEmpty else {
                    display(
                        workspaceString("No handoffs yet"),
                        workspaceString("Prepare a review and copy or export the Markdown to save a comparison point."))
                    return
                }
                for entry in saved {
                    // Keep the entire timestamp on the button. Put the file in
                    // the menu so reviews made close together remain distinct.
                    let date = entry.created.formatted(
                        .dateTime.year(.twoDigits).month(.twoDigits).day(.twoDigits).hour().minute().second())
                    let name = entry.items.first?.path ?? ""
                    let item = NSMenuItem(title: date, action: nil, keyEquivalent: "")
                    item.subtitle = name
                    item.toolTip = entry.created.formatted(date: .abbreviated, time: .standard) + " · " + name
                    dates.menu?.addItem(item)
                }
                dates.selectItem(at: index)
                updateHistoryControls(available: true)
                for control in [dates, responses, trash] { control.isEnabled = true }
                showChange(rows.firstIndex(where: { $0.id == request }) ?? unchecked ?? 0)
            } catch {
                display(workspaceString("Review history unavailable"), error.localizedDescription)
            }
        }
    }

    private var unchecked: Int? {
        guard let checkpoint else { return nil }
        let start = (current ?? -1) + 1
        for offset in evidence.indices {
            let index = (start + offset) % evidence.count
            if index != current, (checkpoint.decisions[evidence[index].id] ?? .pending) == .pending { return index }
        }
        return nil
    }

    @objc private func advance() {
        if let unchecked { showChange(unchecked) }
    }

    private func showChange(_ index: Int) {
        guard let checkpoint, evidence.indices.contains(index) else { return }
        followUp = nil
        current = index
        let change = evidence[index]
        list.display(evidence, decisions: checkpoint.decisions, selected: index)
        display(change.statusTitle, change.preview(response: checkpoint.responses[change.id], split: widePreview))
        actions(preview: false, ready: true)
        sourceMenu.isHidden =
            change.item == nil || (store.sourceScope.folder == nil && checkpoint.sources.watches[change.id] == nil)
        compare.isHidden = onCompare == nil
        compare.isEnabled = change.current != nil || (change.original != nil && change.status != .uncertain)
        resolve.title = workspaceString(change.item == nil ? "Reviewed" : "Resolve")
        keep.title = workspaceString(change.item == nil ? "Flag for Follow-up" : "Keep Open")
        resolve.toolTip = resolve.title + " (⌘↩)"
        keep.toolTip = keep.title + " (⇧⌘↩)"
        let decision = checkpoint.decisions[change.id] ?? .pending
        resolve.isEnabled = decision != .accepted && !change.sources.unavailable && !change.linkedSourceUnavailable
        keep.isEnabled = decision != .reopen
        let pending = evidence.filter { checkpoint.decisions[$0.id] ?? .pending == .pending }.count
        next.isEnabled = unchecked != nil
        follow.isEnabled = evidence.contains {
            (checkpoint.decisions[$0.id] ?? .pending) == .reopen
                || ($0.item != nil && (checkpoint.decisions[$0.id] ?? .pending) == .pending)
        }
        let state = decision == .pending ? workspaceString("Awaiting your decision") : change.label(for: decision)
        message(workspaceString("%d of %d checked · %@", evidence.count - pending, evidence.count, state))
    }

    @objc private func compareFile() {
        guard let window, let checkpoint, let current else { return }
        onCompare?(window, checkpoint, evidence[current])
    }

    @objc private func accept() { decide(.accepted) }
    @objc private func keepOpen() { decide(.reopen) }

    private func decide(_ decision: ReviewDecision) {
        guard let current, let previous = checkpoint, handoff == nil else { return }
        let row = evidence[current]
        let save: @Sendable () throws -> ReviewCheckpoint = { [store] in
            var saved = previous
            saved.decisions[row.id] = decision
            try store.save(&saved, deciding: row)
            return saved
        }
        // A tracked source may need a fresh repository exclusion check.
        if previous.sources.watches.isEmpty {
            finishDecision(Result(catching: save), previous: previous, at: current, decision: decision)
        } else {
            checkSources(save) { owner, result in
                owner.finishDecision(result, previous: previous, at: current, decision: decision)
            }
        }
    }

    private func finishDecision(
        _ result: Result<ReviewCheckpoint, Error>, previous: ReviewCheckpoint, at current: Int, decision: ReviewDecision
    ) {
        let row = evidence[current]
        do {
            var saved = try result.get()
            if let item = row.item {
                do { try onDecision?(item, decision) } catch {
                    try store.restore(&saved, from: previous)
                    history[dates.indexOfSelectedItem] = saved
                    throw error
                }
                selection.setResolved(
                    decision == .accepted, for: item, allowNew: onReturnFeedback == nil && branch == nil)
            }
            history[dates.indexOfSelectedItem] = saved
            evidence[current].earlierDecision = nil
            showChange(unchecked ?? current)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            report(ReviewHint.changed)
        } catch { report(error) }
    }

    /// Recheck the evidence both when opening a follow-up and when sharing
    /// its preview. Markdown and tracked sources can change independently
    /// of the session's comments, including while a Save panel is open.
    private func checkFollowUp(
        _ snapshot: ReviewCheckpoint, then action: @escaping @MainActor (ReviewWorkspace, Set<UUID>) -> Void
    ) {
        guard handoff == nil else { return }
        let sharing = following
        let isCurrent: @Sendable () -> Bool = { [store, evidence] in
            let current = store.verify(snapshot, discover: false)
            guard !current.isEmpty else { return false }
            return current.elementsEqual(evidence) {
                $0.id == $1.id && $0.line == $1.line && $0.fingerprint == $1.fingerprint
            }
        }
        checkSources(isCurrent) { owner, result in
            guard owner.checking, owner.checkpoint?.id == snapshot.id, sharing == owner.following else { return }
            // Read the latest comment visibility and review revision after
            // the asynchronous checks. Never change an approved preview.
            guard (try? result.get()) == true,
                let stale = try? owner.store.staleRequests(in: snapshot, evidence: owner.evidence),
                !sharing || stale.isEmpty
            else {
                owner.loadHistory(preferred: snapshot.id)
                owner.report(ReviewHint.changed)
                return
            }
            action(owner, stale)
        }
    }

    @objc private func toggleFollowUp() {
        guard let snapshot = checkpoint, let current, handoff == nil else { return }
        if following {
            showChange(current)
            return
        }
        checkFollowUp(snapshot) { owner, stale in
            owner.showFollowUp(snapshot, excluding: stale)
        }
    }

    private func showFollowUp(_ checkpoint: ReviewCheckpoint, excluding stale: Set<UUID>) {
        var snapshot = checkpoint
        // Exclusions belong to this preview only. Never change a saved decision
        // just because a note was edited, made private or removed elsewhere.
        for id in stale { snapshot.decisions[id] = .dismissed }
        let body = snapshot.followUp(evidence)
        if !stale.isEmpty {
            message(workspaceString("Changed or unavailable requests were excluded. Reopen them in Notes."))
        }
        guard !body.isEmpty else { return }
        followUp = snapshot
        list.deselectAll(nil)
        display(workspaceString("Follow-up"), body, markdown: true)
        actions(preview: true, ready: true)
        if stale.isEmpty { message(workspaceString("Only open requests and flagged edits are included.")) }
    }

    @objc private func importFile() {
        guard let window, var saved = checkpoint else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = workspaceString("Choose a JSON file mapping request IDs to plain text replies.")
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url, let current else { return }
            do {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 1_048_577) ?? Data()
                guard let value = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
                try saved.importResponses(value)
                try store.save(&saved)
                history[dates.indexOfSelectedItem] = saved
                showChange(current)
                message(workspaceString("Responses imported. Check each response against the file."))
            } catch let error as CocoaError where error.code == .fileReadCorruptFile {
                report(ReviewHint.invalidReply)
            } catch { report(error) }
        }
    }

    @objc private func confirmDeletion() {
        guard let window, let checkpoint else { return }
        let alert = NSAlert.reviewConfirmation(
            workspaceString("Delete this review?"),
            detail: workspaceString(
                "This deletes the local snapshots, responses and decisions. Your documents and notes are kept."),
            action: workspaceString("Delete Review"))
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .alertSecondButtonReturn else { return }
            do {
                try store.delete(checkpoint)
                loadHistory(preferred: nil)
            } catch { report(error) }
        }
    }

    private enum ReviewHint: LocalizedError {
        case changed, invalidReply
        var errorDescription: String? {
            switch self {
            case .changed: workspaceString("The document or review changed. Refresh and check the passage again.")
            case .invalidReply:
                workspaceString("Choose a JSON file for this review. Each request ID needs a text reply.")
            }
        }
    }

    private func report(_ error: Error) {
        message(error.localizedDescription)
        if let window, window.isVisible { NSAlert(error: error).beginSheetModal(for: window) }
    }
}

extension ReviewWorkspace {
    @objc private func sourceActions() {
        guard checking, !following, let checkpoint, let current, evidence.indices.contains(current) else { return }
        let row = evidence[current]
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, path: String? = nil, to target: NSMenu) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.representedObject = path
            item.target = self
            target.addItem(item)
        }
        let watch = checkpoint.sources.watches[row.id]
        if let folder = store.sourceScope.folder {
            add(reviewSourceString("choose"), #selector(chooseSources), to: menu)
            if let item = row.item, !item.note.isDocument, AssistantProjectSearch.canSuggest(in: folder) {
                add(reviewSourceString("findNew", folder.lastPathComponent), #selector(toggleDiscovery), to: menu)
                menu.items.last?.state = watch?.knownPaths == nil ? .off : .on
            }
        }
        add(reviewSourceString("remind"), #selector(remind), to: menu)
        if watch?.revisit != nil { add(reviewSourceString("clearDate"), #selector(clearDate), to: menu) }
        if !row.sources.sources.isEmpty {
            menu.addItem(.separator())
            for source in row.sources.sources {
                let submenu = NSMenu()
                if source.text != nil {
                    add(workspaceString("Compare File"), #selector(compareSource), path: source.path, to: submenu)
                }
                add(reviewSourceString("stop"), #selector(stopTracking), path: source.path, to: submenu)
                let file = menu.addItem(withTitle: source.path, action: nil, keyEquivalent: "")
                file.submenu = submenu
            }
        }
        if !row.sources.suggestions.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: reviewSourceString("suggestions")))
            for path in row.sources.suggestions {
                add(path, #selector(addSuggestion), path: path, to: menu)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sourceMenu.bounds.height), in: sourceMenu)
    }

    @objc private func chooseSources() {
        guard let window, let folder = store.sourceScope.folder else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.allowedContentTypes = ["md", "markdown", "mkd", "mdown"].compactMap { UTType(filenameExtension: $0) }
        panel.message = reviewSourceString("privacy", folder.lastPathComponent)
        panel.prompt = reviewSourceString("track")
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK { self?.track(.add(panel.urls)) }
        }
    }

    @objc private func toggleDiscovery(_ item: NSMenuItem) { track(.findNew(item.state != .on)) }

    @objc private func stopTracking(_ item: NSMenuItem) {
        if let path = item.representedObject as? String { track(.remove(path)) }
    }

    @objc private func addSuggestion(_ item: NSMenuItem) {
        guard let path = item.representedObject as? String, let window else { return }
        let alert = NSAlert()
        alert.messageText = reviewSourceString("track")
        alert.informativeText = reviewSourceString("privacy", selection.root.lastPathComponent) + "\n\n" + path
        alert.addButton(withTitle: reviewSourceString("track"))
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .alertFirstButtonReturn else { return }
            track(.add([selection.root.appendingPathComponent(path)]))
        }
    }

    @objc private func compareSource(_ item: NSMenuItem) {
        guard let window, let current, let path = item.representedObject as? String,
            let source = evidence[current].sources.sources.first(where: { $0.path == path }),
            let now = source.text
        else { return }
        let row = ReviewEvidence(
            id: UUID(), item: nil, path: path, previousPath: nil,
            status: source.changed ? .changed : .unchanged, line: nil,
            before: source.baseline, after: now, original: source.baseline, current: now)
        let comparison = CheckpointComparisonSheet(root: selection.root, evidence: row)
        comparison.present(on: window)
    }

    @objc private func clearDate() { track(.revisit(nil)) }

    @objc private func remind() {
        guard let window, let current else { return }
        let picker = NSDatePicker()
        picker.datePickerElements = .yearMonthDay
        picker.datePickerStyle = .clockAndCalendar
        picker.minDate = Calendar.current.startOfDay(for: Date())
        picker.dateValue = evidence[current].sources.upcoming ?? Date()
        picker.setAccessibilityLabel(reviewSourceString("remind"))
        picker.sizeToFit()
        let alert = NSAlert()
        alert.messageText = reviewSourceString("remind")
        alert.accessoryView = picker
        alert.addButton(withTitle: reviewSourceString("setDate"))
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] result in
            if result == .alertFirstButtonReturn {
                self?.track(.revisit(Calendar.current.startOfDay(for: picker.dateValue)))
            }
        }
    }

    private func track(_ change: ReviewSources.Change) {
        guard let checkpoint, let current, evidence.indices.contains(current), handoff == nil else { return }
        let id = evidence[current].id
        let save: @Sendable () throws -> Void = { [store] in try store.track(change, for: id, in: checkpoint) }
        checkSources(save) { owner, result in
            switch result {
            case .success: owner.loadHistory(preferred: checkpoint.id, request: id)
            case .failure(let error as CocoaError) where error.code == .fileWriteFileExists:
                owner.report(ReviewHint.changed)
            case .failure(let error as CocoaError) where error.code == .fileReadTooLarge:
                owner.message(reviewSourceString("partial"))
            case .failure: owner.message(reviewSourceString("failure"))
            }
        }
    }

    private func checkSources<Value: Sendable>(
        _ operation: @escaping @Sendable () throws -> Value,
        finish: @escaping @MainActor (ReviewWorkspace, Result<Value, Error>) -> Void
    ) {
        let controls: [NSControl] = [
            list, mode, responses, trash, refresh, dates, keep, resolve, follow, next, sourceMenu, done, compare,
            copy, export,
        ]
        let enabled = controls.filter(\.isEnabled)
        for control in enabled { control.isEnabled = false }
        progress.indicate(workspaceString("Checking files…"))
        handoff = Task { [weak self] in
            let save = Task.detached(priority: .userInitiated) { try operation() }
            let result = await withTaskCancellationHandler(
                operation: { await save.result }, onCancel: { save.cancel() })
            guard let self, !Task.isCancelled else { return }
            handoff = nil
            progress.indicate(nil)
            for control in enabled { control.isEnabled = true }
            finish(self, result)
        }
    }
}
