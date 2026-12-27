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

    private(set) var exploreAction: NSView?
    private var exploreCommand: (() -> Void)?
    private var exploreInteraction: PointerInteraction?

    override func mouseDown(with event: NSEvent) {
        dismissExplore()
        super.mouseDown(with: event)
        showExploreAction()
    }

    /// Like the reader's selection bar, appear only after a pointer selection.
    /// Keep the same action available in the keyboard and context menus.
    func showExploreAction() {
        dismissExplore()
        guard let window, window.firstResponder === self, window.attachedSheet == nil, trigger == nil,
            let owner = window.windowController as? ReaderWindow, owner.writer?.editor === self,
            selectedRange().length > 0, let command = owner.relatedPassages.selectionAction()
        else { return }
        let button = ReaderActionButton(title: command.title, target: self, action: #selector(exploreSelection(_:)))
        ReaderChrome.configureAction(button, title: command.title, symbol: "safari")
        if let help = owner.relatedPassages.selectionHelp {
            button.toolTip = help
            button.setAccessibilityHelp(help)
        }
        button.imagePosition = .imageLeading
        button.contentTintColor = .controlAccentColor
        let height = ReaderChrome.actionSize + 6
        let width = button.fittingSize.width + 16
        let visible = SelectionPlacement.visibleArea(in: self).insetBy(dx: 6, dy: 6)
        let first = convert(
            window.convertFromScreen(firstRect(forCharacterRange: selectedRange(), actualRange: nil)), from: nil)
        guard width <= visible.width, visible.intersects(first) else { return }
        let end = (string as NSString).rangeOfComposedCharacterSequence(at: NSMaxRange(selectedRange()) - 1)
        let last = convert(window.convertFromScreen(firstRect(forCharacterRange: end, actualRange: nil)), from: nil)
        let band = NSRect(x: visible.minX, y: first.minY, width: visible.width, height: last.maxY - first.minY)
        let placement = SelectionPlacement(text: self, area: visible, anchor: first, selection: [band])
        guard let frame = placement.frame(for: NSSize(width: width, height: height))?.frame else { return }
        let action = ReaderChrome.glass(around: button, radius: height / 2)
        action.frame = frame
        addSubview(action)
        exploreAction = action
        exploreCommand = command.perform
        // Scroller drags and divider changes can move the selection without
        // sending the editor a wheel event or changing the selected range.
        exploreInteraction = PointerInteraction(in: window, viewport: enclosingScrollView?.contentView) {
            [weak self] in self?.dismissExplore()
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    @objc private func exploreSelection(_ sender: NSButton) {
        guard let exploreAction, sender.isDescendant(of: exploreAction), let exploreCommand else { return }
        dismissExplore()
        exploreCommand()
    }

    private func dismissExplore() {
        exploreInteraction = nil
        exploreAction?.removeFromSuperview()
        exploreAction = nil
        exploreCommand = nil
    }

    @objc private func exploreFromMenu(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? () -> Void else { return }
        command()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        dismissExplore()
        let standard = super.menu(for: event)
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

    var documentURL: URL?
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
        MarkdownWritingTable.draw(in: self, dirty: rect)
        MarkdownWritingBlocks.draw(in: self, dirty: rect)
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

    var currentTask: (range: NSRange, checked: Bool)? {
        guard let storage = textStorage, selectedRanges.count == 1 else { return nil }
        let selection = selectedRange()
        let line = storage.mutableString.lineRange(for: NSRange(location: selection.location, length: 0))
        guard selection.upperBound <= line.upperBound else { return nil }
        var task: (NSRange, Bool)?
        storage.enumerateAttribute(MarkdownWritingStyle.taskState, in: line) { value, range, stop in
            guard let checked = value as? Bool, range.length == 1 else { return }
            task = (range, checked)
            stop.pointee = true
        }
        return task
    }

    func toggleTask() {
        guard isEditable, !hasMarkedText(), let task = currentTask else { return }
        dismissChooser()
        replace(.init(range: task.range, text: task.checked ? " " : "x", selection: selectedRange()))
    }

    private func apply(_ format: Format, to range: NSRange, replacingCommand: Bool = false) {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1 else { return }
        dismissChooser()
        let edit = MarkdownWritingInput(source: string, selection: range)
        let change = edit.format(format, replacingCommand: replacingCommand)
        guard change.range.length > 0 || !change.text.isEmpty else { return }
        replace(change)
    }

    // Use the ordinary text system for delegate validation, undo and change notifications.
    @discardableResult
    private func replace(_ edit: MarkdownWritingInput.Edit) -> Bool {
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
        scrollRangeToVisible(edit.selection)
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
        if isEditable, !hasMarkedText(), selectedRanges.count == 1,
            let edit = MarkdownWritingInput(source: string, selection: selectedRange()).continuation()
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
        if let key = text, key.utf16.count == 1,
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
        let query = !hasMarkedText() && (text == "/" || (trigger != nil && text?.count == 1))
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
        if exploreAction != nil {
            dismissExplore()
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
        dismissExplore()
        if trigger != nil, !updatingQuery { dismissChooser() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: flag)
    }

    override func scrollWheel(with event: NSEvent) {
        dismissExplore()
        dismissChooser()
        super.scrollWheel(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocusChange?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        dismissExplore()
        dismissChooser()
        guard super.resignFirstResponder() else { return false }
        onFocusChange?(false)
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        dismissExplore()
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
