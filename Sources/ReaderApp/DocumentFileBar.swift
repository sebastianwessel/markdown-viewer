import AppKit
import ReaderRendering

/// Lives in the document split item. Its controls follow the current tab,
/// including unsaved Read and Compare projections of a draft.
@MainActor
final class DocumentFileBar: NSView {
    private static let choices: [ReaderDocumentMode] =
        ReaderDistribution.current.supportsExternalTools ? [.read, .edit, .compare] : [.read, .edit]
    let modes = picker(choices.map { ($0.title, $0.symbol) })
    let style = picker([
        (writingString("live"), "doc.richtext"), (writingString("source"), "chevron.left.forwardslash.chevron.right"),
    ])
    let undo = ReaderActionButton()
    let redo = ReaderActionButton()
    let format = ReaderActionButton()
    let insert = ReaderActionButton()
    let save = ReaderActionButton()
    let options = ReaderActionButton()
    let summary = ReaderActionButton()
    var showsSummary = false {
        didSet {
            guard oldValue != showsSummary else { return }
            summaryGroup.setVisible(showsSummary && writer == nil, in: self)
            needsLayout = true
        }
    }

    func updateSummary(ready: Bool, files: Bool) {
        let title =
            ready ? assistantString("Findings") : assistantString(files ? "Check Consistency" : "Analyze Document")
        guard title != summary.title else { return }
        summary.title = title
        summary.toolTip = title
        summary.setAccessibilityLabel(title)
        needsLayout = true
    }

    private let caption = FileCommandCaption()
    private var pointer: NSPoint?
    private var modeHints = ["", " (⇧⌘E)", " (⇧⌘D)"]
    private let modeGroup = Group()
    private let summaryGroup = Group()
    private let styleGroup = Group()
    private let tools = Group()
    private let saving = Group()
    private weak var writer: WritingWindow?
    var onVisibilityChange: (() -> Void)?

    /// One native glass surface per command group, with no background
    /// across the document. The common container is owned by ComparisonHeader.
    @MainActor private final class Group {
        let content = NSView()
        lazy var surface = ReaderChrome.glass(around: content, radius: 16)

        func setVisible(_ visible: Bool, in bar: DocumentFileBar) {
            ReaderChrome.setVisible(visible, surface: surface, in: bar)
        }

        func place(in bar: DocumentFileBar, leading: CGFloat, controls: [(NSControl, CGFloat)]) {
            let width = controls.reduce(CGFloat(8)) { $0 + $1.1 }
            surface.frame = bar.rect(leading: leading, width: width, in: bar.bounds.width)
            var offset: CGFloat = 4
            for (control, size) in controls {
                control.frame = bar.rect(leading: offset, width: size, in: width, height: ReaderChrome.actionSize)
                offset += size
            }
        }
    }

    private func rect(leading: CGFloat, width: CGFloat, in total: CGFloat, height: CGFloat = 32) -> NSRect {
        let x = userInterfaceLayoutDirection == .rightToLeft ? total - leading - width : leading
        return NSRect(x: x, y: (32 - height) / 2, width: width, height: height)
    }

