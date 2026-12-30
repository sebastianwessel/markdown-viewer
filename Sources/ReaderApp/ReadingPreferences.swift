import AppKit
import ReaderRendering

@MainActor
final class ReadingPreferences: NSObject, NSMenuItemValidation {
    static let shared = ReadingPreferences()
    static let changed = Notification.Name("ReadingPreferences.changed")
    static let themeKey = "ReaderTheme"
    static let textSizeKey = "ReaderTextSize"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Theme: String, CaseIterable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"

        var symbol: String {
            switch self {
            case .system: return "circle.lefthalf.filled"
            case .light: return "sun.max"
            case .dark: return "moon.stars"
            }
        }

        var appearance: NSAppearance? {
            switch self {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }
    }

    private var theme: Theme {
        Theme(rawValue: defaults.string(forKey: Self.themeKey) ?? "") ?? .system
    }
    var textSize: ReaderTextSize {
        ReaderTextSize(rawValue: defaults.integer(forKey: Self.textSizeKey)) ?? .standard
    }
    var sizeChanged: ((ReaderTextSize) -> Void)?

    func applyAppearance() {
        NSApp.appearance = theme.appearance
    }

    func makeAppearanceMenu() -> NSMenu {
        let menu = NSMenu(title: localized("Appearance"))
        for choice in Theme.allCases {
            let item = menu.addItem(
                withTitle: localized(choice.rawValue), action: #selector(chooseTheme(_:)), keyEquivalent: ""
            )
            item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
            item.representedObject = choice.rawValue
            item.target = self
            item.state = choice == theme ? .on : .off
        }
        return menu
    }

    func addItems(to viewMenu: NSMenu) {
        let appearance = makeAppearanceMenu()
        viewMenu.addItem(withTitle: appearance.title, action: nil, keyEquivalent: "").submenu = appearance
        let sizeMenu = makeSizeMenu(includeCommands: true)
        viewMenu.addItem(withTitle: sizeMenu.title, action: nil, keyEquivalent: "").submenu = sizeMenu
    }

    func makeSizeMenu(includeCommands: Bool = false) -> NSMenu {
        let sizeMenu = NSMenu(title: localized("Text Size"))
        if includeCommands {
            for (command, key, step) in [
                ("Make Text Bigger", "+", 1), ("Make Text Smaller", "-", -1), ("Actual Size", "0", 0),
            ] {
                let item = sizeMenu.addItem(
                    withTitle: localized(command), action: #selector(stepSize(_:)), keyEquivalent: key)
                item.tag = step
                item.target = self
            }
            sizeMenu.addItem(.separator())
        }
        for size in ReaderTextSize.allCases {
            let title = String(format: localized("%d pt"), size.rawValue)
            let item = sizeMenu.addItem(withTitle: title, action: #selector(chooseSize(_:)), keyEquivalent: "")
            item.tag = size.rawValue
            item.target = self
            item.state = size == textSize ? .on : .off
        }
        return sizeMenu
    }

    @objc private func chooseTheme(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let choice = Theme(rawValue: value) else { return }
        if theme != choice {
            defaults.set(choice.rawValue, forKey: Self.themeKey)
            applyAppearance()
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
        markChoice(sender)
    }

    @objc private func chooseSize(_ sender: NSMenuItem) {
        guard let size = ReaderTextSize(rawValue: sender.tag) else { return }
        setSize(size)
        markChoice(sender)
    }

    private func steppedSize(_ step: Int) -> ReaderTextSize? {
        let sizes = ReaderTextSize.allCases
        guard let index = sizes.firstIndex(of: textSize), sizes.indices.contains(index + step) else { return nil }
        return step == 0 ? .standard : sizes[index + step]
    }

    @objc private func stepSize(_ sender: NSMenuItem) {
        if let size = steppedSize(sender.tag) { setSize(size) }
    }

    private func setSize(_ size: ReaderTextSize) {
        guard size != textSize else { return }
        defaults.set(size.rawValue, forKey: Self.textSizeKey)
        sizeChanged?(size)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(chooseTheme(_:)):
            item.state = (item.representedObject as? String) == theme.rawValue ? .on : .off
        case #selector(stepSize(_:)): return steppedSize(item.tag) != nil
        case #selector(chooseSize(_:)):
            item.state = item.tag == textSize.rawValue ? .on : .off
        default: break
        }
        return true
    }

    private func markChoice(_ sender: NSMenuItem) {
        for item in sender.menu?.items ?? [] { item.state = item === sender ? .on : .off }
    }
}
