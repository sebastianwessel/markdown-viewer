import AppKit
import ReaderRendering

extension NSTextView {
    /// AppKit draws the find flash on a later run-loop pass. Give synchronous
    /// pane switches a chance to finish before handing it a character range.
    func indicateCurrentSelection(_ match: NSRange) {
        DispatchQueue.main.async { [weak self] in
            guard let self, window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
                match.length > 0, match.location != NSNotFound, selectedRange() == match,
                let storage = textStorage, NSMaxRange(match) <= storage.length
            else { return }
            showFindIndicator(for: match)
        }
    }
}

/// A toolbar search takes first responder away from the page. Remember the
/// pane the user left, even if they clicked Search without selecting text.
@MainActor
final class ReaderHostWindow: NSWindow {
    private(set) weak var lastFocusedReader: ReaderView?
    weak var documentFind: DocumentFindToolbar?
    // AppKit highlights the red button even when a menu command simulates
    // a close. A real click goes directly to the standard button action.
    private var performingTabClose = false
    var closingWindow: Bool {
        !performingTabClose && standardWindowButton(.closeButton)?.isHighlighted == true
    }

    override func performClose(_ sender: Any?) {
        performingTabClose = sender == nil || sender as? NSButton !== standardWindowButton(.closeButton)
        defer { performingTabClose = false }
        super.performClose(sender)
    }

    /// Notes can select a passage on either side while the sidebar keeps focus.
    /// Editing a marker alone must not adopt a different, stale selection.
    func rememberRevealedSelection(in reader: ReaderView, range: NSRange) {
        guard reader.window === self, reader.selectedPassageRange == range else { return }
        lastFocusedReader = reader
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard super.makeFirstResponder(responder) else { return false }
        documentFind?.focusDidChange()
        if let text = firstResponder as? NSTextView,
            let reader = text.enclosingScrollView as? ReaderView
        {
            lastFocusedReader = reader
        }
        return true
    }
}

/// Keep the system search and clear buttons. Reserve a small trailing slot for
/// the result count only when the field has enough room for both it and a query.
private final class FindField: NSSearchField {
    let fullLabel = localized("toolbar.find")
    private let compactLabel = localized("Find…").trimmingCharacters(in: CharacterSet(charactersIn: " …"))
    var dismissed = false

    override class var cellClass: AnyClass? {
        get { FindCell.self }
        set {}
    }

    override func layout() {
        super.layout()
        // Changing a placeholder restarts the live field editor.
        guard currentEditor() == nil, let cell = cell as? NSSearchFieldCell, bounds.width > 0 else { return }
        // AppKit can leave the idle field between its icon and preferred
        // widths. Keep the full command name for VoiceOver and the tooltip.
        let face = NSFont.systemFont(ofSize: font?.pointSize ?? NSFont.systemFontSize, weight: .semibold)
        let width = ceil((fullLabel as NSString).size(withAttributes: [.font: face]).width)
        let available = cell.searchTextRect(forBounds: bounds).width
        let label = width + ReaderChrome.gap <= available ? fullLabel : compactLabel
        if placeholderString != label { placeholderString = label }
    }

    override func selectText(_ sender: Any?) {
        // Expanding a collapsed search item queues a second selection. After
        // Escape it must not start another interaction on the document's behalf.
        guard !dismissed || window?.firstResponder === self || currentEditor() != nil else { return }
        super.selectText(sender)
    }
}

private final class FindCell: NSSearchFieldCell {
    var countLabel = ""

