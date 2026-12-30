import AppKit
import ReaderRendering

/// Layout from the outside in. The width of a localized button in Notes
/// must never control the position of the inspector divider.
@MainActor
private final class NotesHost: NSView {
    override func layout() {
        super.layout()
        if !bounds.isEmpty, let content = subviews.first, content.frame != bounds { content.frame = bounds }
    }
}

/// Keep one picker as the split divider moves. Measure the translated items
/// with AppKit to keep the same controls usable in a narrow pane.
@MainActor
private final class InspectorTabs: NSSegmentedControl {
    struct Item: Equatable {
        let title: String
        let symbol: String
        var badge = ""
        var help: String?

        var label: String { badge.isEmpty ? title : title + " " + badge }
    }

    private var items: [Item] = []
    private var labeledWidth: CGFloat = 0

    func display(_ items: [Item]) {
        guard items != self.items else { return }
        self.items = items
        if segmentCount != items.count { segmentCount = items.count }
        for (index, item) in items.enumerated() {
            let help = item.help ?? item.title
            setImage(NSImage(systemSymbolName: item.symbol, accessibilityDescription: help), forSegment: index)
            setLabel(item.label, forSegment: index)
            setToolTip(help, forSegment: index)
        }
        labeledWidth = intrinsicContentSize.width
        fitLabels()
        // A numeric badge otherwise replaces "Notes" as the spoken name.
        // Set every name because Edit may reuse that segment for Assistant.
        if let segments = cell?.accessibilityChildren() as? [NSAccessibilityProtocol] {
            for (segment, item) in zip(segments, items) { segment.setAccessibilityLabel(item.title) }
        }
    }

    private func fitLabels() {
        let full = bounds.width >= labeledWidth
        for (index, item) in items.enumerated() {
            let title = full ? item.label : item.badge
            if label(forSegment: index) != title { setLabel(title, forSegment: index) }
        }
    }

    override func layout() {
        fitLabels()
        super.layout()
    }
}

/// The native tab strip spans the document and inspector. Keep its
/// background continuous without constraining the inspector during resize.
private final class InspectorSurface: NSView {
    private var titleArea = NSRect.zero

    override func layout() {
        super.layout()
        let area = NSRect(x: bounds.minX, y: safeAreaRect.maxY, width: bounds.width, height: safeAreaInsets.top)
        guard titleArea != area else { return }
        setNeedsDisplay(titleArea.union(area))
        titleArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        titleArea.intersection(dirtyRect).fill()
    }
}

