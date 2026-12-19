import AppKit

func reviewControlsString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "ReviewControls")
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

    private let rendering = NSSegmentedControl()
    private let display = NSSegmentedControl()
    private let previous = NSButton()
    private let next = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private var compactBottom: NSLayoutConstraint?
    private var messageBottom: NSLayoutConstraint?
    private let disclosure = NSButton()
    private let table = ChangeListTableView()
    private let scroll = NSScrollView()
    private var changes: [String] = []
    private let list = NSPopover()
    private var currentChange: Int?

    override func loadView() {
        let root = ChangesAccessorySurface()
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

        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        status.setContentHuggingPriority(.required, for: .horizontal)

        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 3
        message.isHidden = true
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.setContentCompressionResistancePriority(.required, for: .vertical)

        let actions = NSStackView(views: [previous, next, disclosure])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 2
        actions.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [rendering, display, spacer, status, actions])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 6
        // Mode switches remain reachable even when labels or the available width change.
        for control in [rendering, display, actions] {
            bar.setVisibilityPriority(.mustHold, for: control)
        }

        configureChangeList()
        let separator = NSBox()
        separator.boxType = .separator
        for child in [bar, message, separator] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            message.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            message.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        compactBottom = separator.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4)
        messageBottom = separator.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 4)
        compactBottom?.isActive = true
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
        control.controlSize = .small
        control.segmentStyle = .roundRect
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
            control.setWidth(27, forSegment: index)
        }
        control.selectedSegment = 0
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func configureAction(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.toolTip = localized(label)
        button.setAccessibilityLabel(localized(label))
        button.target = self
        button.action = action
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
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
        table.rowHeight = 24
        table.setAccessibilityLabel(localized("changes.list"))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let controller = NSViewController()
        controller.view = scroll
        list.contentViewController = controller
        list.behavior = .transient
        list.delegate = self
        list.animates = false
    }

    func update(renderMode: RenderMode, displayMode: DisplayMode, current: Int?, changes: [String]) {
        _ = view
        let previousChanges = self.changes
        self.changes = changes
        currentChange = current.flatMap { changes.indices.contains($0) ? $0 : nil }
        rendering.selectedSegment = renderMode.rawValue
        rendering.isHidden = displayMode == .sideBySide
        display.selectedSegment = displayMode.rawValue
        rendering.isEnabled = true
        display.isEnabled = true
        setStatus(nil)
        if let position = currentChange {
            status.stringValue = String(format: localized("changes.position"), position + 1, changes.count)
            let description = String(format: localized("comparison.position"), position + 1, changes.count)
            status.setAccessibilityLabel(description)
            status.toolTip = description
        }
        previous.isEnabled = (currentChange ?? 0) > 0
        next.isEnabled = (currentChange ?? 0) + 1 < changes.count
        disclosure.isEnabled = !changes.isEmpty
        if changes.isEmpty { list.performClose(nil) }
        if previousChanges != changes { table.reloadData() }
        if let position = currentChange {
            table.selectRowIndexes(IndexSet(integer: position), byExtendingSelection: false)
            if list.isShown { table.scrollRowToVisible(position) }
        } else {
            table.deselectAll(nil)
        }
        if list.isShown { list.contentSize = preferredListSize }
    }

    func showLoading() {
        _ = view
        rendering.isEnabled = false
        display.isEnabled = false
        previous.isEnabled = false
        next.isEnabled = false
        disclosure.isEnabled = false
        list.performClose(nil)
        currentChange = nil
        changes.removeAll()
        table.reloadData()
        // The small counter cannot fit a localized loading sentence.
        setStatus(localized("comparison.loading"))
    }

    func setStatus(_ text: String?) {
        _ = view
        status.stringValue = ""
        status.setAccessibilityLabel(nil)
        status.toolTip = nil
        message.stringValue = text ?? ""
        message.toolTip = text
        if message.isHidden != (text == nil) {
            (text == nil ? messageBottom : compactBottom)?.isActive = false
            (text == nil ? compactBottom : messageBottom)?.isActive = true
            message.isHidden = text == nil
        }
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
        return label
    }

    private var preferredListSize: NSSize {
        let rowHeight = table.rowHeight + table.intercellSpacing.height
        return NSSize(width: min(390, max(240, view.bounds.width - 24)),
                      height: CGFloat(min(changes.count, 8)) * rowHeight + 8)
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
        list.contentSize = preferredListSize
        list.show(relativeTo: disclosure.bounds, of: disclosure, preferredEdge: .maxY)
        if let position = currentChange { table.scrollRowToVisible(position) }
        list.contentViewController?.view.window?.makeFirstResponder(table)
    }
}

private final class ChangesAccessorySurface: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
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
