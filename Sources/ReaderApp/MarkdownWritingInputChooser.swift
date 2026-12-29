import AppKit
import ReaderRendering

/// A child panel leaves the insertion point and keyboard focus in the document.
@MainActor
final class MarkdownWritingChooser: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    enum Command {
        case format(MarkdownWritingTextView.Format)
        case insert(MarkdownInsertController.Kind)
    }
    struct Choice {
        let title: String
        let shortcut: String
        let symbol: String
        let keyEquivalent: String
        let command: Command

        init(_ key: String, _ symbol: String, _ command: Command, keyEquivalent: String = "") {
            title = writingString(key)
            if case .format(.alert(let kind)) = command {
                shortcut = kind.rawValue
            } else {
                shortcut = key.lowercased()
            }
            self.symbol = symbol
            self.keyEquivalent = keyEquivalent
            self.command = command
        }
    }

    // One source of titles, shortcuts and actions across Format, Insert and slash completion.
    static let inline = [
        Choice("bold", "bold", .format(.bold), keyEquivalent: "b"),
        Choice("italic", "italic", .format(.italic), keyEquivalent: "i"),
        Choice("strike", "strikethrough", .format(.strike)),
        Choice("code", "chevron.left.forwardslash.chevron.right", .format(.code)),
        Choice("underline", "underline", .format(.inlineTag("ins"))),
        Choice("superscript", "textformat.superscript", .format(.inlineTag("sup"))),
        Choice("subscript", "textformat.subscript", .format(.inlineTag("sub"))),
        Choice("keyboard", "keyboard", .format(.inlineTag("kbd"))),
    ]
    static let blocks = [
        Choice("heading", "textformat.size", .format(.heading(1))),
        Choice("bullet", "list.bullet", .format(.bullet)),
        Choice("numbered", "list.number", .format(.numbered)),
        Choice("task", "checklist", .format(.task)),
        Choice("quote", "text.quote", .format(.quote)),
        Choice("codeBlock", "curlybraces", .format(.codeBlock)),
    ]
    static let alerts = GitHubAlert.allCases.map {
        Choice("alert." + $0.rawValue, $0.symbol, .format(.alert($0)))
    }
    static let objects = [
        Choice("link", "link", .insert(.link), keyEquivalent: "k"),
        Choice("image", "photo", .insert(.image)),
        Choice("table", "tablecells", .insert(.table)),
        Choice("mermaid", "point.3.connected.trianglepath.dotted", .insert(.mermaid)),
        Choice("footnote", "text.append", .format(.footnote)),
        Choice("details", "chevron.forward.square", .format(.details)),
        Choice("divider", "minus", .format(.divider)),
        Choice("formula", "function", .format(.formula)),
    ]

    static func commands(matching query: String, allowInsert: Bool) -> [Choice] {
        let choices = blocks + (allowInsert ? objects : []) + inline + alerts
        guard !query.isEmpty else { return choices }
        let key = query.lowercased()
        func rank(_ choice: Choice) -> Int {
            if choice.shortcut == key || choice.title.lowercased() == key { return 0 }
            if choice.shortcut.hasPrefix(key) || choice.title.lowercased().hasPrefix(key) { return 1 }
            return 2
        }
        return choices.filter {
            $0.shortcut.hasPrefix(key) || $0.title.localizedStandardContains(query)
                || (isAlert($0) && ("alert" + $0.shortcut).hasPrefix(key))
        }.sorted { rank($0) < rank($1) }
    }

    private static func isAlert(_ choice: Choice) -> Bool {
        if case .format(.alert) = choice.command { return true }
        return false
    }

    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let table = NSTableView()
    private var choices: [Choice] = []
    private let onSelect: (Command) -> Void

    var isPresented: Bool { panel.parent != nil }

    init(onSelect: @escaping (Command) -> Void) {
        self.onSelect = onSelect
        super.init()
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.becomesKeyOnlyIfNeeded = true
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.style = .inset
        table.backgroundColor = .clear
        table.headerView = nil
        table.rowHeight = ReaderChrome.actionSize
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.addTableColumn(NSTableColumn(identifier: .init("command")))
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(click)
        table.setAccessibilityLabel(writingString("commands"))
        scroll.documentView = table
        panel.contentView = ReaderChrome.glass(around: scroll)
    }

    func show(_ choices: [Choice], at caret: NSRect, in window: NSWindow) {
        self.choices = choices
        table.reloadData()
        let screen = window.screen?.visibleFrame ?? window.frame
        let rowHeight = table.rowHeight + table.intercellSpacing.height
        let size = NSSize(width: min(292, screen.width), height: CGFloat(min(6, choices.count)) * rowHeight + 12)
        let leading = table.userInterfaceLayoutDirection == .rightToLeft ? caret.maxX - size.width : caret.minX
        let x = max(screen.minX, min(leading, screen.maxX - size.width))
        let below = caret.minY - size.height - 4
        let y = below >= screen.minY ? below : min(caret.maxY + 4, screen.maxY - size.height)
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        table.sizeLastColumnToFit()
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        select(0)
    }

    func hide() {
        guard isPresented else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        NSAccessibility.post(
            element: table, notification: .announcementRequested,
            userInfo: [
                .announcement: choices[row].title,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }

    func move(_ step: Int) {
        select((table.selectedRow + step + choices.count) % choices.count)
    }

    func accept() {
        if choices.indices.contains(table.selectedRow) { onSelect(choices[table.selectedRow].command) }
    }

    @objc private func click() {
        if choices.indices.contains(table.clickedRow) { onSelect(choices[table.clickedRow].command) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { choices.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard choices.indices.contains(row) else { return nil }
        let choice = choices[row]
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
        icon.contentTintColor = .labelColor
        icon.symbolConfiguration = .init(textStyle: .body, scale: .medium)
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: choice.title)
        let hint = NSTextField(labelWithString: "/" + choice.shortcut)
        hint.textColor = .secondaryLabelColor
        hint.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        let stack = NSStackView(views: [icon, label, NSView(), hint])
        stack.spacing = ReaderChrome.gap
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        return stack
    }
}
