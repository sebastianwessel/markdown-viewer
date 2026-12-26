import AppKit

extension WritingWindow: NSMenuItemValidation, NSToolbarItemValidation {
    private enum Tool {
        static let undo = NSToolbarItem.Identifier("undoMarkdown")
        static let redo = NSToolbarItem.Identifier("redoMarkdown")
        static let modes = NSToolbarItem.Identifier("writingStyle")
        static let format = NSToolbarItem.Identifier("formatMarkdown")
        static let insert = NSToolbarItem.Identifier("insertMarkdown")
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
                if case .format(.quote) = choice.command {
                    let title = writingString("alert")
                    let parent = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
                    parent.image = NSImage(systemSymbolName: "exclamationmark.bubble", accessibilityDescription: nil)
                    let alerts = NSMenu(title: title)
                    parent.submenu = alerts
                    let conversions = [
                        Choices.Choice("alert.quote", "text.quote", .format(.alertQuote)),
                        Choices.Choice("alert.plain", "text.alignleft", .format(.alertPlain)),
                    ]
                    for option in Choices.alerts + conversions {
                        if case .format(.alertQuote) = option.command { alerts.addItem(.separator()) }
                        let child = alerts.addItem(
                            withTitle: option.title, action: #selector(formatMarkdown(_:)), keyEquivalent: "")
                        child.image = NSImage(systemSymbolName: option.symbol, accessibilityDescription: nil)
                        child.representedObject = option.command
                        child.target = target
                    }
                }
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

    @objc func undoMarkdown(_ sender: Any?) { performHistory(redo: false) }
    @objc func redoMarkdown(_ sender: Any?) { performHistory(redo: true) }

    private func canChangeHistory(redo: Bool) -> Bool {
        guard mode == .edit, canPerformCommands, let manager = editor.undoManager, !manager.isUndoing,
            !manager.isRedoing
        else { return false }
        return redo ? manager.canRedo : manager.canUndo
    }

    private func performHistory(redo: Bool) {
        guard canChangeHistory(redo: redo), host?.makeFirstResponder(editor) == true else { return }
        editor.breakUndoCoalescing()
        if redo { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
        editor.scrollRangeToVisible(editor.selectedRange())
        updateDraftControls()
    }

    @objc private func toggleTask(_ sender: Any?) {
        if canFormat { editor.toggleTask() }
    }

    @objc private func changeMode(_ sender: NSToolbarItemGroup) {
        setLive(sender.selectedIndex == 0)
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        guard validateMenuItem(sender) else { return }
        visibleText.performTextFinderAction(sender)
    }

    func updateWritingToolbarLayout(compact: Bool) {
        guard let items = host?.toolbar?.items else { return }
        let item = items.first { $0.itemIdentifier == Tool.modes } as? NSToolbarItemGroup
        item?.useCompactSymbols(["textformat", "chevron.left.forwardslash.chevron.right"], when: compact)
        // The split arrow alone can push Save into overflow. Preserve the
        // primary action, and keep secondary commands in the File menu.
        if let save = items.first(where: { $0.itemIdentifier == Tool.save }) as? NSMenuToolbarItem,
            save.showsIndicator == compact
        {
            save.showsIndicator = !compact
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Keep Save at the trailing edge, apart from the editing controls.
        // AppKit reclaims the gap before moving commands into overflow.
        [
            .flexibleSpace, Tool.modes, .space, Tool.undo, Tool.redo,
            Tool.format, Tool.insert, .flexibleSpace, Tool.save,
        ]
    }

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
            item.controlRepresentation = .expanded
            item.visibilityPriority = .init(rawValue: 1900)
            for (i, button) in item.subitems.enumerated() {
                button.toolTip = writingString(i == 0 ? "liveHelp" : "sourceHelp") + " (⇧⌘R)"
            }
            return item
        }
        let item: NSToolbarItem
        let title: String
        let symbol: String
        switch id {
        case Tool.undo, Tool.redo:
            let redo = id == Tool.redo
            item = NSToolbarItem(itemIdentifier: id)
            title = localized(redo ? "Redo" : "Undo")
            symbol = redo ? "arrow.uturn.forward" : "arrow.uturn.backward"
            item.action = redo ? #selector(redoMarkdown(_:)) : #selector(undoMarkdown(_:))
            item.target = self
            item.visibilityPriority = .high
            item.isEnabled = canChangeHistory(redo: redo)
        case Tool.format, Tool.insert:
            let insert = id == Tool.insert
            let menu = NSMenuToolbarItem(itemIdentifier: id)
            title = writingString(insert ? "insert" : "format")
            let commands = NSMenu(title: title)
            Self.addCommands(to: commands, insert: insert, target: self)
            menu.menu = commands
            symbol = insert ? "plus.circle" : "textformat"
            item = menu
        case Tool.save:
            let save = NSMenuToolbarItem(itemIdentifier: id)
            save.target = self
            configureSave(save)
            return save
        default: return nil
        }
        item.label = title
        item.paletteLabel = title
        switch id {
        case Tool.undo: item.toolTip = title + " (⌘Z)"
        case Tool.redo: item.toolTip = title + " (⇧⌘Z)"
        default: item.toolTip = title
        }
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        return item
    }

    private func saveMenu() -> NSMenu {
        let menu = NSMenu(title: writingString("save"))
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let command = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            command.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            command.target = self
        }
        // AppKit reuses this menu for overflow, where the primary button is
        // unavailable. Keep its direct action reachable in that presentation.
        if hasChanges { add(writingString("save"), "square.and.arrow.down", #selector(saveMarkdown(_:))) }
        add(writingString("saveAs"), "square.and.arrow.down.on.square", #selector(saveMarkdownAs(_:)))
        if hasChanges {
            menu.addItem(.separator())
            add(revertTitle, "arrow.uturn.backward.circle", #selector(revertToSaved(_:)))
        }
        return menu
    }

    /// With no pending edits on disk, keep Save As reachable. The native
    /// split button becomes a menu until there's something to save again.
    private func configureSave(_ item: NSMenuToolbarItem) {
        let primary = hasChanges || draft.fileURL == nil
        let title = writingString(primary ? "save" : "saveAs")
        let symbol = primary ? "square.and.arrow.down" : "square.and.arrow.down.on.square"
        item.label = title
        item.paletteLabel = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.style = hasChanges ? .prominent : .plain
        // On narrow windows, keep Save ahead of Explore while edits are pending.
        item.visibilityPriority = .init(rawValue: hasChanges ? 1850 : 1750)
        item.action = primary ? #selector(saveMarkdown(_:)) : nil
        item.toolTip = title + (primary ? " (⌘S)" : " (⇧⌘S)")
        item.menu = saveMenu()
    }

    @objc func updateDraftControls() {
        guard let host, host.toolbar?.identifier == "DocumentationEditing" else { return }
        let subtitle = [
            hasChanges ? writingString("edited") : nil, largeDocument ? writingString("largeDocument") : nil,
        ].compactMap { $0 }.joined(separator: " · ")
        if host.subtitle != subtitle { host.subtitle = subtitle }
        readerOwner?.updateEditingStatus(subtitle)
        for item in host.toolbar?.items ?? [] {
            switch item.itemIdentifier {
            case Tool.undo, Tool.redo:
                item.isEnabled = canChangeHistory(redo: item.itemIdentifier == Tool.redo)
            case Tool.save:
                guard let save = item as? NSMenuToolbarItem else { continue }
                let revert = save.menu.items.first { $0.action == #selector(revertToSaved(_:)) }
                if (save.action != nil) != (hasChanges || draft.fileURL == nil)
                    || revert?.title != (hasChanges ? revertTitle : nil)
                {
                    configureSave(save)
                }
                save.isEnabled = canPerformCommands
            default: break
            }
        }
    }

    func updateWritingToolbar() {
        updateDraftControls()
        for item in host?.toolbar?.items ?? [] {
            if [Tool.modes, Tool.undo, Tool.redo, Tool.insert, Tool.format].contains(item.itemIdentifier) {
                item.isHidden = mode != .edit || readerOwner?.workspaceDestination != .work
            }
            if item.itemIdentifier == ReaderToolbar.findID {
                item.isHidden = mode == .edit || readerOwner?.workspaceDestination != .work
            }
            if item.itemIdentifier == Tool.modes { (item as? NSToolbarItemGroup)?.selectedIndex = live ? 0 : 1 }
        }
    }

    private var canFormat: Bool {
        mode == .edit && canPerformCommands && host?.firstResponder === editor && editor.selectedRanges.count == 1
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == Tool.undo || item.itemIdentifier == Tool.redo {
            return canChangeHistory(redo: item.itemIdentifier == Tool.redo)
        }
        if item.itemIdentifier == Tool.modes { return mode == .edit && canPerformCommands && !largeDocument }
        if item.itemIdentifier == Tool.insert || item.itemIdentifier == Tool.format { return canFormat }
        return canPerformCommands
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoMarkdown(_:)): return canChangeHistory(redo: false)
        case #selector(redoMarkdown(_:)): return canChangeHistory(redo: true)
        case #selector(revertToSaved(_:)):
            item.title = revertTitle
            return canRevertToSaved
        case #selector(formatMarkdown(_:)):
            guard canFormat, !editor.hasMarkedText(),
                let command = item.representedObject as? MarkdownWritingChooser.Command
            else { return false }
            lazy var input = MarkdownWritingInput(source: editor.string, selection: editor.selectedRange())
            switch command {
            case .format(let style) where style == .details || style == .divider || style == .footnote:
                return input.canInsertExtra(style, replacingCommand: false)
            case .format(.alert(let kind)):
                let context = input.alertContext
                item.state = context?.kind == kind ? .on : .off
                return context != nil
            case .format(.alertQuote), .format(.alertPlain):
                return input.alertContext?.kind != nil
            default: return true
            }
        case #selector(toggleTask(_:)):
            let task = canFormat ? editor.currentTask : nil
            item.title = writingString(task?.checked == true ? "reopenTask" : "completeTask")
            return task != nil
        case #selector(findInDocument(_:)):
            return canPerformCommands && visibleText.allowsFindAction(item)
        case #selector(toggleSource(_:)):
            item.title = writingString(live ? "sourceMode" : "liveMode")
            return mode == .edit && canPerformCommands && !largeDocument
        case #selector(saveMarkdown(_:)): return canPerformCommands && (hasChanges || draft.fileURL == nil)
        default: break
        }
        return canPerformCommands
    }
}
