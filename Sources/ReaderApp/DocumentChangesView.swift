import AppKit
import ReaderRendering

func reviewControlsString(_ key: String) -> String {
    localized(key, table: "ReviewControls")
}

/// Layout and change navigation stay in the shared bar. In split layout each
/// revision owns its rendering choice in the header above its document.
@MainActor
final class DocumentChangesView: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSPopoverDelegate {
    enum RenderMode: Int, CaseIterable {
        case rendered, raw

        var title: String {
            switch self {
            case .rendered: return reviewControlsString("reviewControls.rendered")
            case .raw: return reviewControlsString("reviewControls.raw")
            }
        }

        var symbol: String {
            switch self {
            case .rendered: return "doc.richtext"
            case .raw: return "chevron.left.forwardslash.chevron.right"
            }
        }
    }

    enum DisplayMode: Int, CaseIterable {
        case inline, sideBySide

        var title: String {
            switch self {
            case .inline: return reviewControlsString("reviewControls.inline")
            case .sideBySide: return reviewControlsString("reviewControls.sideBySide")
            }
        }

        var symbol: String {
            switch self {
            case .inline: return "rectangle"
            case .sideBySide: return "rectangle.split.2x1"
            }
        }
    }

    var onRenderModeChange: ((RenderMode) -> Void)?
    var onDisplayModeChange: ((DisplayMode) -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onSelectChange: ((Int) -> Void)?

    #if !APP_STORE
        var onCheckTogether: (() -> Void)? {
            didSet { together.isHidden = onCheckTogether == nil }
        }
        private lazy var together = NSButton(
            title: parallelString("together"), target: self, action: #selector(checkTogether))

        @objc private func checkTogether() {
            list.performClose(nil)
            onCheckTogether?()
        }
    #endif

    private let rendering = NSSegmentedControl()
    private let display = NSSegmentedControl()
    private let previous = ReaderActionButton()
    private let next = ReaderActionButton()
    private let progress = NSProgressIndicator.smallSpinner()
    private let status = NSTextField(labelWithString: "")
    private lazy var actions = NSStackView(views: [previous, next, disclosure])
    private let disclosure = ReaderActionButton()
    private let table = ChangeListTableView()
    private let scroll = NSScrollView()
    private var changes: [String] = []
    let list = NSPopover()
    private var currentChange: Int?

    override func loadView() {
        let root = NSView()
        root.clipsToBounds = true
        Self.configureRendering(rendering, target: self, action: #selector(renderModeChanged))
        Self.configureChoice(
            display, titles: DisplayMode.allCases.map(\.title),
            symbols: DisplayMode.allCases.map(\.symbol),
            label: reviewControlsString("reviewControls.layout"), target: self,
            action: #selector(displayModeChanged))
        configureAction(previous, symbol: "chevron.up", label: "changes.previous", action: #selector(goPrevious))
        configureAction(next, symbol: "chevron.down", label: "changes.next", action: #selector(goNext))
        disclosure.setButtonType(.pushOnPushOff)
        configureAction(disclosure, symbol: "list.bullet", label: "changes.list", action: #selector(toggleList))
        [previous, next, disclosure].forEach { $0.isEnabled = false }

        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 1
        status.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        status.setContentHuggingPriority(.required, for: .horizontal)

        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 2
        actions.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [rendering, display, spacer, progress, status, actions])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 4
        // Mode switches remain reachable even when labels or the available width change.
        for control in [rendering, display, status, actions] {
            bar.setVisibilityPriority(.mustHold, for: control)
        }

        configureChangeList()
        bar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
        ])
        view = root
    }

    static func configureRendering(
        _ control: NSSegmentedControl, revision: String? = nil, target: AnyObject, action: Selector
    ) {
        let label = reviewControlsString("reviewControls.rendering")
        configureChoice(
            control, titles: RenderMode.allCases.map(\.title), symbols: RenderMode.allCases.map(\.symbol),
            label: revision.map { $0 + " · " + label } ?? label, target: target, action: action)
    }

    private static func configureChoice(
        _ control: NSSegmentedControl, titles: [String], symbols: [String],
        label: String, target: AnyObject, action: Selector
    ) {
        control.segmentCount = titles.count
        control.trackingMode = .selectOne
        control.controlSize = .regular
        control.segmentStyle = .automatic
        control.segmentDistribution = .fillEqually
        control.target = target
        control.action = action
        control.setAccessibilityLabel(label)
        control.setAccessibilityHelp(titles.joined(separator: " / "))
        for index in titles.indices {
            let image = NSImage(systemSymbolName: symbols[index], accessibilityDescription: titles[index])
                ?? NSImage(systemSymbolName: "doc", accessibilityDescription: titles[index])
            control.setImage(image, forSegment: index)
            control.setImageScaling(.scaleNone, forSegment: index)
            control.setToolTip(titles[index], forSegment: index)
            control.setWidth(ReaderChrome.actionSize, forSegment: index)
        }
        control.selectedSegment = 0
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func configureAction(_ button: NSButton, symbol: String, label: String, action: Selector) {
        ReaderChrome.configureAction(button, title: localized(label), symbol: symbol)
        button.target = self
        button.action = action
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            button.heightAnchor.constraint(equalTo: button.widthAnchor),
        ])
    }

    private func configureChangeList() {
        let column = NSTableColumn(identifier: .init("change"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(selectChange)
        table.activateSelection = { [weak self] in self?.selectChange() }
        table.style = .inset
        table.rowHeight = ReaderChrome.actionSize
        table.setAccessibilityLabel(localized("changes.list"))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let controller = NSViewController()
        #if !APP_STORE
            together.isHidden = onCheckTogether == nil
            let stack = NSStackView(views: [scroll, together])
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = ReaderChrome.gap
            stack.edgeInsets.bottom = ReaderChrome.gap
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            controller.view = stack
        #else
            controller.view = scroll
        #endif
        list.contentViewController = controller
        list.behavior = .transient
        list.delegate = self
        list.animates = false
    }

    func update(renderMode: RenderMode, displayMode: DisplayMode, current: Int?, changes: [String]) {
        _ = view
        if self.changes != changes {
            self.changes = changes
            table.reloadData()
        }
        rendering.selectedSegment = renderMode.rawValue
        rendering.isHidden = displayMode == .sideBySide
        display.selectedSegment = displayMode.rawValue
        rendering.isEnabled = true
        display.isEnabled = true
        display.isHidden = false
        actions.isHidden = changes.isEmpty
        disclosure.isEnabled = !changes.isEmpty
        if changes.isEmpty { list.performClose(nil) }
        if list.isShown { sizeChangeList() }
        select(current)
    }

    /// Stepping through a comparison only changes its position. The title
    /// list and rendering choices belong to the already loaded revision.
    func select(_ current: Int?) {
        currentChange = current.flatMap { changes.indices.contains($0) ? $0 : nil }
        if let position = currentChange {
            setStatus(
                String(format: localized("changes.position"), position + 1, changes.count),
                detail: String(format: localized("comparison.position"), position + 1, changes.count))
            status.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        } else {
            setStatus(nil)
        }
        previous.isEnabled = (currentChange ?? 0) > 0
        next.isEnabled = (currentChange ?? 0) + 1 < changes.count
        if let position = currentChange {
            // Let keyboard and VoiceOver users identify the current passage
            // and the adjacent destinations without opening the whole list.
            status.setAccessibilityHelp(changes[position])
            if previous.isEnabled { previous.setAccessibilityHelp(changes[position - 1]) }
            if next.isEnabled { next.setAccessibilityHelp(changes[position + 1]) }
            if table.selectedRow != position {
                table.selectRowIndexes(IndexSet(integer: position), byExtendingSelection: false)
            }
            if list.isShown { table.scrollRowToVisible(position) }
        } else if table.selectedRow != -1 {
            table.deselectAll(nil)
        }
    }

    func showLoading() {
        clear(message: localized("comparison.loading"))
        progress.indicate(status.stringValue)
    }

    func clear(message: String? = nil) {
        _ = view
        rendering.isEnabled = false
        display.isEnabled = false
        rendering.isHidden = true
        display.isHidden = true
        actions.isHidden = true
        previous.isEnabled = false
        next.isEnabled = false
        disclosure.isEnabled = false
        list.performClose(nil)
        currentChange = nil
        if !changes.isEmpty {
            changes.removeAll()
            table.reloadData()
        }
        setStatus(message)
    }

    func setStatus(_ text: String?, detail: String? = nil) {
        _ = view
        progress.indicate(nil)
        status.font = .systemFont(ofSize: 12)
        status.stringValue = text ?? ""
        status.setAccessibilityLabel(detail ?? text)
        status.setAccessibilityHelp(nil)
        previous.setAccessibilityHelp(nil)
        next.setAccessibilityHelp(nil)
        status.toolTip = detail ?? text
    }

    func numberOfRows(in tableView: NSTableView) -> Int { changes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let title = changes[row]
        let label = NSTextField(labelWithString: title)
        label.toolTip = title
        label.lineBreakMode = .byTruncatingTail
        if let separator = title.range(of: " · ") {
            let text = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12)])
            text.addAttributes([.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor],
                               range: NSRange(title.startIndex..<separator.lowerBound, in: title))
            label.attributedStringValue = text
        } else {
            label.font = .systemFont(ofSize: 12)
        }
        let cell = NSTableCellView()
        cell.textField = label
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
        ])
        return cell
    }