    private var countAttributes: [NSAttributedString.Key: Any] {
        [
            .foregroundColor: NSColor.secondaryLabelColor,
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
        ]
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        var result = super.searchTextRect(forBounds: rect)
        guard !countLabel.isEmpty, !stringValue.isEmpty else { return result }
        // Use Selection for Find can supply a large passage. Bound the text
        // measured on each drawing pass to what the toolbar could display.
        let input = stringValue as NSString
        guard input.length <= 128 else { return result }
        // The live field editor can occupy its original bounds until the next
        // edit. Never paint a count over a long query or force it to scroll.
        let query = input.size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)])
        let needed = ceil((countLabel as NSString).size(withAttributes: countAttributes).width) + ReaderChrome.gap
        // The field editor follows the alignment of the typed text. Its
        // origin can stay on the left in a mirrored system toolbar.
        if result.width - needed >= ceil(query.width) + ReaderChrome.gap {
            result.size.width -= needed
            if alignment == .right { result.origin.x += needed }
        }
        return result
    }

    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        super.drawInterior(withFrame: frame, in: view)
        guard !countLabel.isEmpty else { return }
        let query = searchTextRect(forBounds: frame)
        let full = super.searchTextRect(forBounds: frame)
        let attributes = countAttributes
        let size = (countLabel as NSString).size(withAttributes: attributes)
        guard size.width <= full.width - query.width - 4 else { return }
        let x = query.minX > full.minX ? full.minX + 2 : full.maxX - size.width - 2
        (countLabel as NSString).draw(
            at: NSPoint(x: x, y: frame.midY - size.height / 2), withAttributes: attributes)
    }
}

/// Both the native button and Find command can expand the search field
/// before AppKit assigns its editor. Request focus in the same interaction
/// so a deferred selection can't take it back after Escape.
@MainActor
private final class DocumentSearchItem: NSSearchToolbarItem {
    override func beginSearchInteraction() {
        (searchField as? FindField)?.dismissed = false
        super.beginSearchInteraction()
        guard isVisible, searchField.isEnabled, searchField.currentEditor() == nil,
            let window = searchField.window, window.attachedSheet == nil
        else { return }
        window.makeFirstResponder(searchField)
    }

    override func endSearchInteraction() {
        (searchField as? FindField)?.dismissed = true
        super.endSearchInteraction()
    }
}

@MainActor
final class DocumentFindToolbar: NSObject, NSSearchFieldDelegate {
    private let target: () -> NSTextView?
    private weak var toolbarItem: NSSearchToolbarItem?
    private var document: URL?
    private var searchIcon: NSImage?
    var onFocusChange: (() -> Void)?
    private var focused = false {
        didSet { if focused != oldValue { onFocusChange?() } }
    }

