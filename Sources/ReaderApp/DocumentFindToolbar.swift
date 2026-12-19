import AppKit
import ReaderRendering

/// A toolbar search takes first responder away from the page. Remember the
/// pane the user left, even if they clicked Search without selecting text.
@MainActor
final class ReaderHostWindow: NSWindow {
    private(set) weak var lastFocusedReader: ReaderView?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard super.makeFirstResponder(responder) else { return false }
        if let text = firstResponder as? NSTextView,
            let reader = text.enclosingScrollView as? ReaderView
        {
            lastFocusedReader = reader
        }
        return true
    }
}

@MainActor
final class DocumentFindToolbar: NSObject, NSSearchFieldDelegate {
    private let target: () -> NSTextView?
    private weak var toolbarItem: NSSearchToolbarItem?
    private var document: URL?
    private let label = localized("toolbar.find")
    private var searchIcon: NSImage?
    private var previousQuery = ""
    private weak var previousTarget: NSTextView?

    init(target: @escaping () -> NSTextView?) {
        self.target = target
    }

    func makeItem(identifier: NSToolbarItem.Identifier) -> NSSearchToolbarItem {
        let field = NSSearchField()
        field.placeholderString = label
        field.setAccessibilityLabel(label)
        field.maximumRecents = 0
        let preferredWidth: CGFloat = 208
        field.widthAnchor.constraint(lessThanOrEqualToConstant: preferredWidth).isActive = true
        field.target = self
        field.action = #selector(search(_:))
        field.delegate = self
        let item = NSSearchToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = "\(label) (⌘F)"
        item.preferredWidthForSearchField = preferredWidth
        item.searchField = field
        searchIcon = (field.cell as? NSSearchFieldCell)?.searchButtonCell?.image
        item.visibilityPriority = .high
        item.autovalidates = false
        toolbarItem = item
        update(document: document)
        return item
    }

    func update(document: URL?) {
        guard let item = toolbarItem else { return }
        if self.document != document {
            self.document = document
            item.searchField.stringValue = ""
        }
        previousQuery = ""
        previousTarget = nil
        showResult(found: true)
        item.isEnabled = target() != nil
        item.searchField.isEnabled = item.isEnabled
    }

    func perform(_ action: NSTextFinder.Action) {
        guard let item = toolbarItem, let text = target(), text.window?.attachedSheet == nil else {
            return
        }
        let field = item.searchField
        if action == .showFindInterface || field.stringValue.isEmpty {
            item.beginSearchInteraction()
            field.selectText(nil)
        } else {
            find(field.stringValue, in: text, backwards: action == .previousMatch)
        }
    }

    @objc private func search(_ sender: NSSearchField) {
        guard let text = target(), text.window?.attachedSheet == nil else { return }
        let query = sender.stringValue
        guard query != previousQuery || previousTarget !== text else { return }
        find(query, in: text, backwards: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            perform(
                NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? .previousMatch : .nextMatch)
        case #selector(NSResponder.cancelOperation(_:)):
            toolbarItem?.searchField.stringValue = ""
            previousQuery = ""
            showResult(found: true)
            toolbarItem?.endSearchInteraction()
            if let text = target() { text.window?.makeFirstResponder(text) }
        default: return false
        }
        return true
    }

    private func find(_ query: String, in text: NSTextView, backwards: Bool) {
        let continuing = previousQuery == query && previousTarget === text
        previousQuery = query
        previousTarget = text
        guard !query.isEmpty else { return showResult(found: true) }

        // Match directly in AppKit's UTF-16 coordinates. Refining a query can
        // keep its current hit. Repeating it advances, wrapping at either end.
        let source = text.string as NSString
        let selection = text.selectedRange()
        let start = backwards || !continuing ? selection.location : NSMaxRange(selection)
        let range =
            backwards
            ? NSRange(location: 0, length: start)
            : NSRange(location: start, length: source.length - start)
        var options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if backwards { options.insert(.backwards) }
        var result = source.range(of: query, options: options, range: range)
        if result.location == NSNotFound { result = source.range(of: query, options: options) }
        showResult(found: result.location != NSNotFound)
        guard result.location != NSNotFound else { return }
        text.setSelectedRange(result)
        if let reader = text.enclosingScrollView as? ReaderView {
            reader.revealRange(result)
        } else {
            text.scrollRangeToVisible(result)
        }
        text.showFindIndicator(for: result)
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
        field.textColor = found ? .controlTextColor : .systemRed
        field.toolTip = status
        field.setAccessibilityHelp(status)
    }
}