    private func sizeChangeList() {
        let rowHeight = table.rowHeight + table.intercellSpacing.height
        var height = CGFloat(min(changes.count, 8)) * rowHeight + 8
        #if !APP_STORE
            if !together.isHidden { height += together.fittingSize.height + 2 * ReaderChrome.gap }
        #endif
        // AppKit consults the controller again when the popover opens.
        // The scroll view itself has no intrinsic height.
        let size = NSSize(width: min(390, max(240, view.bounds.width - 24)), height: height)
        list.contentViewController?.preferredContentSize = size
        list.contentSize = size
    }

    func popoverDidClose(_ notification: Notification) {
        disclosure.state = .off
    }

    @objc private func renderModeChanged() {
        guard let mode = RenderMode(rawValue: rendering.selectedSegment) else { return }
        onRenderModeChange?(mode)
    }

    @objc private func displayModeChanged() {
        guard let mode = DisplayMode(rawValue: display.selectedSegment) else { return }
        onDisplayModeChange?(mode)
    }

    @objc private func goPrevious() { onPrevious?() }
    @objc private func goNext() { onNext?() }

    @objc private func selectChange() {
        let row = table.selectedRow
        guard changes.indices.contains(row) else { return }
        list.performClose(nil)
        onSelectChange?(row)
    }

    @objc private func toggleList() {
        guard !changes.isEmpty else { return }
        if list.isShown {
            list.performClose(nil)
            return
        }
        sizeChangeList()
        list.show(relativeTo: disclosure.bounds, of: disclosure, preferredEdge: .maxY)
        // A dismissed keyboard preview is not a navigation.
        select(currentChange)
        list.contentViewController?.view.window?.makeFirstResponder(table)
    }
}

private final class ChangeListTableView: NSTableView {
    var activateSelection: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}" {
            activateSelection?()
        } else {
            super.keyDown(with: event)
        }
    }
}
