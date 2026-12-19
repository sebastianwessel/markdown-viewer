import ReaderRendering
import AppKit
import UniformTypeIdentifiers

// SwiftPM resolves resources separately when running the executable outside its app bundle.
private let appStringsBundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module

func localized(_ key: String) -> String {
    appStringsBundle.localizedString(forKey: key, value: nil, table: nil)
}

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var readers: [ObjectIdentifier: ReaderWindow] = [:]
    private static let delegate = Application()
    private let preferences = ReadingPreferences.shared
    #if !APP_STORE
    private let updates = UpdateController()
    #endif
    private var openPanel: NSOpenPanel?
    private let recentMenu = NSMenu()
    private let editorMenu = NSMenu()
    private let reviewMenu = NSMenu()
    private let baselineMenu = NSMenu()
    private var fileMenu: NSMenu?
    private var shareItem = NSMenuItem()
    private var editorItem = NSMenuItem()
    private var reviewItem = NSMenuItem()
    private var baselineItem = NSMenuItem()
    private var activeSharingPicker: NSSharingServicePicker?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for reader in readers.values where !reader.canLeaveDocument() {
            reader.showWindow(nil)
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        preferences.applyAppearance()
        preferences.sizeChanged = { [weak self] size in
            self?.readers.values.forEach { $0.setTextSize(size) }
        }
        NSApp.mainMenu = makeMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(sheetEnded),
            name: NSWindow.didEndSheetNotification, object: nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ReaderShortcutRouter.handle = { action in
            Self.routeShortcut(action, in: NSApp.keyWindow ?? NSApp.mainWindow)
        }
        NSApp.activate()
        #if !APP_STORE
        updates.start()
        #endif
    }

    /// Only the active reader or its own floating chat can accept a shortcut.
    /// A file chooser, sheet or unrelated window must not target a reader behind it.
    static func routeShortcut(_ action: ReaderShortcutAction, in active: NSWindow?) -> Bool {
        guard let active, !active.isSheet, active.attachedSheet == nil else { return false }
        let host = active is AssistantPanel ? active.parent : active
        guard let reader = host?.windowController as? ReaderWindow,
            active === host || reader.activeAssistant?.panel === active
        else { return false }
        return reader.performShortcut(action)
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        showOpenPanel(nil)
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showOpenPanel(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openPanel?.cancel(nil)
        for url in urls {
            if ReviewBridge.handles(url) {
                guard ReaderDistribution.current.supportsExternalTools, let request = ReviewBridge.open(url) else {
                    continue
                }
                if let reader = open(request.documentURL) {
                    reader.receiveReviewRequest(request)
                } else {
                    request.cancel()
                }
            } else if url.hasDirectoryPath {
                openFolder(url)
            } else {
                open(url)
            }
        }
    }

    @objc func showOpenPanel(_ sender: Any?) {
        if let openPanel { openPanel.makeKeyAndOrderFront(nil); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ReaderView.markdownExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        openPanel = panel
        panel.begin { [weak self] result in
            self?.openPanel = nil
            if result == .OK { panel.urls.forEach { self?.open($0) } }
        }
    }

    @objc private func showFolderPanel(_ sender: Any?) {
        if let openPanel { openPanel.makeKeyAndOrderFront(nil); return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = localized("Open Folder")
        panel.directoryURL = (NSApp.keyWindow?.windowController as? ReaderWindow)?.root
        openPanel = panel
        panel.begin { [weak self] result in
            self?.openPanel = nil
            if result == .OK, let url = panel.url { self?.openFolder(url) }
        }
    }

    private func openFolder(_ input: URL) {
        let root = input.standardizedFileURL.resolvingSymlinksInPath()
        if let reader = readers.values.first(where: { $0.root == root }) {
            reader.folderAccessChanged()
            reader.showWindow(nil)
            return
        }
        let document = ReaderView.landingDocument(in: root)
        showReader(root: root, document: document)
    }

    @discardableResult
    private func open(_ input: URL) -> ReaderWindow? {
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        if let reader = readers.values.first(where: { $0.documentURL == url }) {
            reader.showWindow(nil)
            return reader
        }
        return showReader(root: ReaderWindow.inferredRoot(for: url), document: url)
    }

    @discardableResult
    private func showReader(root: URL, document: URL?) -> ReaderWindow? {
        do {
            let reader = try ReaderWindow(root: root, document: document, textSize: preferences.textSize)
            let id = ObjectIdentifier(reader)
            reader.documentChanged = { [weak self, weak reader] url in
                if reader?.availableOriginalURL != nil { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
                if NSApp.keyWindow?.windowController === reader { self?.updateDocumentMenus(for: reader) }
            }
            reader.didClose = { [weak self, weak reader] in
                self?.readers.removeValue(forKey: id)
                if NSApp.keyWindow?.windowController === reader { self?.updateDocumentMenus(for: nil) }
            }
            readers[id] = reader
            reader.showWindow(nil)
            if let document = reader.availableOriginalURL { NSDocumentController.shared.noteNewRecentDocumentURL(document) }
            return reader
        } catch {
            ProblemReporter.shared.present(error, during: .opening)
            return nil
        }
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        updateDocumentMenus(for: (notification.object as? NSWindow)?.windowController as? ReaderWindow)
    }

    @objc private func sheetEnded() {
        // AppKit can make the reader key before it detaches the closing sheet.
        DispatchQueue.main.async { [weak self] in
            self?.updateDocumentMenus(for: NSApp.keyWindow?.windowController as? ReaderWindow)
        }
    }

    private func updateDocumentMenus(for reader: ReaderWindow?) {
        guard let fileMenu else { return }
        let reader = reader?.window?.attachedSheet == nil ? reader : nil
        let originalAvailable = reader?.availableOriginalURL != nil
        let picker = originalAvailable ? reader?.sharingPicker : nil
        if picker !== activeSharingPicker {
            activeSharingPicker = picker
            let position = fileMenu.index(of: shareItem)
            if position >= 0 {
                fileMenu.removeItem(at: position)
                shareItem = picker?.standardShareMenuItem ?? NSMenuItem(title: localized("Share"), action: nil, keyEquivalent: "")
                fileMenu.insertItem(shareItem, at: position)
            }
        }
        shareItem.isEnabled = picker != nil
        editorItem.isEnabled = originalAvailable && reader?.editor != nil
        baselineItem.isEnabled = reader?.comparisonBaselineMenu() != nil
        reviewItem.isEnabled = reader != nil
        if let reader { reader.populateReviewMenu(reviewMenu) }
        else { reviewMenu.removeAllItems() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let activeReader = NSApp.keyWindow?.windowController as? ReaderWindow
        let reader = activeReader?.window?.attachedSheet == nil ? activeReader : nil
        if menu === recentMenu {
            recentMenu.removeAllItems()
            let urls = NSDocumentController.shared.recentDocumentURLs
            let names = Dictionary(grouping: urls, by: \.lastPathComponent)
            for url in urls {
                let name = url.lastPathComponent
                let title = names[name]?.count == 1 ? name : "\(name) — \(url.deletingLastPathComponent().path)"
                let item = menu.addItem(withTitle: title, action: #selector(openRecent(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                item.isEnabled = true
            }
            if !urls.isEmpty { menu.addItem(.separator()) }
            let clear = menu.addItem(
                withTitle: localized("Clear Menu"), action: #selector(clearRecents), keyEquivalent: "")
            clear.target = self
            clear.isEnabled = !urls.isEmpty || ReviewSidebar.hasRecents()
        } else if menu === baselineMenu {
            menu.removeAllItems()
            if let source = reader?.comparisonBaselineMenu() {
                for item in source.items {
                    source.removeItem(item)
                    menu.addItem(item)
                }
            } else {
                let item = menu.addItem(withTitle: localized("toolbar.compare"), action: nil, keyEquivalent: "")
                item.isEnabled = false
            }
        } else if menu === editorMenu {
            if reader?.availableOriginalURL != nil, let editor = reader?.editor {
                editor.menuNeedsUpdate(menu)
            } else { editorMenu.removeAllItems() }
        } else {
            updateDocumentMenus(for: reader)
        }
    }

    @objc private func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        ReviewSidebar.clearRecents()
    }

    @objc private func openRecent(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        if ReaderDistribution.current == .appStore && !FileManager.default.isReadableFile(atPath: url.path) {
            // A recent path can outlive a sandbox grant. Let the user authorize
            // this document again without requesting blanket folder access.
            showOpenPanel(nil)
            openPanel?.directoryURL = url.deletingLastPathComponent()
            openPanel?.message = String(format: localized("openRecent.authorize"), url.lastPathComponent)
            return
        }
        open(url)
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            return submenu
        }
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? localized("Markdown Viewer")
        let app = section(name)
        app.addItem(withTitle: String(format: localized("About %@"), name), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        #if !APP_STORE
        updates.addItems(to: app)
        #endif
        app.addItem(.separator())
        let services = NSMenu(title: localized("Services"))
        app.addItem(withTitle: services.title, action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        app.addItem(withTitle: String(format: localized("Hide %@"), name), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(
            withTitle: localized("Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(
            withTitle: localized("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: String(format: localized("Quit %@"), name), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = section(localized("File"))
        fileMenu = file
        file.delegate = self
        file.addItem(withTitle: localized("Open…"), action: #selector(showOpenPanel(_:)), keyEquivalent: "o").target = self
        let folder = file.addItem(withTitle: localized("Open Folder…"), action: #selector(showFolderPanel(_:)), keyEquivalent: "o")
        folder.keyEquivalentModifierMask = [.command, .shift]
        folder.target = self
        let recent = file.addItem(withTitle: localized("Open Recent"), action: nil, keyEquivalent: "")
        recent.submenu = recentMenu
        recentMenu.delegate = self
        recentMenu.autoenablesItems = false
        file.addItem(withTitle: localized("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(.separator())
        editorItem = file.addItem(withTitle: localized("Open in Editor"), action: nil, keyEquivalent: "")
        editorItem.submenu = editorMenu
        editorItem.isEnabled = false
        editorMenu.delegate = self
        file.addItem(withTitle: localized("Show in Finder"), action: #selector(ReaderWindow.showInFinder(_:)), keyEquivalent: "")
        shareItem = file.addItem(withTitle: localized("Share"), action: nil, keyEquivalent: "")
        shareItem.isEnabled = false
        file.addItem(.separator())
        file.addItem(withTitle: localized("Print…"), action: #selector(ReaderWindow.printMarkdown(_:)), keyEquivalent: "p")
        let edit = section(localized("Edit"))
        edit.addItem(withTitle: localized("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: localized("Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: localized("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: localized("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: localized("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let copyBlock = edit.addItem(withTitle: localized("Copy Code Block"), action: ReaderView.copyCodeBlockAction,
                                     keyEquivalent: "c")
        copyBlock.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(withTitle: localized("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let find = edit.addItem(
            withTitle: localized("Find…"), action: #selector(ReaderWindow.findInDocument(_:)),
            keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        let again = edit.addItem(withTitle: localized("Find Next"), action: find.action, keyEquivalent: "g")
        again.tag = NSTextFinder.Action.nextMatch.rawValue
        let previous = edit.addItem(withTitle: localized("Find Previous"), action: find.action, keyEquivalent: "g")
        previous.keyEquivalentModifierMask = [.command, .shift]
        previous.tag = NSTextFinder.Action.previousMatch.rawValue
        let useSelection = edit.addItem(
            withTitle: localized("Use Selection for Find"), action: find.action, keyEquivalent: "e")
        useSelection.tag = NSTextFinder.Action.setSearchString.rawValue
        let view = section(localized("View"))
        view.delegate = self
        preferences.addItems(to: view)
        #if !APP_STORE
        let changes = view.addItem(withTitle: localized("toolbar.compare"), action: #selector(ReaderWindow.toggleChanges(_:)), keyEquivalent: "d")
        changes.keyEquivalentModifierMask = [.command, .shift]
        view.addItem(withTitle: localized("comparison.refresh"), action: #selector(ReaderWindow.refreshChanges(_:)), keyEquivalent: "")
        baselineItem = view.addItem(withTitle: localized("branchPicker.baseline"), action: nil, keyEquivalent: "")
        baselineItem.submenu = baselineMenu
        baselineItem.isEnabled = false
        baselineMenu.delegate = self
        baselineMenu.autoenablesItems = false
        view.addItem(.separator())
        view.addItem(withTitle: DocumentChangesView.RenderMode.rendered.title, action: #selector(ReaderWindow.showRenderedComparison(_:)), keyEquivalent: "")
        view.addItem(withTitle: DocumentChangesView.RenderMode.raw.title, action: #selector(ReaderWindow.showRawComparison(_:)), keyEquivalent: "")
        view.addItem(.separator())
        view.addItem(withTitle: DocumentChangesView.DisplayMode.inline.title, action: #selector(ReaderWindow.showInlineComparison(_:)), keyEquivalent: "")
        view.addItem(withTitle: DocumentChangesView.DisplayMode.sideBySide.title, action: #selector(ReaderWindow.showSideBySideComparison(_:)), keyEquivalent: "")
        view.addItem(.separator())
        #endif
        view.addItem(withTitle: localized("Document properties"), action: #selector(ReaderWindow.showDocumentProperties(_:)), keyEquivalent: "")
        view.addItem(withTitle: localized("Hide Sidebar"), action: #selector(ReaderWindow.toggleSidebar(_:)), keyEquivalent: "\\")
        view.addItem(withTitle: localized("Hide Outline"), action: #selector(ReaderWindow.toggleOutline(_:)), keyEquivalent: "\\").keyEquivalentModifierMask = [.command, .option]
        view.addItem(withTitle: localized("Toggle Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f").keyEquivalentModifierMask = [.control, .command]
        let go = section(localized("Go"))
        go.addItem(withTitle: localized("Back"), action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "[")
        go.addItem(withTitle: localized("Forward"), action: #selector(ReaderWindow.goForward(_:)), keyEquivalent: "]")
        reviewItem = menu.addItem(withTitle: localized("Review"), action: nil, keyEquivalent: "")
        reviewItem.submenu = reviewMenu
        reviewItem.isEnabled = false
        reviewMenu.delegate = self
        let window = section(localized("Window"))
        window.addItem(withTitle: localized("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: localized("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(
            withTitle: localized("Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: "")
        NSApp.windowsMenu = window
        let help = section(ProblemReporter.helpTitle)
        ProblemReporter.shared.addItems(to: help)
        NSApp.helpMenu = help
        return menu
    }
}
