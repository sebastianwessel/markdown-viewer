import AppKit
import ReaderRendering

@MainActor
final class ReadingPreferences: NSObject, NSMenuItemValidation {
    private enum Theme: String, CaseIterable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"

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

    func addItems(to viewMenu: NSMenu) {
        func submenu(_ key: String) -> NSMenu {
            let item = viewMenu.addItem(withTitle: localized(key), action: nil, keyEquivalent: "")
            let menu = NSMenu(title: item.title)
            item.submenu = menu
            return menu
        }
        let appearanceMenu = submenu("Appearance")
        for choice in Theme.allCases {
            let item = appearanceMenu.addItem(withTitle: localized(choice.rawValue), action: #selector(chooseTheme(_:)), keyEquivalent: "")
            item.representedObject = choice.rawValue
            item.target = self
            item.state = choice == theme ? .on : .off
        }
        let sizeMenu = submenu("Text Size")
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
