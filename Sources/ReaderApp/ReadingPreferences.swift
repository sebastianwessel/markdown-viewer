import AppKit
import ReaderRendering

@MainActor
final class ReadingPreferences: NSObject, NSMenuItemValidation {
    static let shared = ReadingPreferences()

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
        Theme(rawValue: UserDefaults.standard.string(forKey: "ReaderTheme") ?? "") ?? .system
    }
    var textSize: ReaderTextSize {
        ReaderTextSize(rawValue: UserDefaults.standard.integer(forKey: "ReaderTextSize")) ?? .standard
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
        let sizeMenu = NSMenu(title: localized("Text Size"))
        viewMenu.addItem(withTitle: sizeMenu.title, action: nil, keyEquivalent: "").submenu = sizeMenu
        for size in ReaderTextSize.allCases {
            let title = String(format: localized("%d pt"), size.rawValue)
            let item = sizeMenu.addItem(withTitle: title, action: #selector(chooseSize(_:)), keyEquivalent: "")
            item.tag = size.rawValue
            item.target = self
            item.state = size == textSize ? .on : .off
        }
    }

    @objc private func chooseTheme(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let choice = Theme(rawValue: value) else { return }
        if theme != choice {
            UserDefaults.standard.set(choice.rawValue, forKey: "ReaderTheme")
            applyAppearance()
        }
        markChoice(sender)
    }

    @objc private func chooseSize(_ sender: NSMenuItem) {
        guard let size = ReaderTextSize(rawValue: sender.tag) else { return }
        if textSize != size {
            UserDefaults.standard.set(size.rawValue, forKey: "ReaderTextSize")
            sizeChanged?(size)
        }
        markChoice(sender)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(chooseTheme(_:)):
            item.state = (item.representedObject as? String) == theme.rawValue ? .on : .off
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
