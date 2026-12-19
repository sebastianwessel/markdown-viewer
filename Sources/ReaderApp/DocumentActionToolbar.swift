import AppKit

@MainActor
final class DocumentActionToolbar: NSObject {
    private let documentURL: () -> URL?
    private let editor: () -> EditorMenu?
    private weak var shareItem: NSSharingServicePickerToolbarItem?
    private weak var editorItem: NSMenuToolbarItem?

    init(documentURL: @escaping () -> URL?, editor: @escaping () -> EditorMenu?) {
        self.documentURL = documentURL
        self.editor = editor
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: EditorMenu.preferredApplicationDidChange, object: nil)
    }

    func makeEditorItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        let label = localized("Open in Editor")
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: label)
        item.target = self
        item.menu.title = label
        item.menu.delegate = editor()
        item.autovalidates = false
        editorItem = item
        refresh()
        return item
    }

    func makeShareItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSSharingServicePickerToolbarItem(itemIdentifier: identifier)
        item.delegate = self
        item.label = localized("Share")
        item.paletteLabel = item.label
        item.toolTip = documentURL() == nil ? localized("toolbar.originalUnavailable") : item.label
        item.autovalidates = false
        item.isEnabled = documentURL() != nil
        shareItem = item
        return item
    }

    @objc func refresh() {
        let enabled = documentURL() != nil
        let current = editor()
        if editorItem?.menu.delegate !== current { editorItem?.menu.removeAllItems() }
        editorItem?.menu.delegate = current
        // On first use the item goes directly to the list of editors. A later
        // click opens the remembered editor, with the list in the native menu.
        let preferred = current?.preferredApplication
        editorItem?.action = preferred == nil ? nil : #selector(openEditor)
        // The menu remains a visible affordance before an editor is chosen.
        editorItem?.showsIndicator = true
        editorItem?.isEnabled = enabled && current != nil
        shareItem?.isEnabled = enabled
        if !enabled {
            editorItem?.toolTip = localized("toolbar.originalUnavailable")
            shareItem?.toolTip = localized("toolbar.originalUnavailable")
        } else {
            editorItem?.toolTip = preferred.map {
                String(format: localized("Open in %@"), FileManager.default.displayName(atPath: $0.path))
            } ?? localized("Choose Editor…")
            shareItem?.toolTip = localized("Share")
        }
    }

    @objc private func openEditor() {
        guard documentURL() != nil else { return }
        guard editor()?.openPreferred() != true else { return }
        refresh()
    }
}

extension DocumentActionToolbar: NSSharingServicePickerToolbarItemDelegate {
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        documentURL().map { [$0] } ?? []
    }
}
