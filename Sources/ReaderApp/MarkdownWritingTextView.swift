import AppKit
import ReaderRendering

@MainActor
final class MarkdownWritingTextView: NSTextView {
    enum Format: Equatable {
        case bold, italic, strike, code, bullet, task, quote, numbered, codeBlock
        case heading(Int)
        case footnote, details, divider, formula
        case inlineTag(String)
        case alert(GitHubAlert)
        case alertQuote, alertPlain
    }

    let blockPreviews = WritingBlockPreviews()
    let inlineControls = WritingInlineControls()

    override func viewWillDraw() {
        super.viewWillDraw()
        inlineControls.position(in: self)
    }
    var propertiesButton: DocumentHeaderButton?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        blockPreviews.update(in: self, recolor: true)
        style.refreshIllustrations(in: self)
    }

    override func layout() {
        super.layout()
        blockPreviews.position(in: self)
        inlineControls.position(in: self)
        positionProperties()
    }

    override func scrollToEndOfDocument(_ sender: Any?) {
        super.scrollToEndOfDocument(sender)
        // TextKit's End command can include space beyond the last line even
        // after the clip view constrains its bounds. Read ends at the paper
        // edge. Use that same limit here, leaving trackpad elasticity alone.
        guard let scroll = enclosingScrollView, scroll.documentView === self else { return }
        let clip = scroll.contentView
        let lastOrigin = max(-scroll.contentInsets.top, frame.maxY + scroll.contentInsets.bottom - clip.bounds.height)
        guard clip.bounds.minY > lastOrigin else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: lastOrigin))
        scroll.reflectScrolledClipView(clip)
    }

    var preferredLive = true
    var live: Bool { preferredLive && !largeDocument }
    var largeDocument = false
    var styling = false
    var style = MarkdownWritingStyle()
    var movesBetweenFields = false
    var onFocusChange: ((Bool) -> Void)?
    var onInsert: ((MarkdownInsertController.Kind, NSRange) -> Void)?
    private weak var validatedStorage: NSTextStorage?
    private var menuInput: MarkdownWritingInput?

    // AppKit asks about each menu item separately. Invalidate at the storage
    // boundary, including same-length replacements, undo and draft switches.
    var validationInput: MarkdownWritingInput {
        if let storage = textStorage, storage !== validatedStorage {
            let center = NotificationCenter.default
            let event = NSTextStorage.didProcessEditingNotification
            if let validatedStorage { center.removeObserver(self, name: event, object: validatedStorage) }
            center.addObserver(self, selector: #selector(invalidateMenuInput), name: event, object: storage)
            validatedStorage = storage
            menuInput = nil
        }
        let selection = selectedRange()
        if let menuInput, menuInput.selection == selection { return menuInput }
        let input = MarkdownWritingInput(source: string, selection: selection)
        menuInput = input
        return input
    }

    @objc private func invalidateMenuInput() {
        if validatedStorage?.editedMask.contains(.editedCharacters) == true { menuInput = nil }
    }

    private(set) var selectionBar: NSView?
    private var exploreCommand: (() -> Void)?
    private var selectionInteraction: PointerInteraction?

    override func mouseDown(with event: NSEvent) {
        dismissSelectionBar()
        super.mouseDown(with: event)
        showSelectionBar()
    }

    /// Like the reader's selection bar, appear only after a pointer selection.
    /// Keep the same action available in the keyboard and context menus.
    func showSelectionBar() {
        dismissSelectionBar()
        guard let window, window.firstResponder === self, window.attachedSheet == nil, trigger == nil,
            isEditable, !hasMarkedText(), selectedRanges.count == 1, selectedRange().length > 0
        else { return }
        let visible = SelectionPlacement.visibleArea(in: self).insetBy(dx: 6, dy: 6)
        var buttons = [NSButton]()
        func append(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
            let button = ReaderActionButton(title: title, target: self, action: action)
            ReaderChrome.configureAction(button, title: title, symbol: symbol)
            buttons.append(button)
            return button
        }
        let owner = window.windowController as? ReaderWindow
        let passages = owner?.writer?.editor === self ? owner?.relatedPassages : nil
        let command = passages?.selectionAction()
        if NSIntersectionRange(selectedRange(), style.header).length == 0, !validationInput.touchesFence {
            for (index, choice) in MarkdownWritingChooser.selectionFormats.enumerated() {
                append(choice.title, choice.symbol, #selector(formatSelection(_:))).tag = index
            }
            if let tasks = selectedTasks {
                _ = append(tasks.title, tasks.checked ? "square" : "checkmark.square", #selector(toggleSelection(_:)))
            }
        }
        if let command {
            let button = append(command.title, "safari", #selector(exploreSelection(_:)))
            if let help = passages?.selectionHelp {
                button.toolTip = help
                button.setAccessibilityHelp(help)
            }
            button.imagePosition = .imageLeading
            button.contentTintColor = .controlAccentColor
        }
        guard !buttons.isEmpty else { return }
        let side = ReaderChrome.actionSize
        let height = side + 8
        let content = NSView()
        var x: CGFloat = 4
        for button in buttons {
            var width = side
            if button.imagePosition == .imageLeading {
                let titled = ceil(button.fittingSize.width) + 10
                if x + titled + 4 <= visible.width { width = titled } else { button.imagePosition = .imageOnly }
            }
            button.frame = NSRect(x: x, y: 4, width: width, height: side)
            content.addSubview(button)
            x += width + 2
        }
        let width = x + 2
        guard width <= visible.width, let layout = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let viewport = visible.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let selected = NSIntersectionRange(selectedRange(), characters)
        guard selected.length > 0 else { return }
        let range = layout.glyphRange(forCharacterRange: selected, actualCharacterRange: nil)
        // Keep room beside short checklist labels. A full-width band forces
        // the bar on top of a heading even when the rest of the line is free.
        var rows = [NSRect]()
        layout.enumerateLineFragments(forGlyphRange: range) { _, used, _, line, _ in
            let part = NSIntersectionRange(line, range)
            let ink = layout.boundingRect(forGlyphRange: part, in: container).intersection(used)
            let rect = ink.offsetBy(dx: origin.x, dy: origin.y).intersection(visible)
            if !rect.isEmpty { rows.append(rect) }
        }
        guard let first = rows.first else { return }
        let placement = SelectionPlacement(text: self, area: visible, anchor: first, selection: rows)
        guard let frame = placement.frame(for: NSSize(width: width, height: height))?.frame else { return }
        content.frame.size = frame.size
        let action = ReaderChrome.glass(around: content, radius: height / 2)
        action.frame = frame
        addSubview(action)
        selectionBar = action
        exploreCommand = command?.perform
        // Scroller drags and divider changes can move the selection without
        // sending the editor a wheel event or changing the selected range.
        selectionInteraction = PointerInteraction(in: window, viewport: enclosingScrollView?.contentView) {
            [weak self] in self?.dismissSelectionBar()
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    @objc private func formatSelection(_ sender: NSButton) {
        guard let selectionBar, sender.isDescendant(of: selectionBar),
            case .format(let style) = MarkdownWritingChooser.selectionFormats[sender.tag].command
        else { return }
        dismissSelectionBar()
        format(style)
        showSelectionBar()
    }

    @objc private func toggleSelection(_ sender: NSButton) {
        guard let selectionBar, sender.isDescendant(of: selectionBar) else { return }
        dismissSelectionBar()
        toggleTask()
    }

    @objc private func exploreSelection(_ sender: NSButton) {
        guard let selectionBar, sender.isDescendant(of: selectionBar), let exploreCommand else { return }
        dismissSelectionBar()
        exploreCommand()
    }

    private func dismissSelectionBar() {
        selectionInteraction = nil
        selectionBar?.removeFromSuperview()
        selectionBar = nil
        exploreCommand = nil
    }

    @objc private func exploreFromMenu(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? () -> Void else { return }
        command()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        dismissSelectionBar()
        var standard = super.menu(for: event)
        if let item = blockPreviews.menuItem(at: convert(event.locationInWindow, from: nil), in: self) {
            standard = standard?.copy() as? NSMenu ?? NSMenu()
            if standard?.numberOfItems != 0 { standard?.insertItem(.separator(), at: 0) }
            standard?.insertItem(item, at: 0)
        }
        guard let owner = window?.windowController as? ReaderWindow, owner.writer?.editor === self,
            owner.writer?.mode == .edit, owner.writer?.canPerformCommands == true
        else { return standard }
        let command = selectedRange().length > 0 ? owner.relatedPassages.selectionAction() : nil
        guard command != nil || owner.canReviewImpact else { return standard }
        let result = (standard?.copy() as? NSMenu) ?? NSMenu()
        if result.numberOfItems > 0 { result.insertItem(.separator(), at: 0) }
        if owner.canReviewImpact {
            result.insertItem(
                withTitle: passageString("impact"), action: #selector(ReaderWindow.reviewImpact(_:)),
                keyEquivalent: "", at: 0
            ).target = owner
        }
        if let command {
            let item = result.insertItem(
                withTitle: command.title, action: #selector(exploreFromMenu(_:)),
                keyEquivalent: "", at: 0)
            item.target = self
            item.image = NSImage(systemSymbolName: "safari", accessibilityDescription: nil)
            item.representedObject = command.perform
            item.toolTip = owner.relatedPassages.selectionHelp
        }
        return result
    }

    var documentURL: URL? {
        didSet {
            guard documentURL != oldValue else { return }
            let expanded = style.expandHeader
            style = MarkdownWritingStyle()
            style.expandHeader = expanded
        }
    }
    weak var mediaReader: ReaderView?
    private var chooser: MarkdownWritingChooser?
    private var trigger: NSRange?
    // Typing a command name cannot change what is allowed at its slash.
    private var unavailable: Set<String> = []
    private var updatingQuery = false

    // TextKit moves temporary attributes along with edits without putting
    // completion state in the document, clipboard, or undo history.
    private static let closingMarker = NSAttributedString.Key("MarkdownClosingMarker")
    private var completion: (opening: String, range: NSRange)? {
        let start = selectedRange().upperBound
        var span = NSRange()
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1,
            let storage = textStorage, start < storage.length,
            let marker = layoutManager?.temporaryAttribute(
                Self.closingMarker, atCharacterIndex: start,
                longestEffectiveRange: &span, in: NSRange(start..<min(start + 2, storage.length))) as? String
        else { return nil }
        // Two successive wraps of the same selection form one Markdown delimiter.
        let opening = span.length == 2 && ["*", "_", "~"].contains(marker) ? marker + marker : marker
        let range = NSRange(location: start, length: min(opening.utf16.count, span.length))
        let closing = MarkdownWritingInput.pairs[opening] ?? opening
        guard storage.mutableString.substring(with: range) == closing.suffix(range.length) else { return nil }
        return (opening, range)
    }

    var pendingClosingMarker: NSRange? {
        selectedRange().length == 0 ? completion?.range : nil
    }

    private var emptyPair: NSRange? {
        guard selectedRange().length == 0, let (opening, range) = completion,
            range.length == opening.utf16.count, range.location >= range.length,
            (string as NSString).substring(with: NSRange((range.location - range.length)..<range.location)) == opening
        else { return nil }
        return NSRange((range.location - range.length)..<range.upperBound)
    }

    private func skip(_ range: NSRange) {
        layoutManager?.removeTemporaryAttribute(Self.closingMarker, forCharacterRange: range)
        setSelectedRange(NSRange(location: range.upperBound, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    var emptyHint = "" {
        didSet {
            setAccessibilityPlaceholderValue(emptyHint)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Folded glyphs must stay legible above TextKit's selection fill.
        MarkdownWritingBlocks.draw(in: self, dirty: dirtyRect)
        guard string.isEmpty, !emptyHint.isEmpty, !hasMarkedText(),
            let font = typingAttributes[.font] as? NSFont
        else { return }
        let origin = textContainerOrigin
        let rect = NSRect(
            x: origin.x + 2, y: origin.y, width: max(0, bounds.width - 2 * origin.x - 2),
            height: max(0, bounds.height - origin.y))
        (emptyHint as NSString).draw(
            in: rect, withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawProperties(in: rect)
        MarkdownWritingTable.draw(in: self, dirty: rect)
    }

    override func insertTab(_ sender: Any?) {
        if let (opening, range) = completion {
            accept(opening, at: range)
        } else if !MarkdownWritingTable.move(in: self, backwards: false) {
            if movesBetweenFields && !hasMarkedText(), let window {
                window.selectNextKeyView(self)
            } else {
                super.insertTab(sender)
            }
        }
    }

    override func insertBacktab(_ sender: Any?) {
        if MarkdownWritingTable.move(in: self, backwards: true) { return }
        if movesBetweenFields && !hasMarkedText(), let window {
            window.selectPreviousKeyView(self)
        } else {
            super.insertBacktab(sender)
        }
    }

    private func accept(_ opening: String, at range: NSRange) {
        // A space immediately inside emphasis would turn it back into literal Markdown.
        if ["*", "**", "_", "__", "~~"].contains(opening) {
            let source = string as NSString
            // A typed first asterisk may already have advanced into the pair.
            let marker = range.upperBound - opening.utf16.count
            var start = marker
            while start > 0, source.character(at: start - 1) == 32 { start -= 1 }
            if start < marker, source.substring(with: NSRange(marker..<range.upperBound)) == opening {
                let spaces = source.substring(with: NSRange(start..<marker))
                replace(
                    .init(
                        range: NSRange(start..<range.upperBound), text: opening + spaces,
                        selection: NSRange(location: range.upperBound, length: 0)))
                return
            }
        }
        skip(range)
    }

    func format(_ format: Format) {
        apply(format, to: selectedRange())
    }

    struct SelectedTasks {
        let markers: [NSRange]
        let checked: Bool

        var title: String {
            if markers.count == 1 { return writingString(checked ? "reopenTask" : "completeTask") }
            return writingString(checked ? "reopenTasks" : "completeTasks")
        }
    }

    var selectedTasks: SelectedTasks? {
        guard !largeDocument, !hasMarkedText(), let storage = textStorage, selectedRanges.count == 1 else { return nil }
        let selection = selectedRange()
        let lines = storage.mutableString.lineRange(for: selection)
        var markers = [NSRange]()
        var allChecked = true
        storage.enumerateAttribute(MarkdownWritingStyle.taskState, in: lines) { value, range, _ in
            guard let checked = value as? Bool, range.length == 1 else { return }
            markers.append(range)
            allChecked = allChecked && checked
        }
        guard let last = markers.last else { return nil }
        // Only offer a batch change for consecutive task rows. Dragging into
        // the next row's indentation does not select that task.
        if lines != storage.mutableString.lineRange(for: NSRange(location: selection.location, length: 0)) {
            guard selection.upperBound > last.location else { return nil }
            var expectedStart = lines.location
            for marker in markers {
                let row = storage.mutableString.lineRange(for: marker)
                guard row.location == expectedStart else { return nil }
                expectedStart = row.upperBound
            }
            guard expectedStart == lines.upperBound else { return nil }
        }
        return SelectedTasks(markers: markers, checked: allChecked)
    }

    func toggleTask() {
        guard isEditable, !hasMarkedText(), let tasks = selectedTasks, let text = textStorage,
            let first = tasks.markers.first, let last = tasks.markers.last
        else { return }
        let span = NSUnionRange(first, last)
        let updated = NSMutableString(string: text.mutableString.substring(with: span))
        for marker in tasks.markers {
            let index = marker.location - span.location
            switch updated.character(at: index) {
            case 32: updated.replaceCharacters(in: NSRange(location: index, length: 1), with: "x")
            case 88, 120:
                if tasks.checked { updated.replaceCharacters(in: NSRange(location: index, length: 1), with: " ") }
            default: return
            }
        }
        dismissChooser()
        replace(.init(range: span, text: updated as String, selection: selectedRange()))
    }

    func toggleTask(at range: NSRange, checked: Bool, scroll: Bool = false) {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1, let text = textStorage,
            range.length == 1, range.upperBound <= text.length,
            text.attribute(MarkdownWritingStyle.taskState, at: range.location, effectiveRange: nil) as? Bool == checked,
            (checked ? ["X", "x"] : [" "]).contains(text.mutableString.substring(with: range))
        else { return }
        dismissChooser()
        replace(.init(range: range, text: checked ? " " : "x", selection: selectedRange()), scroll: scroll)
    }

    private func apply(_ format: Format, to range: NSRange, replacingCommand: Bool = false) {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1 else { return }
        dismissChooser()
        if format == .codeBlock, live, window != nil, let onInsert {
            if !replacingCommand, blockPreviews.editBlock(at: range, in: self) { return }
            onInsert(.codeBlock, range)
            return
        }
        let edit = MarkdownWritingInput(source: string, selection: range)
        let change = edit.format(format, replacingCommand: replacingCommand)
        guard change.range.length > 0 || !change.text.isEmpty else { return }
        replace(change)
    }

    // Use the ordinary text system for delegate validation, undo and change notifications.
    @discardableResult
    private func replace(_ edit: MarkdownWritingInput.Edit, scroll: Bool = true) -> Bool {
        breakUndoCoalescing()
        guard let storage = textStorage, shouldChangeText(in: edit.range, replacementString: edit.text) else {
            return false
        }
        storage.replaceCharacters(in: edit.range, with: edit.text)
        if let opening = edit.pairedOpening {
            layoutManager?.addTemporaryAttribute(
                Self.closingMarker, value: opening,
                forCharacterRange: NSRange(location: edit.selection.upperBound, length: opening.utf16.count))
        }
        setSelectedRange(edit.selection)
        didChangeText()
        breakUndoCoalescing()
        if scroll { scrollRangeToVisible(edit.selection) }
        return true
    }

    // AppKit may negotiate another text representation for Services or a drop.
    // Prefer the plain string so every paste uses the draft's line endings.
    override func readSelection(from board: NSPasteboard) -> Bool {
        guard board.availableType(from: [.string]) != nil else { return super.readSelection(from: board) }
        return readSelection(from: board, type: .string)
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1,
            let value = board.string(forType: .string)
        else { return super.readSelection(from: board, type: type) }
        return insertLiteral(value, replacing: selectedRange())
    }

    // Paste, drop and Insert sheets never trigger completion, even for one slash or bracket.
    @discardableResult
    func insertLiteral(_ value: String, replacing range: NSRange) -> Bool {
        // A proposed edit or insertion sheet can outlive its original range.
        // Reject it before computing the caret or handing the range to AppKit.
        guard isEditable, !hasMarkedText(), let length = textStorage?.length,
            range.location >= 0, range.location <= length, range.length >= 0,
            range.length <= length - range.location
        else { return false }
        dismissChooser()
        let text = MarkdownDraft.normalized(value)
        let caret = NSRange(location: range.location + text.utf16.count, length: 0)
        return replace(.init(range: range, text: text, selection: caret))
    }

    override func insertNewline(_ sender: Any?) {
        dismissChooser()
        if !style.header.contains(selectedRange().location), isEditable, !hasMarkedText(), selectedRanges.count == 1,
            let edit = MarkdownWritingInput(source: string, selection: selectedRange()).continuation(
                afterFoldedEnding: style.hasFoldedEnding(at: selectedRange()))
        {
            replace(edit)
        } else {
            super.insertNewline(sender)
        }
    }

    override func unmarkText() {
        // An input method can commit the visible candidate without calling
        // insertText. AppKit then removes the mark without a change notification.
        let wasMarked = hasMarkedText()
        super.unmarkText()
        if wasMarked && !hasMarkedText() {
            NotificationCenter.default.post(name: NSText.didChangeNotification, object: self)
        }
    }

    override func insertText(_ value: Any, replacementRange range: NSRange) {
        let text = (value as? String) ?? (value as? NSAttributedString)?.string
        let inHeader = style.header.contains(selectedRange().location)
        if !inHeader, let key = text, key.utf16.count == 1,
            MarkdownWritingInput.pairs[key] != nil || MarkdownWritingInput.pairs.values.contains(key),
            isEditable, !hasMarkedText(), selectedRanges.count == 1,
            range.location == NSNotFound || range == selectedRange()
        {
            let pending = selectedRange().length == 0 ? completion : nil
            if let (opening, closer) = pending, (string as NSString).character(at: closer.location) == key.utf16.first {
                if closer.length == 2, emptyPair != nil {
                    replace(
                        .init(range: closer, text: key, selection: NSRange(location: closer.location + 1, length: 0)))
                } else if closer.length == 1 {
                    accept(opening, at: closer)
                } else {
                    skip(NSRange(location: closer.location, length: 1))
                }
                return
            }
            let input = MarkdownWritingInput(source: string, selection: selectedRange())
            if let edit = input.completion(for: key, beforeClosingMarker: pending != nil) {
                replace(edit)
                return
            }
        }
        let query = !inHeader && !hasMarkedText() && (text == "/" || (trigger != nil && text?.count == 1))
        updatingQuery = query
        super.insertText(text.map(MarkdownDraft.normalized) ?? value, replacementRange: range)
        updatingQuery = false
        if query {
            updateChooser()
        } else {
            dismissChooser()
        }
    }

    override func deleteBackward(_ sender: Any?) {
        if live, style.header.length > 0, !style.headerVisible, selectedRanges.count == 1,
            selectedRange() == NSRange(location: style.bodyStart, length: 0)
        {
            toggleProperties(nil)
            return
        }
        if let range = emptyPair {
            replace(.init(range: range, text: "", selection: NSRange(location: range.location, length: 0)))
            return
        }
        updatingQuery = trigger != nil
        super.deleteBackward(sender)
        updatingQuery = false
        if trigger != nil { updateChooser() }
    }

    override func keyDown(with event: NSEvent) {
        if selectionBar != nil {
            dismissSelectionBar()
            if event.keyCode == 53 { return }
        }
        if let chooser, chooser.isPresented, trigger != nil, !hasMarkedText(),
            event.modifierFlags.intersection([.shift, .option, .control, .command]).isEmpty
        {
            switch event.keyCode {
            case 53:
                dismissChooser()
                return
            case 125:
                chooser.move(1)
                return
            case 126:
                chooser.move(-1)
                return
            case 36, 76, 48:
                chooser.accept()
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting flag: Bool
    ) {
        dismissSelectionBar()
        if trigger != nil, !updatingQuery { dismissChooser() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: flag)
    }

    override func scrollWheel(with event: NSEvent) {
        dismissSelectionBar()
        dismissChooser()
        super.scrollWheel(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocusChange?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        dismissSelectionBar()
        dismissChooser()
        guard super.resignFirstResponder() else { return false }
        onFocusChange?(false)
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        dismissSelectionBar()
        dismissChooser()
        super.viewWillMove(toWindow: newWindow)
    }

    override func cancelOperation(_ sender: Any?) {
        if trigger != nil { dismissChooser() } else { super.cancelOperation(sender) }
    }

    private func dismissChooser() {
        guard trigger != nil else { return }
        trigger = nil
        chooser?.hide()
    }

    private func updateChooser() {
        guard let window, window.firstResponder === self, !hasMarkedText(), selectedRanges.count == 1,
            let range = trigger.map(extended) ?? commandAtCaret()
        else {
            dismissChooser()
            return
        }
        let query = String((string as NSString).substring(with: range).dropFirst())
        let choices = MarkdownWritingChooser.commands(matching: query, allowInsert: onInsert != nil)
            .filter { !unavailable.contains($0.shortcut) }
        trigger = range
        guard !choices.isEmpty else {
            // A typo can be corrected with Backspace. Keep tracking the
            // typed command, but never let a hidden row consume Return.
            chooser?.hide()
            return
        }
        let anchor = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        if chooser == nil {
            chooser = MarkdownWritingChooser { [weak self] command in self?.choose(command) }
        }
        chooser?.show(choices, at: anchor, in: window)
    }

    /// The command being typed, or nil once its text is no longer a name.
    private func extended(_ trigger: NSRange) -> NSRange? {
        let caret = selectedRange()
        guard caret.length == 0, caret.location > trigger.location else { return nil }
        let range = NSRange(trigger.location..<caret.location)
        let name = (string as NSString).substring(with: range).dropFirst()
        return name.allSatisfy(\.isLetter) ? range : nil
    }

    private func commandAtCaret() -> NSRange? {
        guard let range = MarkdownWritingInput(source: string, selection: selectedRange()).commandRange() else {
            return nil
        }
        let input = MarkdownWritingInput(source: string, selection: range)
        unavailable = Set(
            MarkdownWritingChooser.commands(matching: "", allowInsert: true).filter {
                if case .format(.alert) = $0.command { return input.alertContext == nil }
                if case .format(let style) = $0.command, [.footnote, .details, .divider].contains(style) {
                    return !input.canInsertExtra(style, replacingCommand: true)
                }
                return false
            }.map(\.shortcut))
        return range
    }

    private func choose(_ command: MarkdownWritingChooser.Command) {
        guard let trigger, window?.firstResponder === self, isEditable, !hasMarkedText(),
            MarkdownWritingInput(source: string, selection: selectedRange()).commandRange() == trigger
        else {
            dismissChooser()
            return
        }
        dismissChooser()
        switch command {
        case .format(let style):
            apply(style, to: trigger, replacingCommand: true)
        case .insert(let kind):
            onInsert?(kind, trigger)
        }
    }
}
