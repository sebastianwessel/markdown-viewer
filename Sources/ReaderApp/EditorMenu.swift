import AppKit
import CoreServices
import UniformTypeIdentifiers

@MainActor
final class EditorMenu: NSObject, NSMenuDelegate, NSOpenSavePanelDelegate {
    static let preferredApplicationDidChange = Notification.Name("ReaderPreferredEditorDidChange")
    private let file: URL
    private let preference = "preferredEditorBundleID"

    var preferredApplication: URL? {
        guard let app = UserDefaults.standard.string(forKey: preference).flatMap({
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }), !isReader(app) else { return nil }
        return app
    }

    weak var window: NSWindow?

    init(file: URL) { self.file = file }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let installed = LSCopyApplicationURLsForURL(file as CFURL, .editor)?.takeRetainedValue() as? [URL] ?? []
        let remembered = preferredApplication
        let apps = Set(installed + [remembered].compactMap { $0 })
            .filter { !isReader($0) }
            .sorted { first, second in
                if (first == remembered) != (second == remembered) { return first == remembered }
                return displayName(first).localizedStandardCompare(displayName(second)) == .orderedAscending
            }
        for app in apps {
            let item = menu.addItem(withTitle: displayName(app), action: #selector(openEditor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            item.state = app == remembered ? .on : .off
        }
        if !apps.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: localized("Choose Editor…"), action: #selector(chooseEditor(_:)), keyEquivalent: "").target = self
    }

    func openPreferred() -> Bool {
        guard let app = preferredApplication else { return false }
        open(app)
        return true
    }

    private func isReader(_ app: URL) -> Bool {
        app.standardizedFileURL.resolvingSymlinksInPath() == Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func displayName(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path)
    }

    @objc private func openEditor(_ sender: NSMenuItem) {
        if let app = sender.representedObject as? URL { open(app) }
    }

    @objc private func chooseEditor(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.delegate = self
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.title = localized("Choose Editor…")
        panel.message = localized("Choose an application to edit this Markdown file.")
        panel.prompt = localized("Open in Editor")
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let app = panel.url { self.open(app) }
        }
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool { !isReader(url) }

    private func open(_ app: URL) {
        guard !isReader(app) else { return }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in
            DispatchQueue.main.async {
                if let error {
                    ProblemReporter.shared.present(error, during: .editing, in: self.window)
                    return
                }
                if let id = Bundle(url: app)?.bundleIdentifier, UserDefaults.standard.string(forKey: self.preference) != id {
                    UserDefaults.standard.set(id, forKey: self.preference)
                    NotificationCenter.default.post(name: Self.preferredApplicationDidChange, object: nil)
                }
            }
        }
    }
}
