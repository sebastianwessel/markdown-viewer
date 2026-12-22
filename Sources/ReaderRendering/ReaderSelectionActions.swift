import AppKit

/// The host owns the meaning of a comment, how to start it, and which selections are safe to annotate.
@MainActor
public struct ReaderSelectionActions {
    let commentTitle: String
    let highlightTitle: String
    let autoCompose: Bool
    let comment: () -> Void
    let highlight: () -> Void

    public init(
        commentTitle: String, highlightTitle: String, autoCompose: Bool = false,
        comment: @escaping () -> Void, highlight: @escaping () -> Void
    ) {
        self.commentTitle = commentTitle
        self.highlightTitle = highlightTitle
        self.autoCompose = autoCompose
        self.comment = comment
        self.highlight = highlight
    }
}

extension ReaderView {
    /// A visible part of a passage, in textView coordinates. Prefer the selected
    /// line nearest the pointer so dragging upwards works just like dragging down.
    public func selectionAnchorRect(for range: NSRange) -> NSRect? {
        selectionRects(for: range).nearest(to: textView.selectedRange() == range ? pointer : nil)
    }

    private var pointer: NSPoint? {
        guard let window else { return nil }
        return textView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    }

    func selectionRects(for range: NSRange) -> [NSRect] {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
            let length = textView.textStorage?.length,
            range.location >= 0, range.location < length, range.length > 0, range.length <= length - range.location,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            var span = NSTextRange(location: start, end: end)
        else { return [] }
        // Never ask TextKit to lay out an entire long document for Select All.
        if let viewport = layout.textViewportLayoutController.viewportRange {
            guard let clipped = span.intersection(viewport) else { return [] }
            span = clipped
        }
        let visible = textView.visibleRect
        let origin = textView.textContainerOrigin
        var rects: [NSRect] = []
        layout.enumerateTextSegments(in: span, type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
            let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
            if rect.minY > visible.maxY { return false }
            let clip = rect.intersection(visible)
            if !clip.isEmpty { rects.append(clip) }
            return true
        }
        return rects
    }

