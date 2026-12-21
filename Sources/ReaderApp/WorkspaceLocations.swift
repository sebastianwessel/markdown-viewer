import AppKit
import ReaderRendering

/// Navigation shortcuts are inert until a user picks a location. Never enumerate
/// Home or probe a protected folder to populate the launch window.
@MainActor
final class WorkspaceLocations: NSObject {
    let menu = NSPopUpButton(frame: .zero, pullsDown: true)
    let places = NSStackView()
    var openDocument: (() -> Void)?
    var openFolder: (() -> Void)?
    var browse: ((URL) -> Void)?
    private var location: URL?
    private let favoritesHelp = sidebarString("finderFavoritesHelp")

    override init() {
        super.init()
        menu.identifier = .init("workspaceLocation")
        menu.isBordered = false
        menu.alignment = .left
        menu.font = .systemFont(ofSize: 13, weight: .semibold)
        menu.cell?.lineBreakMode = .byTruncatingMiddle
        menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        menu.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
        places.orientation = .vertical
        places.alignment = .leading
        places.spacing = 4
        addShortcut(localized("Open Folder…"), symbol: "folder.badge.plus", action: #selector(chooseFolder))
        // The system Open panel owns Finder's sidebar and grants access to the chosen URLs.
        let favorites = addShortcut(
            sidebarString("Finder Favorites…"), symbol: "star", action: #selector(chooseDocument))
        favorites.toolTip = favoritesHelp
        favorites.setAccessibilityHelp(favoritesHelp)
        if ReaderDistribution.current.supportsExternalTools {
            let heading = NSTextField(labelWithString: sidebarString("Locations"))
            heading.font = .systemFont(ofSize: 12, weight: .semibold)
            heading.textColor = .secondaryLabelColor
            if let last = places.arrangedSubviews.last { places.setCustomSpacing(16, after: last) }
            places.addArrangedSubview(heading)
            let manager = FileManager.default
            addPlace(manager.homeDirectoryForCurrentUser, title: sidebarString("Home"), symbol: "house")
            for (directory, name, symbol) in [
                (FileManager.SearchPathDirectory.desktopDirectory, "Desktop", "desktopcomputer"),
                (.documentDirectory, "Documents", "doc"),
                (.downloadsDirectory, "Downloads", "arrow.down.circle"),
            ] {
                if let url = manager.urls(for: directory, in: .userDomainMask).first {
                    addPlace(url, title: sidebarString(name), symbol: symbol)
                }
            }
        }
        menu.isHidden = true
    }

    private func addPlace(_ url: URL, title: String, symbol: String) {
        let button = addShortcut(title, symbol: symbol, action: #selector(selectShortcut(_:)))
        button.cell?.representedObject = url
        button.toolTip = url.path
    }

    @discardableResult
    private func addShortcut(_ title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .recessed
        button.showsBorderOnlyWhileMouseInside = true
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.alignment = .left
        button.cell?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        places.addArrangedSubview(button)
        button.widthAnchor.constraint(equalTo: places.widthAnchor).isActive = true
        button.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        return button
    }

    /// Keep a familiar name on the first line. Only ambiguous destinations need
    /// a visible path. Neither recent documents nor folders require a disk read.
    static func addDestinations(_ urls: [URL], to menu: NSMenu, target: AnyObject, action: Selector) {
        let names = Dictionary(grouping: urls, by: \.lastPathComponent)
        for url in urls {
            let name = url.lastPathComponent
            let item = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
            if names[name]?.count != 1 {
                let directory = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                if #available(macOS 14.4, *) {
                    item.subtitle = directory
                } else {
                    item.title = "\(name) — \(directory)"
                }
            }
            item.image =
                url.hasDirectoryPath
                ? NSImage(systemSymbolName: "folder", accessibilityDescription: nil) : ProjectFileIcon.image(for: url)
            item.toolTip = url.path
            item.representedObject = url
            item.target = target
            item.isEnabled = true
        }
    }

    func display(_ folder: URL) {
        guard location != folder else { return }
        location = folder
        places.isHidden = true
        menu.isHidden = false
        menu.removeAllItems()
        menu.addItem(withTitle: folder.lastPathComponent)
        menu.item(at: 0)?.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menu.toolTip = folder.path
        menu.setAccessibilityLabel(sidebarString("Browse folders"))
        menu.setAccessibilityValue(folder.path)
        guard let list = menu.menu else { return }
        let open = list.addItem(
            withTitle: localized("welcome.open"), action: #selector(chooseDocument), keyEquivalent: "")
        open.target = self
        open.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        open.toolTip = favoritesHelp
        if #available(macOS 14.4, *) { open.subtitle = sidebarString("Includes Finder Favorites") }
        let choose = list.addItem(
            withTitle: localized("Open Folder…"), action: #selector(chooseFolder), keyEquivalent: "")
        choose.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)
        choose.target = self
        var parent = folder.deletingLastPathComponent()
        var ancestors = [URL]()
        while parent.path != "/" && parent.path != "" {
            ancestors.append(parent)
            let next = parent.deletingLastPathComponent()
            if next == parent { break }
            parent = next
        }
        if !ancestors.isEmpty { list.addItem(.separator()) }
        Self.addDestinations(ancestors, to: list, target: self, action: #selector(selectParent(_:)))
    }

    @objc private func chooseDocument() { openDocument?() }
    @objc private func chooseFolder() { openFolder?() }
    @objc private func selectShortcut(_ button: NSButton) {
        if let folder = button.cell?.representedObject as? URL { browse?(folder) }
    }

    @objc private func selectParent(_ item: NSMenuItem) {
        if let folder = item.representedObject as? URL { browse?(folder) }
    }
}