    private static func picker(_ items: [(title: String, symbol: String)]) -> NSSegmentedControl {
        let picker = NSSegmentedControl()
        picker.segmentCount = items.count
        picker.trackingMode = .selectOne
        picker.segmentDistribution = .fillEqually
        for (index, item) in items.enumerated() {
            picker.setImage(
                NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title), forSegment: index)
        }
        return picker
    }

    private func configure(_ button: NSButton, title: String, symbol: String) {
        ReaderChrome.configureAction(button, title: title, symbol: symbol)
        button.toolTip = nil
    }

    init() {
        super.init(frame: .zero)
        isHidden = true
        addSubview(modeGroup.surface)
        for group in [styleGroup, tools, saving, summaryGroup] { group.surface.isHidden = true }
        modes.setAccessibilityLabel(guidanceString("Document view"))
        modeGroup.content.addSubview(modes)
        summary.title = assistantString("Analyze Document")
        ReaderChrome.configureAction(summary, title: summary.title, symbol: "text.document")
        summary.imagePosition = .imageLeading
        summary.contentTintColor = .controlAccentColor
        summary.lineBreakMode = .byTruncatingTail
        summaryGroup.content.addSubview(summary)
        style.setAccessibilityLabel(writingString("mode"))
        style.setAccessibilityHelp([writingString("liveHelp"), writingString("sourceHelp")].joined(separator: " "))
        styleGroup.content.addSubview(style)
        for (button, label, symbol) in [
            (undo, localized("Undo"), "arrow.uturn.backward"),
            (redo, localized("Redo"), "arrow.uturn.forward"),
            (format, writingString("format"), "textformat"),
            (insert, writingString("insert"), "plus.circle"),
        ] {
            configure(button, title: label, symbol: symbol)
            tools.content.addSubview(button)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
                owner: self))
        undo.action = #selector(WritingWindow.undoMarkdown(_:))
        redo.action = #selector(WritingWindow.redoMarkdown(_:))
        style.action = #selector(WritingWindow.toggleSource(_:))
        configure(
            options, title: writingString("save") + " · " + localized("More"), symbol: "chevron.down")
        saving.content.addSubview(save)
        saving.content.addSubview(options)
        for button in [format, insert, options] {
            button.target = self
            button.action = #selector(openMenu(_:))
        }
    }

    required init?(coder: NSCoder) { nil }

    func update(for reader: ReaderWindow, canEdit: @autoclosure () -> Bool) {
        let hide = reader.documentURL == nil && reader.writer == nil
        if isHidden != hide {
            isHidden = hide
            onVisibilityChange?()
        }
        guard !hide else { return }
        summary.target = reader
        summary.action = #selector(ReaderWindow.showDocumentSummary)
        modes.target = reader
        modes.action = #selector(ReaderWindow.toggleChanges(_:))
        for (index, choice) in Self.choices.enumerated() {
            let available: Bool
            switch choice {
            case .read:
                available = true
            case .edit:
                available = reader.writer != nil || canEdit()
                modeHints[index] =
                    available ? " (⇧⌘E)" : reader.comparison.isActive ? "\n" + writingString("snapshotHelp") : ""
            case .compare:
                available = reader.canCompareDocument
                modeHints[index] = available ? " (⇧⌘D)" : "\n" + flowString("compareHint")
            }
            if modes.isEnabled(forSegment: index) != available { modes.setEnabled(available, forSegment: index) }
        }
        let selected = Self.choices.firstIndex(of: reader.mode) ?? 0
        if modes.selectedSegment != selected { modes.selectedSegment = selected }
        if writer !== reader.writer {
            writer = reader.writer
            for control in [undo, redo, style, save] as [NSControl] { control.target = writer }
        }
        summaryGroup.setVisible(writer == nil && showsSummary, in: self)
        let editing = writer?.mode == .edit
        for group in [styleGroup, tools] { group.setVisible(editing, in: self) }
        saving.setVisible(writer != nil, in: self)
        modes.isEnabled = writer?.canPerformCommands ?? true
        if let writer { updateDraft(writer) }
        needsLayout = true
    }

    func choice(in picker: NSSegmentedControl) -> ReaderDocumentMode? {
        let index = picker.selectedSegment
        guard picker === modes, !isHiddenOrHasHiddenAncestor, picker.isEnabled, Self.choices.indices.contains(index),
            picker.isEnabled(forSegment: index)
        else { return nil }
        return Self.choices[index]
    }

    func updateDraft(_ draft: WritingWindow) {
        guard writer === draft else { return }
        let enabled = draft.canPerformCommands
        modes.isEnabled = enabled
        style.isEnabled = enabled && !draft.largeDocument
        let segment = draft.live ? 0 : 1
        if style.selectedSegment != segment { style.selectedSegment = segment }
        undo.isEnabled = draft.canChangeHistory(redo: false)
        redo.isEnabled = draft.canChangeHistory(redo: true)
        format.isEnabled = enabled
        insert.isEnabled = enabled
        save.isEnabled = enabled
        options.isEnabled = enabled
        let primary = draft.hasChanges || draft.draft.fileURL == nil
        let action = primary ? #selector(WritingWindow.saveMarkdown(_:)) : #selector(WritingWindow.saveMarkdownAs(_:))
        guard save.action != action || options.isHidden == draft.hasChanges else { return }
        let title = writingString(primary ? "save" : "saveAs")
        let symbol = primary ? "square.and.arrow.down" : "square.and.arrow.down.on.square"
        configure(save, title: title, symbol: symbol)
        save.action = action
        save.contentTintColor = draft.hasChanges ? .controlAccentColor : nil
        options.isHidden = !draft.hasChanges
        needsLayout = true
    }

    func menu(for button: NSButton) -> NSMenu? {
        guard let writer, !isHiddenOrHasHiddenAncestor, writer.canPerformCommands else { return nil }
        if button === options { return writer.saveMenu() }
        guard writer.mode == .edit else { return nil }
        let commands = NSMenu()
        if insert.isHidden {
            for button in [undo, redo] {
                let name = button.accessibilityLabel() ?? ""
                let item = commands.addItem(withTitle: name, action: button.action, keyEquivalent: "")
                item.target = writer
                item.image = button.image
            }
            commands.addItem(.separator())
        }
        WritingWindow.addCommands(to: commands, insert: insert.isHidden ? nil : button === insert, target: writer)
        return commands
    }

    @objc private func openMenu(_ button: NSButton) {
        if button !== options, let writer { window?.makeFirstResponder(writer.editor) }
        let anchor = NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY)
        menu(for: button)?.popUp(positioning: nil, at: anchor, in: button)
    }

    private var size: CGFloat { ReaderChrome.actionSize }
    var modeWidth: CGFloat { CGFloat(modes.segmentCount) * size + 8 }

    override func layout() {
        super.layout()
        let gap = ReaderChrome.gap
        let width = bounds.width
        let editable = writer?.mode == .edit
        let saveWidth = options.isHidden ? size : size * 2
        // Reserve the split Save menu even on a clean page so the first
        // edit or Undo cannot move the formatting commands under the pointer.
        let reserved = writer == nil ? 0 : size * 2 + 8 + gap
        let modeBudget = width - 2 * gap - reserved
        // At minimum split width keep both presentation switches and
        // Save visible. The combined Edit menu still exposes every command.
        let editingBudget = modeBudget - modeWidth - 2 * (gap + 8)
        let compactTools = editingBudget < 6 * size
        modeGroup.place(in: self, leading: gap, controls: [(modes, modeWidth - 8)])
        guard writer != nil else {
            if showsSummary {
                let room = max(0, width - modeWidth - 3 * gap - 8)
                let buttonWidth = min(room, ceil(summary.intrinsicContentSize.width) + gap)
                summaryGroup.place(in: self, leading: gap * 2 + modeWidth, controls: [(summary, buttonWidth)])
            }
            return
        }
        if editable {
            styleGroup.place(in: self, leading: gap * 2 + modeWidth, controls: [(style, size * 2)])
            if insert.isHidden != compactTools {
                for control in [undo, redo, insert] { control.isHidden = compactTools }
                configure(
                    format,
                    title: compactTools ? localized("Edit") : writingString("format"),
                    symbol: compactTools ? "ellipsis" : "textformat")
            }
            let buttons = compactTools ? [format] : [undo, redo, format, insert]
            tools.place(in: self, leading: gap * 3 + modeWidth + size * 2 + 8, controls: buttons.map { ($0, size) })
        }
        saving.place(
            in: self, leading: width - gap - saveWidth - 8,
            controls: options.isHidden ? [(save, size)] : [(save, size), (options, size)])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        clearCaption()
        if let window {
            center.addObserver(
                self, selector: #selector(windowUpdated), name: NSWindow.didUpdateNotification, object: window)
            center.addObserver(
                self, selector: #selector(clearCaption), name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        clearCaption()
    }

    @objc private func clearCaption() {
        pointer = nil
        caption.removeFromSuperview()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        pointer = event.locationInWindow
        updateCaption()
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        updateCaption()
    }

    // Keyboard focus can move between segments without changing the selection.
    @objc private func windowUpdated() {
        if NSApp.currentEvent?.type == .keyDown { pointer = nil }
        if pointer != nil || window?.isKeyWindow == true { updateCaption() }
    }

    private func updateCaption() {
        guard let window, !isHiddenOrHasHiddenAncestor else { return clearCaption() }
        let focus = window.firstResponder as? NSControl
        guard pointer != nil || focus?.isDescendant(of: self) == true else { return caption.dismiss() }
        for control in [modes, style, undo, redo, format, insert, save, options] as [NSControl]
        where !control.isHiddenOrHasHiddenAncestor && control.isEnabled {
            guard pointer.map({ control.bounds.contains(control.convert($0, from: nil)) }) ?? (control === focus)
            else { continue }
            var frame = control.convert(control.bounds, to: nil)
            var title = control.accessibilityLabel() ?? ""
            if let picker = control as? NSSegmentedControl {
                // AppKit provides the actual segment hit regions,
                // including the mirrored positions in right-to-left languages.
                let cells = picker.cell?.accessibilityChildren() as? [NSAccessibilityProtocol] ?? []
                guard
                    let index = cells.firstIndex(where: { cell in
                        pointer.map { cell.accessibilityFrame().contains(window.convertPoint(toScreen: $0)) }
                            ?? cell.isAccessibilityFocused()
                    }), index < picker.segmentCount, picker !== modes || modeHints.indices.contains(index)
                else { break }
                frame = window.convertFromScreen(cells[index].accessibilityFrame())
                title = (cells[index].accessibilityLabel() ?? "") + (picker === modes ? modeHints[index] : " (⇧⌘R)")
            } else if control === undo {
                title += " (⌘Z)"
            } else if control === redo {
                title += " (⇧⌘Z)"
            } else if control === save {
                title += save.action == #selector(WritingWindow.saveMarkdownAs(_:)) ? " (⇧⌘S)" : " (⌘S)"
            }
            guard let document = (modes.target as? ReaderWindow)?.comparison.view else { break }
            let anchor = NSPoint(x: frame.midX, y: convert(bounds, to: nil).minY - 5)
            return caption.show(title, below: document.convert(anchor, from: nil), in: document)
        }
        caption.dismiss()
    }
}
