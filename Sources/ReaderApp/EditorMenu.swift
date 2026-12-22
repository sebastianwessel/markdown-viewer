import AppKit
import CoreServices
import UniformTypeIdentifiers

@MainActor
final class EditorMenu: NSObject, NSMenuDelegate, NSOpenSavePanelDelegate {
    private let file: URL
    private let preference = "preferredEditorBundleID"

    private var preferredApplication: URL? {
        UserDefaults.standard.string(forKey: preference).flatMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
    }

    weak var window: NSWindow?

    init(file: URL) { self.file = file }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populate(
            menu, candidates: NSWorkspace.shared.urlsForApplications(toOpen: file), preferred: preferredApplication)
    }

    func populate(_ menu: NSMenu, candidates: [URL], preferred: URL?) {
        menu.removeAllItems()
        // Check the editor role for this file. A viewer can edit unrelated document types.
        var seen = Set([Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path])
        if let preferred { seen.insert(preferred.standardizedFileURL.resolvingSymlinksInPath().path) }
        var apps = candidates.filter { app in
            let path = app.standardizedFileURL.resolvingSymlinksInPath().path
            guard !seen.contains(path) else { return false }
            var accepts: DarwinBoolean = false
            let status = LSCanURLAcceptURL(file as CFURL, app as CFURL, .editor, .acceptDefault, &accepts)
            return status == noErr && accepts.boolValue && seen.insert(path).inserted
        }.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
        // Keep an explicit Choose Editor selection even if the app doesn't register Markdown.
        if let preferred, !isReader(preferred) { apps.insert(preferred, at: 0) }
        for app in apps {
            let item = menu.addItem(withTitle: displayName(app), action: #selector(openEditor(_:)), keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.toolTip = app.path
            item.target = self
            item.representedObject = app
            item.state = app == preferred ? .on : .off
        }
        if !apps.isEmpty { menu.addItem(.separator()) }
        let choose = menu.addItem(
            withTitle: localized("Choose Editor…"), action: #selector(chooseEditor(_:)), keyEquivalent: "")
        choose.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        choose.target = self
    }

    private func isReader(_ app: URL) -> Bool {
        app.standardizedFileURL.resolvingSymlinksInPath()
            == Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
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
                if let id = Bundle(url: app)?.bundleIdentifier,
                    UserDefaults.standard.string(forKey: self.preference) != id
                {
                    UserDefaults.standard.set(id, forKey: self.preference)
                }
            }
        }
    }
}
