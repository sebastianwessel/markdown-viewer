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
        let original = reader.availableOriginalURL
        let edit = menu.addItem(withTitle: localized("Open in Editor"), action: nil, keyEquivalent: "")
        // The attached pull-down hides the first item when rebuilding its menu.
        edit.isHidden = false
        edit.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        if original != nil, let editor = reader.editor {
            edit.submenu = NSMenu(title: edit.title)
            edit.submenu?.delegate = editor
        } else {
            edit.isEnabled = false
            edit.toolTip = localized("toolbar.originalUnavailable")
        }

        // File → Share owns its own standard menu item. AppKit menu items
        // cannot be mounted in two menus simultaneously.
        sharingPicker = original.map { NSSharingServicePicker(items: [$0]) }
        if let share = sharingPicker?.standardShareMenuItem {
            menu.addItem(share)
        } else {
            let share = menu.addItem(withTitle: localized("Share"), action: nil, keyEquivalent: "")
            share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            share.toolTip = localized("toolbar.originalUnavailable")
            share.isEnabled = false
        }

        menu.addItem(.separator())
        let choices = ReadingPreferences.shared.makeAppearanceMenu()
        let appearance = menu.addItem(withTitle: choices.title, action: nil, keyEquivalent: "")
        appearance.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        appearance.submenu = choices

        let info = menu.addItem(
            withTitle: localized("Document properties"), action: #selector(ReaderWindow.showDocumentProperties(_:)),
            keyEquivalent: "")
        info.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        info.target = reader
        info.isEnabled = reader.validateMenuItem(info)
        if !info.isEnabled { info.toolTip = localized("properties.unavailable") }
    }
}
