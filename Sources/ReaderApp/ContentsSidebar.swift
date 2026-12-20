import AppKit
import ReaderRendering
import SwiftUI

/// Layout from the outside in. The width of a localized button in Notes
/// must never control the position of the inspector divider.
@MainActor
private final class NotesHost: NSView {
    override func layout() {
        super.layout()
        if !bounds.isEmpty, let content = subviews.first, content.frame != bounds { content.frame = bounds }
    }
}

@MainActor
final class ContentsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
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
    private let outlineTitle = NSTextField(labelWithString: sidebarString("Outline"))
    private let scroll = NSScrollView()
    private let tabs = NSSegmentedControl()
    private var usesCompactTabs = false
    private lazy var highlights = SummaryHost(rootView: ReviewSummaryPane(model: summary))
    private enum Tab { case outline, notes, summary, chat }
    private var choices: [Tab] = [.outline]
    private var navigation = Tab.outline
    private let notesHost = NotesHost()
    private var notesView: NSView?
    private var openNotes = 0
    private var changedSinceHandoff = false
    private(set) var showsNotes = false
    var onNotesVisibility: ((Bool) -> Void)?
    var onNavigationChange: (() -> Void)?
    private var chatView: NSView?
    private(set) var showsChat = false
    private let closeChat = NSButton()
    private var tabsTrailing: NSLayoutConstraint?
    var onChatVisibility: ((Bool) -> Void)?
    var onEndChat: (() -> Void)?

    func attachNotes(_ content: NSView) {
        guard content !== notesView else { return }
        _ = view
        notesView?.removeFromSuperview()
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
        guard showsChat else {
            content.removeFromSuperview()
            return
        }
        if content.superview == nil { mount(content) }
    }

    private func mount(_ content: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: scroll.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    func showChat() {
        guard chatView != nil else { return }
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

    @objc private func endChat() { onEndChat?() }

    var showsSummary: Bool { !showsChat && summary.input != nil && navigation == .summary }

    func updateSummary(_ input: SummaryInput?) {
        _ = view
        summary.update(input)
        refreshTab()
    }

    func showOutline() { showNavigation(.outline) }

    func showNotes() {
        guard notesView != nil else { return }
        showNavigation(.notes)
    }

    func showSummary() { showNavigation(.summary) }

    private func showNavigation(_ tab: Tab) {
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
        if tab == .chat { showChat() } else { showNavigation(tab) }
        onNavigationChange?()
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        if usesCompactTabs != shouldCompactTabs { updateTabLabels() }
    }

    // Keep room for localized tab titles, the open count and Chat's close button.
    private var shouldCompactTabs: Bool {
        let available = view.bounds.width - (showsChat ? 48 : 16)
        return available < 74 * CGFloat(choices.count) + (notesView == nil ? 0 : 20)
    }

    private func updateTabLabels() {
        usesCompactTabs = shouldCompactTabs
        if tabs.segmentCount != choices.count { tabs.segmentCount = choices.count }
        for (index, choice) in choices.enumerated() {
            let title: String
            let symbol: String
            var help: String?
            var compactLabel = ""
            switch choice {
            case .outline:
                title = sidebarString("Outline")
                symbol = "list.bullet"
            case .notes:
                if openNotes > 0 { compactLabel = openNotes > 99 ? "99+" : String(openNotes) }
                title = sidebarString("Notes") + (compactLabel.isEmpty ? "" : " " + compactLabel)
                symbol = changedSinceHandoff ? "text.bubble.fill" : "text.bubble"
                let count = String(format: workspaceNoteString("Open notes in this file: %ld"), openNotes)
                help = changedSinceHandoff ? count + "\n" + sidebarString("Files changed since handoff") : count
                tabs.setAccessibilityHelp(help)
            case .summary:
                title = summaryString("summary")
                symbol = "checklist"
            case .chat:
                title = assistantString("Chat")
                symbol = "sparkles"
            }
            let description = help ?? title
            let showIcon = usesCompactTabs || (choice == .notes && changedSinceHandoff)
            let label = usesCompactTabs ? compactLabel : title
            guard tabs.label(forSegment: index) != label || tabs.toolTip(forSegment: index) != description else {
                continue
            }
            let image = showIcon ? NSImage(systemSymbolName: symbol, accessibilityDescription: description) : nil
            tabs.setImage(image, forSegment: index)
            tabs.setLabel(label, forSegment: index)
            tabs.setToolTip(description, forSegment: index)
        }
    }

    private func refreshTab() {
        choices = [.outline]
        if !isEditingDocument {
            if notesView != nil { choices.append(.notes) }
            if summary.input != nil { choices.append(.summary) }
            if chatView != nil { choices.append(.chat) }
        }
        let selected = showsChat ? Tab.chat : (choices.contains(navigation) ? navigation : .outline)
        let wasShowingNotes = showsNotes
        showsNotes = selected == .notes
        notesHost.isHidden = !showsNotes
        notesView?.isHidden = !showsNotes
        outlineTitle.isHidden = choices.count > 1
        tabs.isHidden = choices.count == 1
        updateTabLabels()
        tabs.selectedSegment = choices.firstIndex(of: selected) ?? 0
        tabsTrailing?.constant = showsChat ? -40 : -8
        closeChat.isHidden = !showsChat
        updateChatLayout()
        scroll.isHidden = selected != .outline
        empty.isHidden = scroll.isHidden || !headings.isEmpty
        if !scroll.isHidden { scheduleFollow() }
        if showsSummary {
            if highlights.superview == nil {
                highlights.translatesAutoresizingMaskIntoConstraints = false
                highlights.sizingOptions = []
                view.addSubview(highlights)
                NSLayoutConstraint.activate([
                    highlights.topAnchor.constraint(equalTo: scroll.topAnchor),
                    highlights.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
                    highlights.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
                    highlights.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                ])
            }
            highlights.isHidden = false
            summary.load()
        } else if view.subviews.contains(where: { $0 is SummaryHost }) {
            highlights.isHidden = true
            if summary.overview.running { summary.overview.stop() }
        }
        if wasShowingNotes != showsNotes { onNotesVisibility?(showsNotes) }
    }

    var navigate: ((String) -> Void)?

    override func loadView() {
        let sidebar = NSView()
        tabs.setAccessibilityLabel(sidebarString("Inspector view"))
        tabs.segmentDistribution = .fillProportionally
        // The split view owns the inspector width, even while the segmented control swaps labels for icons.
        tabs.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
        tabs.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        tabs.controlSize = .small
        tabs.target = self
        tabs.action = #selector(changeTab)
        tabs.isHidden = true
        outlineTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        let separator = NSBox()
        separator.boxType = .separator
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
        scroll.documentView = table
        empty.textColor = .secondaryLabelColor
        let label = assistantString("Close Chat")
        closeChat.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: label)
        closeChat.toolTip = label
        closeChat.setAccessibilityLabel(label)
        closeChat.isBordered = false
        closeChat.isHidden = true
        closeChat.target = self
        closeChat.action = #selector(endChat)
        for child in [outlineTitle, separator, scroll, empty, tabs, closeChat] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        tabsTrailing = tabs.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -8)
        tabsTrailing?.isActive = true
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 8),
            closeChat.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -7),
            closeChat.centerYAnchor.constraint(equalTo: outlineTitle.centerYAnchor),
            closeChat.widthAnchor.constraint(equalToConstant: 24),
            closeChat.heightAnchor.constraint(equalToConstant: 24),
            tabs.centerYAnchor.constraint(equalTo: outlineTitle.centerYAnchor),
            outlineTitle.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            outlineTitle.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -12),
            outlineTitle.centerYAnchor.constraint(equalTo: sidebar.safeAreaLayoutGuide.topAnchor, constant: 18),
            separator.topAnchor.constraint(equalTo: sidebar.safeAreaLayoutGuide.topAnchor, constant: 35),
            separator.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -12),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 6)
        ])
        view = sidebar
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
        cell.textField?.font = .systemFont(ofSize: NSFont.systemFontSize,
                                           weight: heading.level == 1 ? .semibold : .regular)
        cell.textField?.stringValue = heading.title
        cell.toolTip = heading.title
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
    var activateSelection: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { activateSelection?() }
        else { super.keyDown(with: event) }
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
        field.frame = NSRect(x: leading, y: (bounds.height - height) / 2,
                             width: max(0, bounds.width - leading - 4), height: height)
    }
}
