import AppKit

extension WritingWindow: NSMenuItemValidation, NSToolbarItemValidation {
    private enum Tool {
        static let modes = NSToolbarItem.Identifier("writingStyle")
        static let format = NSToolbarItem.Identifier("formatMarkdown")
        static let insert = NSToolbarItem.Identifier("insertMarkdown")
        static let preview = NSToolbarItem.Identifier("previewMarkdown")
        static let save = NSToolbarItem.Identifier("saveMarkdown")
    }

    static func addCommands(to menu: NSMenu, insert: Bool? = nil, target: WritingWindow? = nil) {
        typealias Choices = MarkdownWritingChooser
        var groups = insert == true ? [] : [Choices.inline, Choices.blocks]
        if insert != false { groups.append(Choices.objects) }
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for choice in group {
                if case .format(.heading) = choice.command {
                    let levels = NSMenu(title: choice.title)
                    let parent = menu.addItem(withTitle: choice.title, action: nil, keyEquivalent: "")
                    parent.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
                    parent.submenu = levels
                    for level in 1...6 {
                        let item = levels.addItem(
                            withTitle: "\(choice.title) \(level)", action: #selector(formatMarkdown(_:)),
                            keyEquivalent: String(level))
                        item.keyEquivalentModifierMask = [.option, .command]
                        item.representedObject = Choices.Command.format(.heading(level))
                        item.target = target
                    }
                    continue
                }
                let item = menu.addItem(
                    withTitle: choice.title, action: #selector(formatMarkdown(_:)), keyEquivalent: choice.keyEquivalent)
                item.representedObject = choice.command
                item.target = target
                item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
                if case .format(.task) = choice.command {
                    let toggle = menu.addItem(
                        withTitle: writingString("completeTask"), action: #selector(toggleTask(_:)), keyEquivalent: "\r"
                    )
                    toggle.target = target
                    toggle.image = NSImage(systemSymbolName: "checkmark.square", accessibilityDescription: nil)
                }
            }
        }
    }

    @objc func formatMarkdown(_ sender: NSMenuItem) {
        guard canFormat, let command = sender.representedObject as? MarkdownWritingChooser.Command else { return }
        switch command {
        case .format(let style): editor.format(style)
        case .insert(let kind): insert(kind)
        }
    }

    @objc func toggleSource(_ sender: Any?) { setLive(!live) }

    @objc private func toggleTask(_ sender: Any?) {
        if canFormat { editor.toggleTask() }
    }

    @objc private func changeMode(_ sender: NSToolbarItemGroup) {
        setLive(sender.selectedIndex == 0)
    }

    // The find bar's field editor becomes first responder during a search.
    // Keep subsequent commands in the same scroll view, including the read-only preview.
    private var findTarget: NSTextView {
        guard showsPreview, !preview.isHidden, let focus = host?.firstResponder as? NSView,
            focus.isDescendant(of: preview)
        else { return editor }
        return preview.textView
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        guard validateMenuItem(sender) else { return }
        findTarget.performTextFinderAction(sender)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Tool.modes, .space, Tool.format, Tool.insert, .space, Tool.preview, Tool.save]
    }

    private var previewTitle: String { writingString(showsPreview ? "hidePreview" : "preview") }
    private var previewSymbol: String { showsPreview ? "rectangle.split.2x1.fill" : "rectangle.split.2x1" }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if id == Tool.modes {
            let titles = [writingString("live"), writingString("source")]
            let item = NSToolbarItemGroup(
                itemIdentifier: id, titles: titles, selectionMode: .selectOne,
                labels: titles, target: self, action: #selector(changeMode(_:)))
            item.label = writingString("mode")
            item.paletteLabel = item.label
            #if compiler(>=6.4)
                if #available(macOS 27, *) { item.role = .valueSelection }
            #endif
            item.selectedIndex = live ? 0 : 1
            item.visibilityPriority = .high
            for (i, button) in item.subitems.enumerated() {
                button.toolTip = writingString(i == 0 ? "liveHelp" : "sourceHelp") + " (⇧⌘R)"
            }
            return item
        }
        let item: NSToolbarItem
        let title: String
        let symbol: String
        switch id {
        case Tool.format, Tool.insert:
            let insert = id == Tool.insert
            let menu = NSMenuToolbarItem(itemIdentifier: id)
            title = writingString(insert ? "insert" : "format")
            let commands = NSMenu(title: title)
            Self.addCommands(to: commands, insert: insert, target: self)
            menu.menu = commands
            symbol = insert ? "plus.circle" : "textformat"
            item = menu
        case Tool.preview:
            item = NSToolbarItem(itemIdentifier: id)
            title = previewTitle
            symbol = previewSymbol
            item.visibilityPriority = .high
            item.action = #selector(togglePreview(_:))
            item.target = self
        case Tool.save:
            item = NSToolbarItem(itemIdentifier: id)
            title = writingString("save")
            symbol = "square.and.arrow.down"
            item.action = #selector(saveMarkdown(_:))
            item.target = self
        default: return nil
        }
        item.label = title
        item.paletteLabel = title
        let shortcut = id == Tool.save ? " (⌘S)" : (id == Tool.preview ? " (⇧⌘P)" : "")
        item.toolTip = title + shortcut
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        return item
    }

    func updateWritingToolbar() {
        for item in host?.toolbar?.items ?? [] {
            if item.itemIdentifier == Tool.modes { (item as? NSToolbarItemGroup)?.selectedIndex = live ? 0 : 1 }
            if item.itemIdentifier == Tool.preview {
                let title = previewTitle
                item.label = title
                item.paletteLabel = title
                item.toolTip = title + " (⇧⌘P)"
                item.image = NSImage(systemSymbolName: previewSymbol, accessibilityDescription: title)
            }
        }
    }

    private var canFormat: Bool {
        canPerformCommands && host?.firstResponder === editor && editor.selectedRanges.count == 1
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == Tool.modes { return canPerformCommands && !largeDocument }
        if item.itemIdentifier == Tool.insert || item.itemIdentifier == Tool.format { return canFormat }
        return canPerformCommands && (item.itemIdentifier != Tool.save || hasChanges || draft.fileURL == nil)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(formatMarkdown(_:)): return canFormat
        case #selector(toggleTask(_:)):
            let task = canFormat ? editor.currentTask : nil
            item.title = writingString(task?.checked == true ? "reopenTask" : "completeTask")
            return task != nil
        case #selector(findInDocument(_:)):
            return canPerformCommands && findTarget.allowsFindAction(item)
        case #selector(toggleSource(_:)):
            item.state = live ? .off : .on
            return canPerformCommands && !largeDocument
        case #selector(togglePreview(_:)):
            item.title = previewTitle
            item.state = showsPreview ? .on : .off
        case #selector(saveMarkdown(_:)): return canPerformCommands && (hasChanges || draft.fileURL == nil)
        default: break
        }
        return canPerformCommands
    }
}
