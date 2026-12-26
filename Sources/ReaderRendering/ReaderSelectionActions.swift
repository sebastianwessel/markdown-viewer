import AppKit

/// The host owns the meaning of a comment, how to start it, and which selections are safe to annotate.
@MainActor
public struct ReaderSelectionActions {
    let commentTitle: String
    let autoCompose: Bool
    let askAssistant: (title: String, perform: () -> Void)?
    let comment: (() -> Void)?

    public init(askAssistant: (title: String, perform: () -> Void)?) {
        self.commentTitle = ""
        self.autoCompose = false
        self.askAssistant = askAssistant
        self.comment = nil
    }

    public init(
        commentTitle: String, autoCompose: Bool = false,
        askAssistant: (title: String, perform: () -> Void)? = nil,
        comment: @escaping () -> Void
    ) {
        self.commentTitle = commentTitle
        self.autoCompose = autoCompose
        self.askAssistant = askAssistant
        self.comment = comment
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

    func selectionRects(for range: NSRange, clippedTo visibleArea: NSRect? = nil) -> [NSRect] {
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
        let visible = visibleArea ?? textView.visibleRect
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
        let visible = SelectionPlacement.visibleArea(in: textView)
        let rects = selectionRects(for: range, clippedTo: visible)
        guard let anchor = rects.nearest(to: pointer) else { return }
        if actions.autoCompose, let comment = actions.comment {
            comment()
            return
        }
        let available = commands(actions)
        guard !available.isEmpty else { return }
        let toolbar = SelectionToolbar(commands: available, reader: self)
        guard toolbar.position(near: anchor, pointer: pointer, selection: rects, in: visible) else {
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
        guard selectedPassageRange != nil, let comment = selectionActions?()?.comment else { return false }
        dismissSelectionActions()
        comment()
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
        if let focus = window?.firstResponder as? NSButton, toolbar.buttons.contains(focus) {
            window?.makeFirstResponder(textView)
        }
        toolbar.removeFromSuperview()
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        if let selectionToolbar, selectedPassageRange != selectionToolbar.selection { dismissSelectionActions() }
    }

    fileprivate struct Command {
        enum Kind: Int { case comment, assistant, related, history, conflict }
        let kind: Kind
        let title: String
        let symbol: String
        let perform: () -> Void
    }

    /// Keep a stable identity when an optional action disappears while the menu or bar is open.
    fileprivate func commands(_ actions: ReaderSelectionActions, includeHistory: Bool = false) -> [Command] {
        var items = [Command]()
        if let comment = actions.comment {
            items.append(Command(kind: .comment, title: actions.commentTitle, symbol: "text.bubble", perform: comment))
        }
        if includeHistory, let history = selectionHistory?() {
            items.append(
                Command(
                    kind: .history, title: history.title, symbol: "clock.arrow.circlepath", perform: history.perform))
        }
        if let related = selectionRelated?() {
            items.insert(
                Command(kind: .related, title: related.title, symbol: "safari", perform: related.perform), at: 0)
        }
        if let conflict = selectionConflict?() {
            items.insert(
                Command(
                    kind: .conflict, title: conflict.title, symbol: "arrow.triangle.branch", perform: conflict.perform),
                at: 0)
        }
        if let ask = actions.askAssistant {
            items.append(Command(kind: .assistant, title: ask.title, symbol: "sparkles", perform: ask.perform))
        }
        return items
    }

    private struct MenuSelection {
        let range: NSRange
        let command: Command
    }

    fileprivate func invoke(_ command: Command, for range: NSRange) {
        guard selectedPassageRange == range, let actions = selectionActions?(),
            commands(actions, includeHistory: command.kind == .history).contains(where: { $0.kind == command.kind })
        else { return }
        command.perform()
    }

    func selectionMenu(addingTo menu: NSMenu?, at point: NSPoint) -> NSMenu? {
        dismissSelectionActions()
        guard let range = selectedPassageRange, let actions = selectionActions?(),
            selectionRects(for: range).contains(where: { $0.contains(point) })
        else { return menu }
        let available = commands(actions, includeHistory: true)
        guard !available.isEmpty else { return menu }
        let result = (menu?.copy() as? NSMenu) ?? NSMenu()
        if result.numberOfItems > 0 { result.insertItem(.separator(), at: 0) }
        for (index, command) in available.enumerated() {
            let item = NSMenuItem(title: command.title, action: #selector(useSelectionMenu(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
            item.target = self
            if command.kind == .related { item.toolTip = selectionRelatedHelp }
            item.representedObject = MenuSelection(range: range, command: command)
            result.insertItem(item, at: index)
        }
        return result
    }

    @objc private func useSelectionMenu(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? MenuSelection else { return }
        invoke(selection.command, for: selection.range)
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
    private let commands: [ReaderView.Command]
    private weak var reader: ReaderView?
    private var monitor: Any?

    fileprivate init(commands: [ReaderView.Command], reader: ReaderView) {
        self.reader = reader
        viewport = reader.contentView.bounds
        selection = reader.textView.selectedRange()
        self.commands = commands
        buttons = commands.map { _ in ReaderActionButton() }
        super.init(frame: .zero)
        let content = NSView()
        let background = ReaderChrome.glass(around: content)
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        for (index, button) in buttons.enumerated() {
            let command = commands[index]
            ReaderChrome.configureAction(button, title: command.title, symbol: command.symbol)
            button.title = command.title
            if command.kind == .related, let help = reader.selectionRelatedHelp {
                button.toolTip = help
                button.setAccessibilityHelp(help)
            }
            button.setAccessibilityParent(reader)
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.contentTintColor = index == 0 ? .controlAccentColor : .labelColor
            button.imagePosition = .imageLeading
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            button.target = self
            button.action = #selector(activate(_:))
            content.addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    func position(near anchor: NSRect, pointer: NSPoint?, selection: [NSRect], in viewport: NSRect) -> Bool {
        let gap: CGFloat = 2
        let padding = 8 + CGFloat(buttons.count - 1) * gap
        let minimum = padding + CGFloat(buttons.count) * ReaderChrome.actionSize
        let margin = min(5, max(0, floor((viewport.width - minimum) / 2)))
        let area = viewport.insetBy(dx: margin, dy: 5)
        let compact = min(32, floor((area.width - padding) / CGFloat(buttons.count)))
        guard compact >= ReaderChrome.actionSize else { return false }
        var widths = buttons.map { max(compact, ceil($0.fittingSize.width) + 8) }
        // Keep the leading action labeled as long as possible. Compact a secondary
        // action only if that buys a clear view of the surrounding text.
        guard let text = reader?.textView else { return false }
        let placement = SelectionPlacement(
            text: text, area: area, anchor: anchor, selection: selection, pointer: pointer)
        let priority = commands.indices.sorted { commands[$0].kind.rawValue < commands[$1].kind.rawValue }
        var fallback: (frame: NSRect, widths: [CGFloat], fit: SelectionPlacement.Fit)?
        for step in 0...buttons.count {
            if step > 0 { widths[priority[step - 1]] = compact }
            let size = NSSize(width: widths.reduce(padding, +), height: ReaderChrome.actionSize + 8)
            guard let result = placement.frame(for: size) else { continue }
            if fallback.map({ result.fit.rawValue > $0.fit.rawValue }) ?? true {
                fallback = (result.frame, widths, result.fit)
            }
            if result.fit == .anchored { break }
        }
        guard let layout = fallback else { return false }
        frame = layout.frame
        var offset: CGFloat = 4
        for (index, button) in buttons.enumerated() {
            let width = layout.widths[index]
            if width == compact { button.imagePosition = .imageOnly }
            let x = text.userInterfaceLayoutDirection == .rightToLeft ? frame.width - offset - width : offset
            button.frame = NSRect(x: x, y: 4, width: width, height: frame.height - 8)
            offset += width + gap
        }
        return true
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
            guard let self, event.window === self.window else { return event }
            if event.type == .keyDown {
                if self.handleKey(event) { return nil }
                self.dismiss()
                return event
            }
            if self.bounds.contains(self.convert(event.locationInWindow, from: nil)) { return event }
            // Let the toolbar consume this selection before focus moves to the menu.
            if event.type == .leftMouseDown, let window = self.window,
                event.locationInWindow.y >= window.contentLayoutRect.maxY
            {
                return event
            }
            self.dismiss()
            return event
        }
    }

    /// The bar follows a pointer selection. Never intercept Tab in an unrelated
    /// control or move focus just because the user selected text with the keyboard.
    func handleKey(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let reader, reader.selectionToolbar === self,
            event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        else { return false }
        let focus = window.firstResponder
        let current = buttons.firstIndex { $0 === focus }
        guard focus === reader.textView || current != nil else { return false }
        switch event.keyCode {
        case 53:  // Escape
            dismiss()
        case 48:  // Tab
            let reverse = event.modifierFlags.contains(.shift)
            let next = current.map { $0 + (reverse ? -1 : 1) } ?? (reverse ? buttons.count - 1 : 0)
            if buttons.indices.contains(next) {
                return window.makeFirstResponder(buttons[next])
            }
            dismiss()
        case 36, 49, 76:  // Return, Space, keypad Enter
            guard let current else { return false }
            buttons[current].performClick(nil)
        default:
            return false
        }
        return true
    }

    @objc private func dismiss() { reader?.dismissSelectionActions() }

    @objc private func activate(_ sender: NSButton) {
        guard let reader, reader.selectionToolbar === self else { return }
        dismiss()
        guard let index = buttons.firstIndex(of: sender) else { return }
        reader.invoke(commands[index], for: selection)
    }
}
