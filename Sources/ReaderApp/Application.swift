import AppKit
import ReaderRendering
import UniformTypeIdentifiers

// SwiftPM resolves resources separately when running the executable outside its app bundle.
let appStringsBundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module

func localized(_ key: String, table: String? = nil) -> String {
    appStringsBundle.localizedString(forKey: key, value: nil, table: table)
}

#if !APP_STORE
    extension Notification.Name {
        static let readerShowToolSetup = Notification.Name("ReaderShowToolSetup")
    }
#endif

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var readers: [ObjectIdentifier: ReaderWindow] = [:]
    private let writing = WritingSessions()
    private lazy var fileActions = WorkspaceFileActions(writing: writing) { [weak self] in
        self.map { Array($0.readers.values) } ?? []
    }
    private static let delegate = Application()
    private let preferences = ReadingPreferences.shared
    private let settings = ReaderSettings()
    #if !APP_STORE
        private let updates = UpdateController()
        private var pullChecks = [ObjectIdentifier: Task<Void, Never>]()
    #endif
    private let workspace = ReaderLaunchWorkspace()
    private weak var startupWindow: ReaderWindow?
    private var receivedOpenRequest = false
    private var openPanel: NSOpenPanel?
    private let recentMenu = NSMenu()
    private let editorMenu = NSMenu()
    private let reviewMenu = NSMenu()
    private var workspaceCommands: [ReaderWorkspaceDestination: NSMenuItem] = [:]
    private var workspaceSeparator = NSMenuItem.separator()
    private var writingItems: [NSMenuItem] = []
    private var comparisonItems: [NSMenuItem] = []
    private var writerCommands: [NSMenuItem] = []
    private var undoItem = NSMenuItem()
    private var redoItem = NSMenuItem()
    private let baselineMenu = NSMenu()
    private var fileMenu: NSMenu?
    private var shareItem = NSMenuItem()
    private var editorItem = NSMenuItem()
    private var reviewItem = NSMenuItem()
    private weak var reviewOwner: ReaderWindow?
    private var baselineItem = NSMenuItem()
    private var activeSharingPicker: NSSharingServicePicker?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !fileActions.isMoving else { return .terminateCancel }
        for reader in readers.values where reader.writer == nil && !reader.canLeaveDocument() {
            reader.showWindow(nil)
            return .terminateCancel
        }
        return writing.prepareToQuit()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        preferences.applyAppearance()
        writing.textSize = preferences.textSize
        writing.openReaders = { [weak self] in self.map { Array($0.readers.values) } ?? [] }
        writing.onSave = { [weak self] url in
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            guard let self else { return }
            for reader in readers.values { reader.markdownSaved(at: url) }
        }
        preferences.sizeChanged = { [weak self] size in
            self?.writing.textSize = size
            guard let self else { return }
            for reader in readers.values { reader.setTextSize(size) }
        }
        #if !APP_STORE
            NotificationCenter.default.addObserver(
                self, selector: #selector(showToolSetup(_:)), name: .readerShowToolSetup, object: nil)
        #endif
        NSApp.mainMenu = makeMenu()
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowBecameKey(_:)),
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
        // Finder can deliver its URLs during launch. Never create an additional
        // reader behind an explicitly requested document or review.
        DispatchQueue.main.async { [weak self] in
            guard let self, !receivedOpenRequest, readers.isEmpty else { return }
            showStartupWindow()
        }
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
        receivedOpenRequest = true
        showStartupWindow()
        return true
    }

    private func showStartupWindow() {
        if let reader = readers.values.first {
            reader.window?.deminiaturize(nil)
            reader.showWindow(nil)
            return
        }
        do {
            let recents = NSDocumentController.shared.recentDocumentURLs
            let showTips = workspace.shouldShowFirstSteps(recentDocuments: recents)
            let root = workspace.restore(recentDocuments: recents)
            let reader: ReaderWindow
            if let root,
                let restored = try? ReaderWindow(
                    root: root, textSize: preferences.textSize, opening: .restored(workspace.restoredGrant(for: root)))
            {
                reader = restored
            } else {
                reader = try ReaderWindow(textSize: preferences.textSize, firstSteps: showTips)
            }
            startupWindow = reader
            register(reader)
            reader.showWindow(nil)
        } catch {
            ProblemReporter.shared.present(error, during: .opening)
        }
    }

    @objc private func gettingStarted() {
        if let reader = readers.values.first(where: { $0.isWelcome && $0.canReplaceEmptyWindow }) {
            reader.showWelcome(firstSteps: true)
            reader.window?.deminiaturize(nil)
            reader.showWindow(nil)
            return
        }
        do {
            let reader = try ReaderWindow(textSize: preferences.textSize, firstSteps: true)
            register(reader)
            reader.showWindow(nil)
        } catch {
            ProblemReporter.shared.present(error, during: .opening)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showStartupWindow() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        receivedOpenRequest = true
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

    @objc func newMarkdown(_ sender: Any?) {
        let reader = sender as? ReaderWindow ?? NSApp.keyWindow?.windowController as? ReaderWindow
        startDraft(from: reader, directory: reader?.draftDirectory)
    }

    private func startDraft(from origin: ReaderWindow?, directory: URL?) {
        let target: ReaderWindow?
        if let origin, origin.canReplaceEmptyWindow {
            target = origin
        } else if let origin, origin.treeRoot != nil {
            target = openSibling(of: origin, document: nil, destination: .tab)
        } else {
            target = showReader(root: nil, document: nil, replacing: nil)
        }
        guard let target else { return }
        writing.show(directory: directory, owner: target)
    }

    @objc func showOpenPanel(_ sender: Any?) {
        choose(.documents, from: sender)
    }

    @objc private func showFolderPanel(_ sender: Any?) {
        choose(.folder, from: sender)
    }

    private enum OpenAction {
        case documents
        case recent(URL)
        case folder
        case browse(URL)
        #if !APP_STORE
            case pullRequest
        #endif
    }

    /// Locations are inert until selected. A sandbox grant may have expired
    /// since the shortcut was displayed, so let AppKit authorize that folder.
    private func browseFolder(_ input: URL, from origin: ReaderWindow) {
        guard input.isFileURL, input.baseURL == nil, input.host?.isEmpty != false else { return }
        let folder = input.standardizedFileURL.resolvingSymlinksInPath()
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
            FileManager.default.isReadableFile(atPath: folder.path),
            FileManager.default.isExecutableFile(atPath: folder.path)
        else {
            choose(.browse(input), from: origin)
            return
        }
        openFolder(folder, openLandingDocument: false, replacing: origin)
    }

    private func choose(_ action: OpenAction, from sender: Any?) {
        if let openPanel {
            openPanel.makeKeyAndOrderFront(nil)
            return
        }
        let origin = sender as? ReaderWindow ?? NSApp.keyWindow?.windowController as? ReaderWindow
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = localized("Open Folder")
        if let root = origin?.treeRoot { panel.directoryURL = root }
        switch action {
        case .documents, .recent:
            panel.prompt = localized("Open")
            if case .recent(let url) = action {
                panel.allowedContentTypes = ReaderView.markdownContentTypes
                panel.canChooseDirectories = false
                panel.directoryURL = url.deletingLastPathComponent()
                panel.message = String(format: localized("openRecent.authorize"), url.lastPathComponent)
            } else {
                panel.allowedContentTypes = ReaderView.markdownContentTypes + [.folder]
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = true
            }
            panel.canChooseFiles = true
        case .folder:
            break
        case .browse(let folder):
            panel.directoryURL = folder
            panel.message = String(format: workspaceLaunchString("authorizeFolder"), folder.lastPathComponent)
        #if !APP_STORE
            case .pullRequest:
                panel.prompt = workspaceLaunchString("chooseRepository")
                panel.message = workspaceLaunchString("repositoryHint")
        #endif
        }
        openPanel = panel
        let complete: (NSApplication.ModalResponse) -> Void = { [weak self, weak origin] result in
            self?.openPanel = nil
            guard result == .OK, let url = panel.urls.first else { return }
            switch action {
            case .documents, .recent, .folder:
                for selected in panel.urls {
                    if selected.hasDirectoryPath {
                        self?.openFolder(selected, replacing: origin)
                    } else {
                        self?.open(selected, replacing: origin)
                    }
                }
            case .browse:
                self?.openFolder(url, openLandingDocument: false, replacing: origin)
            #if !APP_STORE
                case .pullRequest:
                    if let origin { self?.preparePullRequest(from: origin, folder: url) }
            #endif
            }
        }
        if let window = origin?.window, window.isVisible, window.attachedSheet == nil {
            panel.beginSheetModal(for: window) { response in
                // AppKit may still report this sheet as attached in its
                // completion handler. Decide tab placement after it detaches.
                if response == .OK, window.attachedSheet === panel {
                    DispatchQueue.main.async { complete(response) }
                } else {
                    complete(response)
                }
            }
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    // A folder shortcut means "browse here", even if a document from
    // that folder already has its own reading or comparison window.
    static func readerForFolder(
        _ root: URL, among readers: some Sequence<ReaderWindow>, openLandingDocument: Bool
    ) -> ReaderWindow? {
        let matches = readers.filter { $0.treeRoot?.path == root.path }
        return matches.first(where: { $0.canReplaceEmptyWindow })
            ?? (openLandingDocument ? matches.first(where: { $0.documentURL != nil }) : nil)
    }

    private func openingReader(_ origin: ReaderWindow?) -> ReaderWindow? {
        let front = origin ?? NSApp.mainWindow?.windowController as? ReaderWindow ?? startupWindow
        return front.flatMap { readers[ObjectIdentifier($0)] }
    }

    @discardableResult
    func openFolder(
        _ input: URL, openLandingDocument: Bool = true, replacing origin: ReaderWindow? = nil
    ) -> ReaderWindow? {
        let root = input.standardizedFileURL.resolvingSymlinksInPath()
        if let reader = Self.readerForFolder(root, among: readers.values, openLandingDocument: openLandingDocument) {
            reader.openedProjectRoot = root
            reader.folderAccessChanged()
            if openLandingDocument, reader.documentURL == nil, let document = ReaderView.landingDocument(in: root) {
                reader.navigate(to: document)
            }
            return present(reader, replacing: origin)
        }
        let document = openLandingDocument ? ReaderView.landingDocument(in: root) : nil
        let host = openingReader(origin)
        if let host, !host.canReplaceEmptyWindow, host.window?.attachedSheet == nil {
            return openSibling(of: host, document: document, destination: .tab, root: root, inheritAccess: false)
        }
        return showReader(root: root, document: document, replacing: host)
    }

    @discardableResult
    func open(_ input: URL, replacing origin: ReaderWindow? = nil) -> ReaderWindow? {
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        let host = openingReader(origin)
        let root = ReaderWindow.browsingRoot(for: url, within: host?.treeRoot)
        let group =
            host?.treeRoot == root ? host : readers.values.first { $0.treeRoot == root && $0.window?.isVisible == true }
        let editor = writing.existing(for: url)?.readerOwner
        if editor == nil, let origin, origin.reviewContent != nil || origin.exploreActive,
            root == origin.treeRoot, ReaderWindow.isReadableOriginal(url)
        {
            guard let source = origin.openReadingTab(for: url, matching: { _ in true }) else { return nil }
            source.refreshIfChanged()
            source.rememberPassageReturn(to: origin) {}
            return source
        }
        if let reader = editor ?? group?.fileTab(for: url)
            ?? readers.values.first(where: {
                $0.documentURL == url && $0.showsLocalFile && (origin == nil || $0.treeRoot == root)
            })
        {
            reader.refreshIfChanged()
            return present(reader, replacing: origin)
        }
        if let host, host.treeRoot != root, host.canReplaceEmptyWindow {
            return showReader(root: root, document: url, replacing: host, inheritAccess: true)
        }
        if let group, group.window?.attachedSheet == nil {
            if group.canReplaceEmptyWindow {
                group.navigate(to: url)
                guard group.documentURL == url else { return nil }
                return present(group, replacing: origin)
            }
            guard let sibling = openSibling(of: group, document: url, destination: .tab) else { return nil }
            sibling.recordFileVisit(from: group)
            return sibling
        }
        // An explicitly opened document outside the current folder gets
        // its own browsing root and does not inherit an unrelated grant.
        if let host, host.hasDocumentTab, host.window?.attachedSheet == nil {
            guard let sibling = openSibling(of: host, document: url, destination: .tab, root: root) else { return nil }
            sibling.recordFileVisit(from: host)
            return sibling
        }
        return showReader(root: root, document: url, replacing: origin, inheritAccess: true)
    }

    private func showReader(
        root: URL?, document: URL?, replacing origin: ReaderWindow?, inheritAccess: Bool = false
    ) -> ReaderWindow? {
        do {
            if let root, let origin,
                try origin.openInEmptyReader(root: root, document: document, explicitFolder: !inheritAccess)
            {
                return present(origin, replacing: origin)
            }
            let reader = try ReaderWindow(root: root, document: document, textSize: preferences.textSize)
            if inheritAccess { reader.inheritProjectAccess(from: origin) }
            register(reader)
            return present(reader, replacing: origin)
        } catch {
            ProblemReporter.shared.present(error, during: .opening)
            return nil
        }
    }

    private func present(_ reader: ReaderWindow, replacing origin: ReaderWindow?) -> ReaderWindow {
        workspace.remember(reader)
        reader.showWindow(nil)
        // Close only the empty window that initiated this successful open.
        // Another document may have arrived while the panel was on screen.
        if let previous = origin ?? startupWindow, previous !== reader, previous.canReplaceEmptyWindow,
            readers[ObjectIdentifier(previous)] === previous
        {
            previous.close()
        }
        startupWindow = nil
        return reader
    }

    // Explicit destinations keep the originating tab intact, even when it is a
    // folder with no selected file.
    @discardableResult
    private func openSibling(
        of origin: ReaderWindow, document: URL?, destination: ReaderOpenDestination, root: URL? = nil,
        inheritAccess: Bool = true, background: Bool = false
    )
        -> ReaderWindow?
    {
        guard let host = origin.window, host.attachedSheet == nil else { return nil }
        do {
            let sibling = try ReaderWindow(
                root: root ?? origin.treeRoot, document: document, textSize: preferences.textSize)
            guard let window = sibling.window else { return nil }
            if inheritAccess { sibling.inheritProjectAccess(from: origin) }
            register(sibling)
            workspace.remember(sibling)
            switch destination {
            case .tab: host.addTabbedWindow(window, ordered: background ? .below : .above)
            case .window: window.tabbingMode = .disallowed
            }
            if !background { sibling.showWindow(nil) }
            window.tabbingMode = .automatic
            sibling.showDocumentTabs()
            return sibling
        } catch {
            ProblemReporter.shared.present(error, during: .opening, in: host)
            return nil
        }
    }

    private func register(_ reader: ReaderWindow) {
        let id = ObjectIdentifier(reader)
        workspace.recordLaunch()
        reader.onSetup = { [weak self] in self?.settings.showSetup() }
        reader.writingSessions = writing
        reader.onFileAction = { [weak self, weak reader] action, url in
            guard let reader else { return }
            self?.fileActions.request(action, url: url, from: reader)
        }
        reader.onNewMarkdown = { [weak self, weak reader] directory in
            self?.startDraft(from: reader, directory: directory)
        }
        reader.onEditMarkdown = { [weak self, weak reader] url, selection, source in
            guard let reader else { return }
            self?.writing.edit(url, selection: selection, source: source, owner: reader)
        }
        reader.writingChanged = { [weak self, weak reader] in
            if NSApp.keyWindow?.windowController === reader { self?.updateDocumentMenus(for: reader) }
        }
        reader.onFolderReviewTab = { [weak self, weak reader] in
            guard let reader, let root = reader.knowledgeRoot else { return nil }
            return self?.openSibling(of: reader, document: nil, destination: .tab, root: root)
        }
        reader.onKeepSourceTab = { [weak self, weak reader] url in
            guard let reader, reader.documentURL == url, ReaderWindow.isReadableOriginal(url) else { return nil }
            return self?.openSibling(of: reader, document: url, destination: .tab, background: true)
        }
        reader.onOpenSourceTab = { [weak self, weak reader] url in
            guard let reader, ReaderWindow.isReadableOriginal(url) else { return nil }
            let root = ReaderWindow.browsingRoot(for: url, within: reader.treeRoot)
            return self?.openSibling(of: reader, document: url, destination: .tab, root: root)
        }
        reader.relatedPassages.openInSelectedFolder = { [weak self, weak reader] document, folder in
            guard let reader else { return nil }
            return self?.openSibling(
                of: reader, document: document, destination: .tab, root: folder, inheritAccess: false)
        }
        reader.onOpenEmptyTab = { [weak self, weak reader] in
            guard let reader else { return nil }
            return self?.openSibling(of: reader, document: nil, destination: .tab)
        }
        reader.onOpenReviewTab = { [weak self, weak reader] folder in
            guard let reader else { return nil }
            return self?.openSibling(of: reader, document: nil, destination: .tab, root: folder)
        }
        reader.onOpenFile = { [weak self, weak reader] url, placement in
            guard let reader, let host = reader.window else { return }
            guard ReaderWindow.isReadableOriginal(url) else {
                let alert = NSAlert()
                alert.messageText = writingString("noLocalCopy")
                alert.informativeText = writingString("noLocalCopyDetail")
                alert.beginSheetModal(for: host)
                return
            }
            self?.openSibling(of: reader, document: url, destination: placement)
        }
        reader.onOpenDocument = { [weak self, weak reader] in self?.showOpenPanel(reader) }
        reader.onOpenFolder = { [weak self, weak reader] in self?.showFolderPanel(reader) }
        reader.onBrowseFolder = { [weak self, weak reader] url in
            guard let reader else { return }
            self?.browseFolder(url, from: reader)
        }
        #if !APP_STORE
            reader.onChoosePullRepository = { [weak self, weak reader] in
                if let reader { self?.preparePullRequest(from: reader) }
            }
            reader.onEditPullComment = { [weak self, weak reader] edit in
                guard let self, let reader else { return }
                writing.address(edit, from: reader) {
                    self.openSibling(of: reader, document: edit.url, destination: .tab)
                }
            }
        #endif
        reader.documentChanged = { [weak self, weak reader] url in
            if reader?.availableOriginalURL != nil {
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
                if let reader { self?.workspace.remember(reader) }
            }
            if NSApp.keyWindow?.windowController === reader { self?.updateDocumentMenus(for: reader) }
        }
        reader.didClose = { [weak self, weak reader] in
            #if !APP_STORE
                self?.pullChecks.removeValue(forKey: id)?.cancel()
            #endif
            self?.readers.removeValue(forKey: id)
            if NSApp.keyWindow?.windowController === reader { self?.updateDocumentMenus(for: nil) }
        }
        readers[id] = reader
        if let document = reader.availableOriginalURL { NSDocumentController.shared.noteNewRecentDocumentURL(document) }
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

    /// AppKit does not refresh Review before matching its shortcuts, so every
    /// change of state rebuilds it. Merely opening another menu does not.
    func updateDocumentMenus(for reader: ReaderWindow?, rebuildingReview: Bool = true) {
        guard let fileMenu else { return }
        let close = fileMenu.items.first { $0.action == #selector(NSWindow.performClose(_:)) }
        close?.title = localized(reader?.hasDocumentTab == true ? "Close Tab" : "Close Window")
        let current = reader?.window?.attachedSheet == nil ? reader : nil
        workspaceSeparator.isHidden = current?.isWelcome != false
        for (destination, item) in workspaceCommands {
            item.target = current
            item.isHidden =
                workspaceSeparator.isHidden || (destination == .reviews && current?.workspaceReviewsAvailable != true)
            item.state = current?.workspaceDestination == destination ? .on : .off
        }
        // A covered document keeps its editor and undo history. Route
        // commands only to the surface that currently has the user's focus.
        let reader = current?.workspaceDestination == .work ? current : nil
        let writer = reader?.writer
        updateHistoryMenus(for: writer)
        for item in writingItems { item.isHidden = writer?.mode != .edit }
        let comparing = reader?.showsComparisonCommands == true
        for item in comparisonItems { item.isHidden = !comparing }
        for item in writerCommands {
            item.target = writer
            if item.action == #selector(WritingWindow.revertToSaved(_:)), let writer {
                item.title = writer.revertTitle
            }
        }
        let originalAvailable = reader?.availableOriginalURL != nil && writer == nil
        let picker = originalAvailable ? reader?.sharingPicker : nil
        if picker !== activeSharingPicker {
            activeSharingPicker = picker
            let position = fileMenu.index(of: shareItem)
            if position >= 0 {
                fileMenu.removeItem(at: position)
                shareItem = DocumentActionToolbar.shareItem(using: picker)
                fileMenu.insertItem(shareItem, at: position)
            }
        }
        editorItem.isEnabled = originalAvailable && reader?.editor != nil
        editorItem.toolTip = editorItem.isEnabled ? nil : localized("toolbar.originalUnavailable")
        // Build the potentially long list of branches only when its submenu opens.
        baselineItem.isEnabled = comparing
        if rebuildingReview || reviewOwner !== current {
            reviewOwner = current
            if let current {
                current.populateReviewMenu(reviewMenu)
            } else {
                reviewMenu.removeAllItems()
            }
        }
        reviewItem.isEnabled = reviewMenu.numberOfItems > 0
    }

    // Keep document history available from the sidebars. Search,
    // chat and other text fields must retain their own responder-chain history.
    private func updateHistoryMenus(for writer: WritingWindow?) {
        let focusedText = writer?.host?.firstResponder as? NSTextView
        let target = focusedText?.isEditable == true && focusedText !== writer?.editor ? nil : writer
        undoItem.target = target
        redoItem.target = target
        undoItem.action = target == nil ? Selector(("undo:")) : #selector(WritingWindow.undoMarkdown(_:))
        redoItem.action = target == nil ? Selector(("redo:")) : #selector(WritingWindow.redoMarkdown(_:))
        undoItem.title = target?.editor.undoManager?.undoMenuItemTitle ?? localized("Undo")
        redoItem.title = target?.editor.undoManager?.redoMenuItemTitle ?? localized("Redo")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let activeReader = NSApp.keyWindow?.windowController as? ReaderWindow
        let reader = activeReader?.window?.attachedSheet == nil ? activeReader : nil
        if menu === undoItem.menu {
            updateHistoryMenus(for: reader?.workspaceDestination == .work ? reader?.writer : nil)
        } else if menu === recentMenu {
            recentMenu.removeAllItems()
            let urls = NSDocumentController.shared.recentDocumentURLs
            WorkspaceLocations.addDestinations(urls, to: menu, target: self, action: #selector(openRecent(_:)))
            if !urls.isEmpty { menu.addItem(.separator()) }
            let clear = menu.addItem(
                withTitle: localized("Clear Menu"), action: #selector(clearRecents), keyEquivalent: "")
            clear.target = self
            clear.isEnabled = !urls.isEmpty || WorkspaceFiles.hasRecents() || workspace.hasSavedRoot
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
            if reader?.workspaceDestination == .work, reader?.writer == nil, reader?.availableOriginalURL != nil,
                let editor = reader?.editor
            {
                editor.menuNeedsUpdate(menu)
            } else {
                editorMenu.removeAllItems()
            }
        } else {
            updateDocumentMenus(for: reader, rebuildingReview: menu === reviewMenu)
        }
    }

    @objc private func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        WorkspaceFiles.clearRecents()
        workspace.clear()
    }

    @objc private func openRecent(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        if ReaderDistribution.current == .appStore && !FileManager.default.isReadableFile(atPath: url.path) {
            // A recent path can outlive a sandbox grant. Let the user authorize
            // this document again without requesting blanket folder access.
            choose(.recent(url), from: item)
            return
        }
        open(url, replacing: NSApp.keyWindow?.windowController as? ReaderWindow)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            return submenu
        }
        let name =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? localized("Markdown Viewer")
        addApplicationCommands(to: section(name), name: name)
        let saving = addFileCommands(to: section(localized("File")))
        let replace = addEditCommands(to: section(localized("Edit")))
        let format = section(writingString("format"))
        WritingWindow.addCommands(to: format)
        let source = addViewCommands(to: section(localized("View")))
        writingItems = saving + [replace] + menu.items.filter { $0.submenu === format } + source
        writerCommands =
            format.items.filter { !$0.isSeparatorItem }.flatMap { $0.submenu?.items ?? [$0] } + [source[0]] + saving
        for item in writingItems { item.isHidden = true }
        addGoCommands(to: section(localized("Go")))
        reviewItem = menu.addItem(withTitle: localized("Review"), action: nil, keyEquivalent: "")
        reviewItem.submenu = reviewMenu
        reviewItem.isEnabled = false
        reviewMenu.delegate = self
        let window = section(localized("Window"))
        window.addItem(
            withTitle: localized("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: localized("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(
            withTitle: localized("Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: "")
        NSApp.windowsMenu = window
        let help = section(ProblemReporter.helpTitle)
        help.addItem(
            withTitle: welcomeString("title"), action: #selector(gettingStarted), keyEquivalent: ""
        ).target = self
        help.addItem(.separator())
        ProblemReporter.shared.addItems(to: help)
        NSApp.helpMenu = help
        return menu
    }

    private func addApplicationCommands(to app: NSMenu, name: String) {
        app.addItem(
            withTitle: String(format: localized("About %@"), name),
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        #if !APP_STORE
            settings.updates = updates
        #endif
        settings.addItem(to: app)
        #if !APP_STORE
            updates.addItem(to: app)
        #endif
        app.addItem(.separator())
        let services = NSMenu(title: localized("Services"))
        app.addItem(withTitle: services.title, action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        app.addItem(
            withTitle: String(format: localized("Hide %@"), name), action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h")
        let hideOthers = app.addItem(
            withTitle: localized("Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(
            withTitle: localized("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(
            withTitle: String(format: localized("Quit %@"), name), action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
    }

    /// Returns Save, Save As and Revert, which only apply while editing.
    private func addFileCommands(to file: NSMenu) -> [NSMenuItem] {
        fileMenu = file
        file.delegate = self
        file.addItem(withTitle: writingString("new"), action: #selector(newMarkdown(_:)), keyEquivalent: "n").target =
            self
        file.addItem(
            withTitle: localized("New Tab"), action: #selector(NSResponder.newWindowForTab(_:)), keyEquivalent: "t")
        file.addItem(withTitle: localized("Open…"), action: #selector(showOpenPanel(_:)), keyEquivalent: "o").target =
            self
        let folder = file.addItem(
            withTitle: localized("Open Folder…"), action: #selector(showFolderPanel(_:)), keyEquivalent: "o")
        folder.keyEquivalentModifierMask = [.command, .shift]
        folder.target = self
        let recent = file.addItem(withTitle: localized("Open Recent"), action: nil, keyEquivalent: "")
        recent.submenu = recentMenu
        recentMenu.delegate = self
        recentMenu.autoenablesItems = false
        file.addItem(.separator())
        file.addItem(
            withTitle: localized("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(.separator())
        file.addItem(
            withTitle: writingString("edit"), action: #selector(ReaderWindow.editMarkdown(_:)),
            keyEquivalent: "e"
        ).keyEquivalentModifierMask = [.command, .shift]
        let save = file.addItem(
            withTitle: writingString("save"), action: #selector(WritingWindow.saveMarkdown(_:)), keyEquivalent: "s")
        let saveAs = file.addItem(
            withTitle: writingString("saveAs"), action: #selector(WritingWindow.saveMarkdownAs(_:)),
            keyEquivalent: "s"
        )
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        let revert = file.addItem(
            withTitle: writingString("revertToSaved"), action: #selector(WritingWindow.revertToSaved(_:)),
            keyEquivalent: "")
        #if !APP_STORE
            file.addItem(
                withTitle: FileProposal.title, action: #selector(ReaderWindow.proposeDocument(_:)), keyEquivalent: "")
        #endif
        file.addItem(.separator())
        let rename = file.addItem(
            withTitle: localized("rename", table: "Files"), action: #selector(ReaderWindow.renameDocument(_:)),
            keyEquivalent: "")
        rename.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        let trash = file.addItem(
            withTitle: localized("trash", table: "Files"), action: #selector(ReaderWindow.trashDocument(_:)),
            keyEquivalent: "")
        trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        file.addItem(.separator())
        editorItem = DocumentActionToolbar.editorItem()
        file.addItem(editorItem)
        editorItem.submenu = editorMenu
        editorItem.isEnabled = false
        editorMenu.delegate = self
        let finder = file.addItem(
            withTitle: localized("Show in Finder"), action: #selector(ReaderWindow.showInFinder(_:)),
            keyEquivalent: "r")
        finder.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        shareItem = DocumentActionToolbar.shareItem(using: nil)
        file.addItem(shareItem)
        file.addItem(.separator())
        let printItem = file.addItem(
            withTitle: localized("Print…"), action: #selector(ReaderWindow.printMarkdown(_:)), keyEquivalent: "p")
        printItem.image = NSImage(systemSymbolName: "printer", accessibilityDescription: nil)
        return [save, saveAs, revert]
    }

    /// Returns Find and Replace, which only applies while editing.
    private func addEditCommands(to edit: NSMenu) -> NSMenuItem {
        edit.delegate = self
        undoItem = edit.addItem(withTitle: localized("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        redoItem = edit.addItem(withTitle: localized("Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: localized("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: localized("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: localized("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let copyBlock = edit.addItem(
            withTitle: localized("Copy Code Block"), action: ReaderView.copyCodeBlockAction,
            keyEquivalent: "c")
        copyBlock.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(withTitle: localized("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let find = edit.addItem(
            withTitle: localized("Find…"), action: #selector(ReaderWindow.findInDocument(_:)),
            keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        let folderFind = edit.addItem(
            withTitle: flowString("find"), action: #selector(ReaderWindow.findInFolder(_:)), keyEquivalent: "f")
        folderFind.keyEquivalentModifierMask = [.command, .shift]
        let replace = edit.addItem(
            withTitle: localized("Find and Replace…"), action: find.action, keyEquivalent: "f")
        replace.keyEquivalentModifierMask = [.command, .option]
        replace.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        let again = edit.addItem(withTitle: localized("Find Next"), action: find.action, keyEquivalent: "g")
        again.tag = NSTextFinder.Action.nextMatch.rawValue
        let previous = edit.addItem(withTitle: localized("Find Previous"), action: find.action, keyEquivalent: "g")
        previous.keyEquivalentModifierMask = [.command, .shift]
        previous.tag = NSTextFinder.Action.previousMatch.rawValue
        let useSelection = edit.addItem(
            withTitle: localized("Use Selection for Find"), action: find.action, keyEquivalent: "e")
        useSelection.tag = NSTextFinder.Action.setSearchString.rawValue
        return replace
    }

    /// Returns the source switch and its separator, which only apply while editing.
    private func addViewCommands(to view: NSMenu) -> [NSMenuItem] {
        view.delegate = self
        preferences.addItems(to: view)
        view.addItem(.separator())
        let sourceItem = view.addItem(
            withTitle: writingString("sourceMode"), action: #selector(WritingWindow.toggleSource(_:)),
            keyEquivalent: "r"
        )
        sourceItem.keyEquivalentModifierMask = [.command, .shift]
        let writingSeparator = NSMenuItem.separator()
        view.addItem(writingSeparator)
        #if !APP_STORE
            let changes = view.addItem(
                withTitle: localized("toolbar.compare"), action: #selector(ReaderWindow.toggleChanges(_:)),
                keyEquivalent: "d")
            changes.keyEquivalentModifierMask = [.command, .shift]
            view.addItem(
                withTitle: localized("comparison.refresh"), action: #selector(ReaderWindow.refreshChanges(_:)),
                keyEquivalent: "")
            let comparisonStart = view.numberOfItems
            baselineItem = view.addItem(withTitle: localized("branchPicker.baseline"), action: nil, keyEquivalent: "")
            baselineItem.submenu = baselineMenu
            baselineItem.isEnabled = false
            baselineMenu.delegate = self
            baselineMenu.autoenablesItems = false
            view.addItem(.separator())
            view.addItem(
                withTitle: DocumentChangesView.RenderMode.rendered.title,
                action: #selector(ReaderWindow.showRenderedComparison(_:)), keyEquivalent: "")
            view.addItem(
                withTitle: DocumentChangesView.RenderMode.raw.title,
                action: #selector(ReaderWindow.showRawComparison(_:)), keyEquivalent: "")
            view.addItem(.separator())
            view.addItem(
                withTitle: DocumentChangesView.DisplayMode.inline.title,
                action: #selector(ReaderWindow.showInlineComparison(_:)), keyEquivalent: "")
            view.addItem(
                withTitle: DocumentChangesView.DisplayMode.sideBySide.title,
                action: #selector(ReaderWindow.showSideBySideComparison(_:)), keyEquivalent: "")
            comparisonItems = Array(view.items.dropFirst(comparisonStart))
            for item in comparisonItems { item.isHidden = true }
            view.addItem(.separator())
        #endif
        view.addItem(
            withTitle: localized("Document properties"), action: #selector(ReaderWindow.showDocumentProperties(_:)),
            keyEquivalent: "")
        view.addItem(
            withTitle: localized("Hide Sidebar"), action: #selector(ReaderWindow.toggleSidebar(_:)), keyEquivalent: "\\"
        )
        view.addItem(
            withTitle: localized("Hide Inspector"), action: #selector(ReaderWindow.toggleOutline(_:)),
            keyEquivalent: "\\"
        ).keyEquivalentModifierMask = [.command, .option]
        view.addItem(
            withTitle: localized("Toggle Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        ).keyEquivalentModifierMask = [.control, .command]
        return [sourceItem, writingSeparator]
    }

    private func addGoCommands(to go: NSMenu) {
        go.delegate = self
        for (index, destination) in ReaderWorkspaceDestination.allCases.enumerated() {
            if destination == .reviews && !ReaderDistribution.current.supportsExternalTools { continue }
            let item = go.addItem(
                withTitle: destination.title, action: #selector(ReaderWindow.navigateWorkspace(_:)),
                keyEquivalent: String(index + 1))
            item.keyEquivalentModifierMask = [.control, .command]
            item.image = NSImage(systemSymbolName: destination.symbol, accessibilityDescription: nil)
            item.representedObject = destination.rawValue
            item.isHidden = true
            workspaceCommands[destination] = item
        }
        workspaceSeparator = .separator()
        workspaceSeparator.isHidden = true
        go.addItem(workspaceSeparator)
        let back = go.addItem(
            withTitle: localized("Back"), action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "[")
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        let forward = go.addItem(
            withTitle: localized("Forward"), action: #selector(ReaderWindow.goForward(_:)), keyEquivalent: "]")
        forward.image = NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: nil)
    }
}

private func workspaceLaunchString(_ key: String) -> String {
    localized(key, table: "WorkspaceLaunch")
}

#if !APP_STORE
    extension Application {
        @objc private func showToolSetup(_ request: Notification) {
            settings.showSetup(returningTo: request.object as? ReviewAssistant)
        }

        /// Only check local prerequisites. Account and repository access are
        /// checked by the actual review, after the reader chooses a folder.
        private func preparePullRequest(from reader: ReaderWindow, folder: URL? = nil) {
            guard let window = reader.window, window.attachedSheet == nil else { return }
            let document = reader.documentURL
            let project = reader.treeRoot
            let id = ObjectIdentifier(reader)
            pullChecks[id]?.cancel()
            pullChecks[id] = Task { [weak self, weak reader, weak window] in
                let result = await PullRequestGuide.prepare(folder: folder)
                guard !Task.isCancelled, let self else { return }
                pullChecks[id] = nil
                guard let reader, readers[id] === reader, let window, window.isVisible,
                    reader.writer == nil, reader.documentURL == document, reader.treeRoot == project,
                    window.attachedSheet == nil, openPanel == nil
                else { return }
                switch result {
                case .choose: choose(.pullRequest, from: reader)
                case .open(let root):
                    openFolder(root, openLandingDocument: false, replacing: reader)?.reviewPullRequest()
                case .help(let issue):
                    PullRequestGuide.present(issue, on: window) { [weak self, weak reader] in
                        guard let self, let reader, self.readers[id] === reader else { return }
                        self.preparePullRequest(from: reader, folder: issue.chooseFolder ? nil : folder)
                    }
                }
            }
        }
    }
#endif
