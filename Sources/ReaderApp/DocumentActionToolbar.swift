import AppKit

/// Resolve file actions when the menu opens. A window can change documents or
/// display a deleted revision without replacing its toolbar.
@MainActor
final class DocumentActionToolbar: NSObject, NSMenuDelegate {
    private weak var reader: ReaderWindow?
    private var sharingPicker: NSSharingServicePicker?

    init(reader: ReaderWindow) {
        self.reader = reader
    }

    static func moreItem(in window: NSWindow) -> NSMenuToolbarItem? {
        guard let toolbar = window.toolbar, toolbar.isVisible else { return nil }
        return toolbar.items.compactMap { $0 as? NSMenuToolbarItem }.first { $0.menu.delegate is DocumentActionToolbar }
    }

    // More and File use distinct menu items. AppKit never allows the same
    // NSMenuItem to be attached to two parents.
    static func editorItem() -> NSMenuItem {
        let item = NSMenuItem(title: localized("Open in Editor"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        return item
    }

    static func shareItem(using picker: NSSharingServicePicker?) -> NSMenuItem {
        if let share = picker?.standardShareMenuItem { return share }
        let share = NSMenuItem(title: localized("Share"), action: nil, keyEquivalent: "")
        share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        share.toolTip = localized("toolbar.originalUnavailable")
        share.isEnabled = false
        return share
    }

    func makeItem(identifier: NSToolbarItem.Identifier) -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        let title = localized("More")
        item.label = title
        item.paletteLabel = title
        item.toolTip = title
        item.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: title)
        item.showsIndicator = false
        item.autovalidates = false
        item.visibilityPriority = .high
        let actions = NSMenu(title: title)
        actions.delegate = self
        menuNeedsUpdate(actions)
        item.menu = actions
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        guard let reader else { return }
        if reader.exploreActive || reader.exploreAvailable {
            let resume = reader.relatedPassages.hasWorkspace && !reader.exploreActive
            let title = passageString(reader.exploreInspectorVisible ? "close" : resume ? "resume" : "related")
            let explore = menu.addItem(
                withTitle: title, action: #selector(ReaderWindow.toggleExploreInspector(_:)), keyEquivalent: "")
            explore.image = NSImage(systemSymbolName: "safari", accessibilityDescription: title)
            explore.target = reader
            explore.isHidden = false
            menu.addItem(.separator())
        }
        sharingPicker = nil
        if reader.writer == nil {
            appendSavedFileActions(to: menu, reader: reader)
            let images = reader.comparison.visibleReaders.compactMap { $0.remoteImageAction }
            if !images.isEmpty {
                let item = menu.addItem(
                    withTitle: localized("images.load"), action: #selector(loadImages(_:)), keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "photo.badge.arrow.down", accessibilityDescription: nil)
                item.toolTip = Set(images.flatMap(\.hosts)).sorted().joined(separator: ", ")
                item.target = self
                item.representedObject = images.map(\.load)
            }
            menu.addItem(.separator())
        }
        let choices = ReadingPreferences.shared.makeAppearanceMenu()
        let appearance = menu.addItem(withTitle: choices.title, action: nil, keyEquivalent: "")
        appearance.isHidden = false
        appearance.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        appearance.submenu = choices

        guard reader.writer == nil || reader.writer?.editor.style.header.length != 0 else { return }
        let info = menu.addItem(
            withTitle: localized("Document properties"), action: #selector(ReaderWindow.showDocumentProperties(_:)),
            keyEquivalent: "")
        info.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        info.target = reader
        info.isEnabled = reader.validateMenuItem(info)
        if !info.isEnabled { info.toolTip = localized("properties.unavailable") }
    }

    @objc private func loadImages(_ sender: NSMenuItem) {
        guard let actions = sender.representedObject as? [@MainActor () -> Void] else { return }
        for load in actions { load() }
    }

    private func appendSavedFileActions(to menu: NSMenu, reader: ReaderWindow) {
        let original = reader.availableOriginalURL
        let edit = Self.editorItem()
        menu.addItem(edit)
        // The attached pull-down hides the first item when rebuilding its menu.
        edit.isHidden = false
        if original != nil, let editor = reader.editor {
            edit.submenu = NSMenu(title: edit.title)
            edit.submenu?.delegate = editor
        } else {
            edit.isEnabled = false
            edit.toolTip = localized("toolbar.originalUnavailable")
        }

        sharingPicker = original.map { NSSharingServicePicker(items: [$0]) }
        menu.addItem(Self.shareItem(using: sharingPicker))
    }
}