    func focusDidChange() {
        guard let field = toolbarItem?.searchField,
            focused || (field.window?.firstResponder as? NSTextView)?.isFieldEditor == true
        else { return }
        // AppKit sets the field editor's delegate after changing first responder.
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field, field === toolbarItem?.searchField else { return }
            focused = field.currentEditor() != nil && field.window?.firstResponder === field.currentEditor()
        }
    }

    // Even when it loses focus, AppKit can keep the placeholder expanded.
    private static let preferredWidth: CGFloat = 208
    static var additionalWidth: CGFloat { max(0, preferredWidth - ReaderChrome.actionSize) }

    var expansionWidth: CGFloat { focused ? Self.additionalWidth : 0 }

    private var previousQuery = ""
    private weak var previousTarget: NSTextView?
    private var countTask: Task<Void, Never>?
    private var countedQuery = ""
    private var matches: [NSRange] = []

    deinit { countTask?.cancel() }

    init(target: @escaping () -> NSTextView?) {
        self.target = target
    }

    func makeItem(identifier: NSToolbarItem.Identifier) -> NSSearchToolbarItem {
        let field = FindField()
        let label = field.fullLabel
        field.placeholderString = label
        field.setAccessibilityLabel(label)
        field.maximumRecents = 0
        field.widthAnchor.constraint(lessThanOrEqualToConstant: Self.preferredWidth).isActive = true
        field.target = self
        field.action = #selector(search(_:))
        field.delegate = self
        let item = DocumentSearchItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = "\(label) (⌘F)"
        item.preferredWidthForSearchField = Self.preferredWidth
        item.searchField = field
        searchIcon = (field.cell as? NSSearchFieldCell)?.searchButtonCell?.image
        item.visibilityPriority = .high
        item.autovalidates = false
        activate(item)
        return item
    }

    // The reading toolbar is reused after editing. Transfer the live query
    // before the outgoing toolbar releases its field, including an empty
    // query after Save As.
    func activate(_ item: NSSearchToolbarItem) {
        guard toolbarItem !== item else { return }
        item.searchField.stringValue = toolbarItem?.searchField.stringValue ?? previousQuery
        toolbarItem = item
        update(document: document)
    }

    func update(document: URL?) {
        if self.document != document {
            self.document = document
            previousQuery = ""
            previousTarget = nil
            toolbarItem?.searchField.stringValue = ""
        }
        let text = target()
        if let field = toolbarItem?.searchField { field.isEnabled = text != nil }
        toolbarItem?.isEnabled = text != nil
        if let text, text === previousTarget, !previousQuery.isEmpty,
            toolbarItem?.searchField.stringValue == previousQuery
        {
            // The text may have been saved again. Keep the search and its
            // result on screen until the new count is known.
            countTask?.cancel()
            countTask = nil
            countedQuery = ""
            updateCount(query: previousQuery, text: text, result: text.selectedRange())
            return
        }
        invalidateCount()
        showResult(found: true)
    }

    private var displaced: [NSToolbarItem] = []

    private func restoreToolbar() {
        let items = displaced
        displaced = []
        for item in items { item.isHidden = false }
        focused = false
    }

    // At narrow widths Find can temporarily own the entire toolbar.
    // Release that ownership before another surface takes its place.
    func leaveDocument() {
        if toolbarItem?.searchField.currentEditor() != nil { toolbarItem?.endSearchInteraction() }
        restoreToolbar()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSSearchField === toolbarItem?.searchField else { return }
        restoreToolbar()
    }

    func perform(_ action: NSTextFinder.Action) {
        guard let item = toolbarItem, let text = target(), text.window?.attachedSheet == nil else {
            return
        }
        let field = item.searchField
        if action == .setSearchString {
            let selection = text.selectedRange()
            let source = text.string as NSString
            guard text.selectedRanges.count == 1, selection.length > 0, selection.location >= 0,
                selection.location <= source.length, selection.length <= source.length - selection.location
            else { return }
            let query = source.substring(with: selection)
            field.stringValue = query
            previousQuery = query
            previousTarget = text
            invalidateCount()
            showResult(found: true)
            updateCount(query: query, text: text, result: selection)
        } else if action == .showFindInterface || field.stringValue.isEmpty {
            // At minimum width AppKit may have moved Find to overflow.
            // Temporarily make room in this window only, without removing
            // items from other windows that share this toolbar identifier.
            if !item.isVisible, displaced.isEmpty, let toolbar = item.toolbar {
                displaced = toolbar.items.filter { $0 !== item && !$0.isHidden }
                for other in displaced { other.isHidden = true }
                text.window?.contentView?.superview?.layoutSubtreeIfNeeded()
            }
            focused = true
            item.beginSearchInteraction()
            if !item.isVisible && field.currentEditor() == nil { restoreToolbar() }
        } else {
            find(field.stringValue, in: text, backwards: action == .previousMatch)
        }
    }

    @objc private func search(_ sender: NSSearchField) {
        guard sender === toolbarItem?.searchField, toolbarItem?.isHidden == false,
            let text = target(), text.window?.attachedSheet == nil
        else { return }
        let query = sender.stringValue
        guard query != previousQuery || previousTarget !== text else { return }
        find(query, in: text, backwards: false)
    }

    func controlTextDidChange(_ notification: Notification) {
        // The system can delay the search action while the user is typing.
        // Clear the previous result as soon as its query is no longer visible.
        guard let field = notification.object as? NSSearchField, field === toolbarItem?.searchField,
            field.stringValue != previousQuery
        else { return }
        previousTarget = nil
        invalidateCount()
        showResult(found: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            perform(
                NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? .previousMatch : .nextMatch)
        case #selector(NSResponder.cancelOperation(_:)):
            toolbarItem?.searchField.stringValue = ""
            previousQuery = ""
            previousTarget = nil
            invalidateCount()
            showResult(found: true)
            leaveDocument()
            if let text = target() { text.window?.makeFirstResponder(text) }
        default: return false
        }
        return true
    }

    private func find(_ query: String, in text: NSTextView, backwards: Bool) {
        let continuing = previousQuery == query && previousTarget === text
        if !continuing { invalidateCount() }
        previousQuery = query
        previousTarget = text
        guard !query.isEmpty else { return showResult(found: true) }

        // Match directly in AppKit's UTF-16 coordinates. Refining a query can
        // keep its current hit. Repeating it advances, wrapping at either end.
        let source = text.string as NSString
        let selection = text.selectedRange()
        let start = min(source.length, backwards || !continuing ? selection.location : NSMaxRange(selection))
        let range =
            backwards
            ? NSRange(location: 0, length: start)
            : NSRange(location: start, length: source.length - start)
        var options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if backwards { options.insert(.backwards) }
        var result = source.range(of: query, options: options, range: range)
        if result.location == NSNotFound { result = source.range(of: query, options: options) }
        guard result.location != NSNotFound else {
            invalidateCount()
            return showResult(found: false)
        }
        showResult(found: true)
        text.setSelectedRange(result)
        if let reader = text.enclosingScrollView as? ReaderView {
            reader.revealRange(result)
        } else {
            text.scrollRangeToVisible(result)
        }
        text.indicateCurrentSelection(result)
        updateCount(query: query, text: text, result: result)
    }

    private func invalidateCount() {
        countTask?.cancel()
        countTask = nil
        matches = []
        countedQuery = ""
        (toolbarItem?.searchField.cell as? FindCell)?.countLabel = ""
        toolbarItem?.searchField.needsDisplay = true
    }

    private func updateCount(query: String, text: NSTextView, result: NSRange) {
        if query == countedQuery {
            displayCount(result)
            return
        }
        guard countTask == nil else { return }
        let source = text.string
        countTask = Task { [weak self, weak text] in
            let worker = Task.detached(priority: .utility) { Self.matchRanges(query: query, in: source) }
            let ranges = await withTaskCancellationHandler(
                operation: { await worker.value }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled else { return }
            countTask = nil
            guard let text, previousTarget === text, toolbarItem?.searchField.stringValue == query else { return }
            countedQuery = query
            matches = ranges
            showResult(found: !ranges.isEmpty)
            if !ranges.isEmpty { displayCount(text.selectedRange()) }
        }
    }

    // Navigation always uses AppKit's direct range search. Count a bounded
    // number of non-overlapping hits off the main thread for large documents.
    nonisolated static func matchRanges(query: String, in string: String) -> [NSRange] {
        let source = string as NSString
        var position = 0
        var ranges: [NSRange] = []
        guard !query.isEmpty else { return [] }
        while position < source.length, !Task.isCancelled {
            let range = source.range(
                of: query, options: [.caseInsensitive, .diacriticInsensitive],
                range: NSRange(location: position, length: source.length - position))
            guard range.length > 0 else { break }
            ranges.append(range)
            if ranges.count > 999 { break }
            position = range.upperBound
        }
        return ranges
    }

    private func displayCount(_ result: NSRange) {
        guard let field = toolbarItem?.searchField, let cell = field.cell as? FindCell else { return }
        let help: String
        if matches.count > 999 {
            cell.countLabel = "999+"
            help = localized("toolbar.findMany")
        } else if let index = matches.firstIndex(of: result) {
            cell.countLabel = "\(index + 1)/\(matches.count)"
            help = String(format: localized("toolbar.findCount"), index + 1, matches.count)
        } else {
            // A backward search may find an overlapping occurrence that has
            // no position in the forward, non-overlapping match list.
            cell.countLabel = ""
            field.needsDisplay = true
            return
        }
        field.needsDisplay = true
        field.toolTip = help
        field.setAccessibilityHelp(help)
    }

    private func showResult(found: Bool) {
        guard let field = toolbarItem?.searchField else { return }
        let status = found ? nil : localized("toolbar.noMatch")
        if let icon = (field.cell as? NSSearchFieldCell)?.searchButtonCell {
            icon.image =
                found
                ? searchIcon
                : NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: status)
        }
        if !found {
            (field.cell as? FindCell)?.countLabel = "0"
            field.needsDisplay = true
        }
        field.toolTip = status
        field.setAccessibilityHelp(status)
    }
}