@MainActor
final class ContentsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var relatedForHeading: ((String) -> (title: String, perform: () -> Void)?)?
    private let table = SidebarTableView()
    private let empty = NSTextField(wrappingLabelWithString: localized("This document has no headings."))
    private var headings: [ReaderHeading] = []
    private var selecting = false
    private weak var followedText: NSTextView?
    private var headingID: ((Int) -> String?)?
    var isEditingDocument = false {
        didSet {
            if isEditingDocument { showOutline() } else { refreshTab() }
        }
    }
    private var lastBounds: NSRect?
    private var followScheduled = false
    private var headingRows: [String: Int] = [:]

    let summary = ReviewSummaryModel()
    private let scroll = NSScrollView()
    private let tabs = InspectorTabs()
    private var pendingHighlights = false
    private enum Tab { case outline, notes, assistant }
    private var choices: [Tab] = [.outline]
    private var navigation = Tab.outline
    private let notesHost = NotesHost()
    private var notesView: NSView?
    private var openNotes = 0
    private var changedSinceHandoff = false
    private(set) var showsNotes = false
    var onNotesVisibility: ((Bool) -> Void)?
    var onNavigationChange: (() -> Void)?
    private(set) var chatView: NSView?
    private(set) var showsChat = false
    var documentChatVisible: Bool {
        guard showsDiscovery else { return showsChat }
        guard discoveryVisible, let discovery, let chatView else { return false }
        return chatView.isDescendant(of: discovery) && !chatView.isHiddenOrHasHiddenAncestor
    }
    var onChatVisibility: ((Bool) -> Void)?
    var onOpenAssistant: (() -> Void)?
    var onOpenHighlights: (() -> Void)?

    private var editingNotes = false
    func attachNotes(_ content: NSView, editing: Bool = false) {
        guard content !== notesView else { return }
        _ = view
        notesView?.removeFromSuperview()
        editingNotes = editing
        notesView = content
        // Isolate the Notes footer's internal constraints from the split
        // view while keeping its selection and editor anchors mounted.
        if notesHost.superview == nil { mount(notesHost) }
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = [.maxXMargin, .minYMargin]
        content.frame = notesHost.bounds.isEmpty ? NSRect(origin: .zero, size: content.fittingSize) : notesHost.bounds
        notesHost.addSubview(content)
        refreshTab()
    }

    func updateNotes(count: Int, changed: Bool) {
        guard count != openNotes || changed != changedSinceHandoff else { return }
        openNotes = count
        changedSinceHandoff = changed
        if notesView != nil { updateTabLabels() }
    }

    func attachChat(_ content: NSView) {
        _ = view
        if chatView !== content { chatView?.removeFromSuperview() }
        chatView = content
        showChat()
    }

    /// Keep a draft and its transcript alive without letting a hidden chat's
    /// controls hold the inspector open or receive keyboard focus.
    private func updateChatLayout() {
        guard let content = chatView else { return }
        guard showsChat, !showsDiscovery else {
            if content.superview === view { content.removeFromSuperview() }
            return
        }
        if content.superview == nil { mount(content) }
    }

    private func mount(_ content: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content === discovery && discoveryTab == nil
                ? content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ReaderChrome.gap)
                : content.topAnchor.constraint(equalTo: scroll.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    // Explore borrows the Assistant tab. Keep the underlying inspector
    // selection intact so returning to the document restores its prior tab.
    private var discovery: NSView?
    private var discoveryTab: Tab?
    var onLeaveDiscovery: (() -> Void)?
    var onDiscoveryVisibility: ((Bool) -> Void)?
    var showsDiscovery: Bool { discovery != nil }
    var discoveryVisible: Bool { showsDiscovery && (discoveryTab == nil || discoveryTab == .assistant) }

    func displayDiscovery(_ detail: NSView?, sharingTabs: Bool = false) {
        if let discovery, let chatView, chatView.isDescendant(of: discovery) {
            chatView.removeFromSuperview()
        }
        discovery?.removeFromSuperview()
        discovery = detail
        discoveryTab = sharingTabs ? .assistant : nil
        refreshTab()
    }

    func revealDiscovery() { selectDiscoveryTab(.assistant) }

    private func selectDiscoveryTab(_ tab: Tab) {
        guard discoveryTab != nil, discoveryTab != tab else { return }
        let wasVisible = discoveryVisible
        discoveryTab = tab
        refreshTab()
        if discoveryVisible != wasVisible { onDiscoveryVisibility?(discoveryVisible) }
    }

    func showChat() {
        if discoveryTab != nil { return revealDiscovery() }
        guard chatView != nil else { return }
        if showsDiscovery { onLeaveDiscovery?() }
        showsChat = true
        refreshTab()
        onChatVisibility?(true)
    }

    func detachChat() {
        chatView?.removeFromSuperview()
        chatView = nil
        showsChat = false
        refreshTab()
    }

    func updateSummary(_ input: SummaryInput?) {
        _ = view
        summary.update(input)
        if pendingHighlights, input != nil { showSummary() }
    }

    func showOutline() { showNavigation(.outline) }

    func showNotes() {
        guard notesView != nil else { return }
        showNavigation(.notes)
    }

    /// Guided review can start while Git is still preparing the first file.
    /// A later manual choice of Outline or Notes cancels this navigation.
    func showSummary() {
        pendingHighlights = summary.input == nil
        guard !pendingHighlights else { return }
        summary.load()
        (onOpenHighlights ?? onOpenAssistant)?()
    }

    private func showNavigation(_ tab: Tab) {
        if discoveryTab != nil { return selectDiscoveryTab(tab) }
        pendingHighlights = false
        if showsDiscovery { onLeaveDiscovery?() }
        let wasChat = showsChat
        showsChat = false
        navigation = tab
        _ = view
        refreshTab()
        if wasChat { onChatVisibility?(false) }
    }

    @objc private func changeTab() {
        guard choices.indices.contains(tabs.selectedSegment) else { return }
        let tab = choices[tabs.selectedSegment]
        pendingHighlights = false
        if discoveryTab != nil {
            selectDiscoveryTab(tab)
        } else if tab == .assistant {
            // Revalidate the selection even when returning to an existing session.
            if let onOpenAssistant { onOpenAssistant() } else { showChat() }
            // In compact windows Assistant floats beside the current inspector.
            if !showsChat { refreshTab() }
        } else {
            showNavigation(tab)
        }
        onNavigationChange?()
    }

    private func updateTabLabels() {
        tabs.display(
            choices.map { choice in
                switch choice {
                case .outline:
                    return .init(title: sidebarString("Outline"), symbol: "list.bullet")
                case .notes:
                    let count = String(format: workspaceNoteString("Open notes in this file: %ld"), openNotes)
                    return .init(
                        title: sidebarString("Notes"), symbol: changedSinceHandoff ? "text.bubble.fill" : "text.bubble",
                        badge: openNotes > 99 ? "99+" : (openNotes > 0 ? String(openNotes) : ""),
                        help: changedSinceHandoff ? count + "\n" + sidebarString("Files changed since handoff") : count)
                case .assistant:
                    return .init(title: assistantString("Assistant"), symbol: "sparkles")
                }
            })
    }

    private func refreshTab() {
        choices = [.outline]
        if isEditingDocument == editingNotes, notesView != nil { choices.append(.notes) }
        choices.append(.assistant)
        let requested = discoveryTab ?? (showsChat ? Tab.assistant : navigation)
        let selected = choices.contains(requested) ? requested : .outline
        let wasShowingNotes = showsNotes
        showsNotes = !discoveryVisible && selected == .notes
        notesHost.isHidden = !showsNotes
        notesView?.isHidden = !showsNotes
        updateTabLabels()
        tabs.isHidden = showsDiscovery && discoveryTab == nil
        tabs.selectedSegment = tabs.isHidden ? -1 : (choices.firstIndex(of: selected) ?? 0)
        updateChatLayout()
        if let discovery {
            if !discoveryVisible {
                discovery.removeFromSuperview()
            } else if discovery.superview == nil {
                mount(discovery)
            }
        }
        scroll.isHidden = discoveryVisible || selected != .outline
        empty.isHidden = scroll.isHidden || !headings.isEmpty
        if !scroll.isHidden { scheduleFollow() }
        if !showsChat, summary.overview.running { summary.overview.stop() }
        if wasShowingNotes != showsNotes { onNotesVisibility?(showsNotes) }
    }

    var navigate: ((String) -> Void)?

    override func loadView() {
        let sidebar = InspectorSurface()
        tabs.setAccessibilityLabel(sidebarString("Inspector view"))
        #if compiler(>=6.4)
            if #available(macOS 27, *) { tabs.role = .tabs }
        #endif
        tabs.trackingMode = .selectOne
        tabs.segmentDistribution = .fillEqually
        // The split view owns the inspector width, even with a localized Notes count.
        tabs.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
        tabs.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        tabs.controlSize = .regular
        tabs.target = self
        tabs.action = #selector(changeTab)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("heading"))
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .sourceList
        table.headerView = nil
        table.backgroundColor = .clear
        table.setAccessibilityLabel(sidebarString("Outline"))
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(jumpToSelection)
        table.activateSelection = { [weak self] in self?.jumpToSelection() }
        table.relatedAction = { [weak self] row in
            guard let self, headings.indices.contains(row) else { return nil }
            return relatedForHeading?(headings[row].id)
        }
        scroll.documentView = table
        empty.textColor = .secondaryLabelColor
        for child in [scroll, empty, tabs] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: ReaderChrome.inset),
            tabs.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -ReaderChrome.inset),
            tabs.topAnchor.constraint(equalTo: sidebar.safeAreaLayoutGuide.topAnchor, constant: ReaderChrome.gap),
            tabs.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: ReaderChrome.gap),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -12),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 6),
        ])
        view = sidebar
        refreshTab()
    }

    func update(_ values: [ReaderHeading], selected: String? = nil, status: String? = nil) {
        _ = view
        selecting = true
        if headings != values {
            headings = values
            headingRows = Dictionary(values.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            table.reloadData()
        }
        empty.stringValue = status ?? localized("This document has no headings.")
        empty.isHidden = scroll.isHidden || !values.isEmpty
        selecting = false
        selectHeading(selected)
    }

    /// Follow the current revision, including the surviving pane of a deletion.
    /// Passive scrolling changes only the outline selection, never navigation history.
    func follow(_ reader: ReaderView) {
        follow(reader.textView) { [weak reader] in reader?.headingID(at: $0) }
    }

    func follow(_ text: NSTextView, headingID: @escaping (Int) -> String?) {
        guard let clip = text.enclosingScrollView?.contentView else { return }
        self.headingID = headingID
        if followedText !== text {
            let center = NotificationCenter.default
            if let previous = followedText?.enclosingScrollView?.contentView {
                center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: previous)
            }
            followedText = text
            clip.postsBoundsChangedNotifications = true
            center.addObserver(
                self, selector: #selector(scheduleFollow),
                name: NSView.boundsDidChangeNotification, object: clip)
        }
        // Keep explicit jumps to headings near the lower edge selected until
        // another scroll. A heading need not be the first visible line.
        lastBounds = table.selectedRow == -1 ? nil : clip.bounds
        scheduleFollow()
    }

    @objc private func scheduleFollow() {
        guard !followScheduled, !headings.isEmpty, !scroll.isHidden else { return }
        followScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            followScheduled = false
            followVisibleHeading()
        }
    }

    private func followVisibleHeading() {
        guard let text = followedText, let reader = text.enclosingScrollView, !scroll.isHidden, !headings.isEmpty,
            !reader.isHiddenOrHasHiddenAncestor, !view.isHiddenOrHasHiddenAncestor
        else { return }
        let bounds = reader.contentView.bounds
        guard bounds != lastBounds, bounds.height > 0 else { return }
        let visible = text.visibleRect
        guard !visible.isEmpty else { return }
        lastBounds = bounds
        let index: Int
        if visible.minY > 0, visible.maxY >= text.bounds.maxY - 1 {
            index = text.textStorage?.length ?? 0
        } else {
            // Hit-test near the top of the viewport. This uses the visible
            // layout only, even in a document with hundreds of headings.
            let origin = text.textContainerOrigin
            let point = NSPoint(x: origin.x + 1, y: visible.minY + min(visible.height / 4, origin.y + 10))
            index = text.characterIndexForInsertion(at: point)
        }
        if index != NSNotFound { selectHeading(headingID?(index)) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        scheduleFollow()
    }

    func selectHeading(_ id: String?) {
        selecting = true
        if let id, let row = headingRows[id] {
            if table.selectedRow != row {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        } else {
            table.deselectAll(nil)
        }
        selecting = false
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        headings.indices.contains(row) ? headings[row].title : nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { headings.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let heading = headings[row]
        let id = NSUserInterfaceItemIdentifier("contentsRow")
        let cell: HeadingCell
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? HeadingCell {
            cell = reused
        } else {
            cell = HeadingCell()
            cell.identifier = id
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingTail
            cell.addSubview(field)
            cell.textField = field
        }
        cell.indent = CGFloat(max(0, heading.level - 1)) * 9
        cell.textField?.font = .systemFont(
            ofSize: NSFont.systemFontSize,
            weight: heading.level == 1 ? .semibold : .regular)
        cell.textField?.stringValue = heading.title
        cell.setAccessibilityLabel(heading.title)
        cell.setAccessibilityHelp(String(format: sidebarString("Heading level %d"), heading.level))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Mouse clicks also send an action when the selected row is clicked again.
        if NSApp.currentEvent?.type != .leftMouseDown { jumpToSelection() }
    }

    @objc private func jumpToSelection() {
        guard !selecting else { return }
        let row = table.selectedRow
        if headings.indices.contains(row) {
            navigate?(headings[row].id)
            lastBounds = followedText?.enclosingScrollView?.contentView.bounds
        }
    }
}

@MainActor
final class SidebarTableView: NSTableView {
    var relatedAction: ((Int) -> (title: String, perform: () -> Void)?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = event.type == .keyDown ? selectedRow : row(at: convert(event.locationInWindow, from: nil))
        guard let action = relatedAction?(row) else { return super.menu(for: event) }
        let menu = NSMenu()
        let item = menu.addItem(withTitle: action.title, action: #selector(showRelated(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = action.perform
        return menu
    }

    @objc private func showRelated(_ item: NSMenuItem) {
        (item.representedObject as? () -> Void)?()
    }

    var activateSelection: (() -> Void)?
    var toggleSelection: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", let toggleSelection,
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        {
            if !event.isARepeat { toggleSelection() }
        } else if event.keyCode == 36 || event.keyCode == 76 {
            if !event.isARepeat { activateSelection?() }
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class HeadingCell: NSTableCellView {
    var indent: CGFloat = 0 { didSet { needsLayout = true } }

    override func layout() {
        super.layout()
        guard let field = textField else { return }
        let height = field.intrinsicContentSize.height
        let leading = min(indent, bounds.width * 0.3)
        field.frame = NSRect(
            x: leading, y: (bounds.height - height) / 2,
            width: max(0, bounds.width - leading - 4), height: height)
        toolTip = field.intrinsicContentSize.width > field.bounds.width ? field.stringValue : nil
    }
}