    /// A comment has exactly one continuous anchor. Menus, keyboard shortcuts
    /// and pointer actions must agree even when AppKit holds multiple ranges.
    public var selectedPassageRange: NSRange? {
        let selection = textView.selectedRange()
        let text = textView.string as NSString
        guard textView.selectedRanges.count == 1, selection.length > 0, selection.location >= 0,
            selection.location < text.length, selection.length <= text.length - selection.location,
            text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: selection)
                .location != NSNotFound
        else { return nil }
        return selection
    }

    /// Called only by the text view when the pointer gesture finishes. Programmatic
    /// changes (Find, navigation, restoring a note) and keyboard selection stay quiet.
    func finishSelection() {
        dismissSelectionActions()
        guard let range = selectedPassageRange, let actions = selectionActions?(),
            !textView.isHiddenOrHasHiddenAncestor,
            let window, window.attachedSheet == nil, window.firstResponder === textView
        else { return }
        let rects = selectionRects(for: range)
        guard let anchor = rects.nearest(to: pointer) else { return }
        if actions.autoCompose {
            actions.comment()
            return
        }
        let toolbar = SelectionToolbar(actions: actions, reader: self)
        guard toolbar.position(near: anchor, pointer: pointer, selection: rects, in: textView.visibleRect) else {
            return
        }
        selectionToolbar = toolbar
        textView.addSubview(toolbar)
        toolbar.layoutSubtreeIfNeeded()
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// Explicit commands such as a comparison connector can select the
    /// exact passage and invoke the same action as the contextual toolbar.
    @discardableResult
    public func commentOnSelection() -> Bool {
        guard selectedPassageRange != nil, let actions = selectionActions?() else { return false }
        dismissSelectionActions()
        actions.comment()
        return true
    }

    /// Only a live pointer selection may be picked up by a newly chosen mode.
    /// The returned action rechecks the passage and its source when invoked.
    public var pendingSelectionComment: (() -> Void)? {
        guard let selectionToolbar, selectionToolbar.selection == selectedPassageRange else { return nil }
        return selectionActions?()?.comment
    }

    public func dismissSelectionActions() {
        guard let toolbar = selectionToolbar else { return }
        selectionToolbar = nil
        toolbar.removeFromSuperview()
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        if let selectionToolbar, selectedPassageRange != selectionToolbar.selection { dismissSelectionActions() }
    }

    private struct MenuSelection {
        let range: NSRange
        let perform: () -> Void
    }

    func selectionMenu(addingTo menu: NSMenu?, at point: NSPoint) -> NSMenu? {
        dismissSelectionActions()
        guard let range = selectedPassageRange, let actions = selectionActions?(),
            selectionRects(for: range).contains(where: { $0.contains(point) })
        else { return menu }
        let result = (menu?.copy() as? NSMenu) ?? NSMenu()
        if result.numberOfItems > 0 { result.insertItem(.separator(), at: 0) }
        for (index, label) in [actions.commentTitle, actions.highlightTitle].enumerated() {
            let item = NSMenuItem(title: label, action: #selector(useSelectionMenu(_:)), keyEquivalent: "")
            item.image = NSImage(
                systemSymbolName: index == 0 ? "text.bubble" : "highlighter", accessibilityDescription: nil)
            item.target = self
            // Preserve the host’s document-generation guard while the menu tracks.
            item.representedObject = MenuSelection(
                range: range, perform: index == 0 ? actions.comment : actions.highlight)
            result.insertItem(item, at: index)
        }
        if let related = selectionRelated?() {
            let item = NSMenuItem(title: related.title, action: #selector(useSelectionMenu(_:)), keyEquivalent: "")
            item.image = NSImage(
                systemSymbolName: "point.3.connected.trianglepath.dotted", accessibilityDescription: nil)
            item.target = self
            item.representedObject = MenuSelection(range: range, perform: related.perform)
            result.insertItem(item, at: 2)
        }
        if let history = selectionHistory?() {
            let item = NSMenuItem(title: history.title, action: #selector(useSelectionMenu(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
            item.target = self
            item.representedObject = MenuSelection(range: range, perform: history.perform)
            result.insertItem(item, at: 2)
        }
        return result
    }

    @objc private func useSelectionMenu(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? MenuSelection,
            selectedPassageRange == command.range, selectionActions?() != nil
        else { return }
        command.perform()
    }
}

extension Array where Element == NSRect {
    fileprivate func nearest(to point: NSPoint?) -> NSRect? {
        guard let point else { return first }
        func distance(_ rect: NSRect) -> CGFloat {
            hypot(
                Swift.max(rect.minX - point.x, 0, point.x - rect.maxX),
                Swift.max(rect.minY - point.y, 0, point.y - rect.maxY))
        }
        return self.min { distance($0) < distance($1) }
    }
}

@MainActor
final class SelectionToolbar: NSView {
    let viewport: NSRect
    let selection: NSRange
    let buttons: [NSButton]
    private weak var reader: ReaderView?
    private var monitor: Any?

    init(actions: ReaderSelectionActions, reader: ReaderView) {
        self.reader = reader
        viewport = reader.contentView.bounds
        selection = reader.textView.selectedRange()
        buttons = [NSButton(), NSButton()]
        super.init(frame: .zero)
        let content = NSView()
        let background = ReaderChrome.glass(around: content)
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        for (index, button) in buttons.enumerated() {
            let title = index == 0 ? actions.commentTitle : actions.highlightTitle
            let symbol = index == 0 ? "text.bubble" : "highlighter"
            button.title = title
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setAccessibilityParent(reader)
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.contentTintColor = index == 0 ? .controlAccentColor : .labelColor
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.target = self
            button.action = #selector(activate(_:))
            content.addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    func position(near anchor: NSRect, pointer: NSPoint?, selection: [NSRect], in viewport: NSRect) -> Bool {
        let area = viewport.insetBy(dx: 5, dy: 5)
        var widths = buttons.map { max(32, ceil($0.fittingSize.width) + 10) }
        for index in buttons.indices.reversed() where widths.reduce(10, +) > area.width {
            buttons[index].imagePosition = .imageOnly
            widths[index] = 32
        }
        let width = widths.reduce(10, +)
        let height: CGFloat = ReaderChrome.actionSize + 8
        guard area.width >= width, area.height >= height else { return false }
        let center = min(max(pointer?.x ?? anchor.midX, anchor.minX), anchor.maxX)
        let x = min(max(area.minX, center - width / 2), area.maxX - width)
        // Long selections can start at the top or finish at the foot of the
        // viewport. Try the opposite edge and then either side of the endpoint.
        let above = selection.reduce(anchor.minY) { min($0, $1.minY) }
        let below = selection.reduce(anchor.maxY) { max($0, $1.maxY) }
        let aligned = min(max(area.minY, anchor.midY - height / 2), area.maxY - height)
        let origins = [
            (x, anchor.minY - height - 6), (x, anchor.maxY + 6),
            (x, above - height - 6), (x, below + 6),
            (anchor.maxX + 8, aligned), (anchor.minX - width - 8, aligned),
        ]
        for (left, top) in origins {
            let candidate = NSRect(x: left.rounded(), y: top.rounded(), width: width, height: height)
            guard area.contains(candidate), !selection.contains(where: { $0.intersects(candidate) }) else { continue }
            frame = candidate
            var offset: CGFloat = 4
            for (index, button) in buttons.enumerated() {
                button.frame = NSRect(x: offset, y: 4, width: widths[index], height: height - 8)
                offset += widths[index] + 2
            }
            return true
        }
        return false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        let notifications = [
            NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification, NSWindow.willCloseNotification,
        ]
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let window {
            for name in notifications { NotificationCenter.default.removeObserver(self, name: name, object: window) }
        }
        super.viewWillMove(toWindow: newWindow)
        guard let newWindow else { return }
        for name in notifications {
            NotificationCenter.default.addObserver(self, selector: #selector(dismiss), name: name, object: newWindow)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown,
        ]) { [weak self] event in
            guard let self else { return event }
            if event.type != .keyDown && event.window === self.window
                && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            {
                return event
            }
            // Let the toolbar consume this selection before focus moves to the menu.
            if event.type == .leftMouseDown, let window = self.window, event.window === window,
                event.locationInWindow.y >= window.contentLayoutRect.maxY
            {
                return event
            }
            self.dismiss()
            return event.type == .keyDown && event.keyCode == 53 ? nil : event
        }
    }

    @objc private func dismiss() { reader?.dismissSelectionActions() }

    @objc private func activate(_ sender: NSButton) {
        guard let reader, reader.selectionToolbar === self else { return }
        dismiss()
        guard reader.textView.selectedRange() == selection, let actions = reader.selectionActions?() else { return }
        if sender === buttons.first { actions.comment() } else { actions.highlight() }
    }
}
