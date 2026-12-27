import AppKit

extension WritingWindow: NSMenuItemValidation {
    static func addCommands(to menu: NSMenu, insert: Bool? = nil, target: AnyObject? = nil) {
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

    @objc func toggleSource(_ sender: Any?) {
        setLive((sender as? NSSegmentedControl).map { $0.selectedSegment == 0 } ?? !live)
    }

    @objc func undoMarkdown(_ sender: Any?) { performHistory(redo: false) }
    @objc func redoMarkdown(_ sender: Any?) { performHistory(redo: true) }

    func canChangeHistory(redo: Bool) -> Bool {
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

    @objc func findInDocument(_ sender: NSMenuItem) {
        guard validateMenuItem(sender) else { return }
        visibleText.performTextFinderAction(sender)
    }

    func saveMenu() -> NSMenu {
        let menu = NSMenu(title: writingString("save"))
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let command = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            command.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            command.target = self
        }
        add(writingString("saveAs"), "square.and.arrow.down.on.square", #selector(saveMarkdownAs(_:)))
        if hasChanges {
            menu.addItem(.separator())
            add(revertTitle, "arrow.uturn.backward.circle", #selector(revertToSaved(_:)))
        }
        return menu
    }

    @objc func updateDraftControls() {
        guard let host, let readerOwner, readerOwner.writer === self else { return }
        let subtitle = [
            hasChanges ? writingString("edited") : nil, largeDocument ? writingString("largeDocument") : nil,
        ].compactMap { $0 }.joined(separator: " · ")
        if host.subtitle != subtitle { host.subtitle = subtitle }
        readerOwner.updateEditingStatus(subtitle)
        readerOwner.fileBar.updateDraft(self)
    }

    func updateWritingToolbar() {
        updateDraftControls()
        readerOwner?.refreshModePicker()
    }

    private var canFormat: Bool {
        mode == .edit && canPerformCommands && host?.firstResponder === editor && editor.selectedRanges.count == 1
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
            return editor.validate(command, for: item)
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
