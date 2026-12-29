import AppKit
import ReaderRendering

extension ReaderWindow {
    var hasDocumentTab: Bool { documentURL != nil || writer != nil || reviewContent != nil }

    func showDocumentTabs() {
        guard hasDocumentTab, let window, window.isVisible else { return }
        if window.tabGroup?.isTabBarVisible == false { window.toggleTabBar(nil) }
        updateTabCloseButton()
    }

    // AppKit supplies close buttons only when there are sibling tabs.
    // Use the window's normal close path so draft confirmation still applies.
    private func updateTabCloseButton() {
        guard let window else { return }
        let tab = window.tab
        guard hasDocumentTab, window.tabGroup?.windows.count == 1 else {
            if tab.accessoryView != nil { tab.accessoryView = nil }
            return
        }
        guard tab.accessoryView == nil else { return }
        let button = NSButton(title: "", target: window, action: #selector(NSWindow.performClose(_:)))
        ReaderChrome.configureAction(button, title: localized("Close Tab"), symbol: "xmark")
        button.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        tab.accessoryView = button
    }

    func keepFolderAfterLastTab() {
        guard hasDocumentTab, let window, (window.tabGroup?.windows.count ?? 1) == 1 else { return }
        // Give the folder its own controller so the closed tab can tear down
        // its editor, review and outstanding requests exactly as usual.
        _ = onOpenEmptyTab?()
    }

    func siblingTab(_ other: ReaderWindow?) -> ReaderWindow? {
        guard let other, other !== self, let group = window?.tabGroup, other.window?.tabGroup === group,
            let tab = other.window, group.windows.contains(tab)
        else { return nil }
        return other
    }

    /// Leave the chat, citations and pending decisions in their original
    /// controller. A background source tab preserves the passage without
    /// stealing focus when the analysis finishes after a tab switch.
    func keepDocumentBesideFindings() {
        guard isReadingPassage, !exploreActive, activePull == nil, workspaceDestination == .work,
            let url = documentURL, let source = readingSource, let onKeepSourceTab
        else { return }
        let existing = fileTab(for: url)
        let position = existing == nil ? PassagePosition.capture(reader) : nil
        guard let tab = existing ?? onKeepSourceTab(url), siblingTab(tab) != nil else { return }
        guard sharesProject(with: tab), tab.readingSource?.utf8.elementsEqual(source.utf8) == true else {
            if existing == nil { tab.close() }
            return
        }
        findingsSource = tab
        tab.findingsTab = self
        position?.restore(in: tab.reader)
    }

    // A return destination is navigation only. Stale findings remain available for
    // inspection and rechecking, but can never authorize an edit or a send.
    var findingsDestination: ReaderWindow? {
        guard let result = siblingTab(findingsTab), result.findingsSource === self,
            result.documentURL == documentURL, sharesProject(with: result),
            result.isReadingPassage, !result.exploreActive
        else { return nil }
        return result.activeAssistant?.hasMountedSummary == true ? result : pairedFindings
    }

    var pairedFindings: ReaderWindow? {
        guard let result = siblingTab(findingsTab), result.findingsSource === self,
            result.documentURL == documentURL, sharesProject(with: result),
            result.workspaceDestination == .work, result.activeAssistant?.hasSummary == true,
            result.isReadingPassage, !result.exploreActive, let source = readingSource,
            result.readingSource?.utf8.elementsEqual(source.utf8) == true
        else { return nil }
        return result
    }

    @discardableResult
    func revealPairedFindings() -> Bool {
        guard let result = findingsDestination, let tab = result.window, let assistant = result.activeAssistant,
            result.canVisitWorkspaceSource, assistant.hasMountedSummary || assistant.canReopenSummary
        else { return false }
        if result.workspaceDestination != .work { result.showWorkspace(.work) }
        if let papers = result.evidenceContent { result.dismissEvidence(papers) }
        tab.tabGroup?.selectedWindow = tab
        tab.makeKeyAndOrderFront(nil)
        if result.reviewContent == nil { assistant.reopenSummary() }
        return true
    }

    var showsLocalFile: Bool {
        reviewContent == nil && findingsSource?.findingsDestination !== self && !exploreActive && activePull == nil
            && !comparison.isPreviewingHistory
            && (!comparison.isActive || comparison.baseline == .workingTree)
    }

    /// Two tabs can hold the same path under different folder permissions.
    func sharesProject(with other: ReaderWindow) -> Bool {
        other.treeRoot == treeRoot && other.openedProjectRoot == openedProjectRoot
            && other.projectIdentity == projectIdentity && (openedProjectRoot == nil || projectAccessCurrent)
    }

    func fileTab(for url: URL, requiresReading: Bool = false) -> ReaderWindow? {
        for tab in window?.tabGroup?.windows ?? [] {
            guard let owner = tab.windowController as? ReaderWindow, owner !== self, owner.documentURL == url,
                owner.showsLocalFile, owner.window?.attachedSheet == nil,
                sharesProject(with: owner),
                !requiresReading || (owner.writer == nil && owner.isReadingPassage)
            else { continue }
            return owner
        }
        return nil
    }
}

/// A link may lead back to a tab visited earlier. Record visits, not a chain
/// of windows that can point at each other indefinitely. Never retain a tab.
@MainActor
final class ReaderTabVisits {
    private struct Stop {
        weak var reader: ReaderWindow?
        let position: Int
    }
    private var stops: [Stop] = []
    private var cursor = 0

    func record(from origin: ReaderWindow, to target: ReaderWindow) {
        if let index = index(of: origin) {
            stops.removeSubrange(index...)
        } else {
            stops.removeAll()
        }
        stops.append(Stop(reader: origin, position: origin.historyPosition))
        stops.append(Stop(reader: target, position: target.historyPosition))
        cursor = stops.count - 1
    }

    private func index(of owner: ReaderWindow) -> Int? {
        if stops.indices.contains(cursor), stops[cursor].reader === owner { return cursor }
        return stops.lastIndex { $0.reader === owner }
    }

    func neighbor(of owner: ReaderWindow, forward: Bool, move: Bool = false) -> ReaderWindow? {
        guard let index = index(of: owner), stops[index].position == owner.historyPosition else { return nil }
        let step = forward ? 1 : -1
        var next = index + step
        while stops.indices.contains(next) {
            if let target = owner.siblingTab(stops[next].reader) {
                if move { cursor = next }
                return target
            }
            next += step
        }
        return nil
    }
}

/// A tab group changes when the user drags a tab, merges windows or closes
/// a background tab. Observe its membership once and never retain its windows.
@MainActor
final class ReaderTabTitles {
    weak var group: NSWindowTabGroup?
    private var membership: NSKeyValueObservation?
    private var locations = [URL: String]()
    private(set) var repeated = Set<URL>()

    init(_ group: NSWindowTabGroup) {
        self.group = group
        membership = group.observe(\.windows, options: [.old]) { [weak self] group, change in
            MainActor.assumeIsolated {
                let previous = change.oldValue ?? []
                // AppKit can still be transferring a tab between groups.
                Task { @MainActor [weak self, weak group] in
                    self?.refresh()
                    for window in previous where window.isVisible && window.tabGroup !== group {
                        (window.windowController as? ReaderWindow)?.refreshTabTitles()
                    }
                }
            }
        }
    }

    func refresh() {
        guard let group else { return }
        let readers = group.windows.compactMap { $0.windowController as? ReaderWindow }
        let files = readers.compactMap(\.documentURL)
        locations = WorkspaceFiles.distinguishingFolders(files, compact: true)
        var seen = Set<URL>()
        repeated = Set(files.filter { !seen.insert($0).inserted })
        for owner in readers {
            owner.tabTitles = self
            owner.updateTabTitle()
        }
    }

    func location(for file: URL) -> String? { locations[file] }
}

extension ReaderWindow {
    func refreshTabTitles() {
        guard let window, let group = window.tabGroup else { return }
        let existing = group.windows.lazy.compactMap { ($0.windowController as? ReaderWindow)?.tabTitles }
            .first { $0.group === group }
        (existing ?? ReaderTabTitles(group)).refresh()
    }

    private var duplicateRevision: String? {
        guard let documentURL, tabTitles?.repeated.contains(documentURL) == true, comparison.isActive else {
            return nil
        }
        if let number = activePull?.number { return "#\(number)" }
        return ReaderDocumentMode.compare.title
    }

    func updateTabTitle() {
        guard let window else { return }
        updateTabCloseButton()
        let destination =
            visibleReviewTitle ?? (findingsSource?.pairedFindings === self ? assistantString("Findings") : nil)
            ?? (relatedPassages.isExploring ? passageString("related") : duplicateRevision)
        let location = documentURL.flatMap { tabTitles?.location(for: $0) }
        let edited = window.isDocumentEdited
        let tab = window.tab
        // Leave standard tabs entirely to AppKit. Never modify the window
        // title that the system and save, discard and rename dialogs use.
        guard destination != nil || location != nil || edited else {
            if tab.attributedTitle != nil { tab.attributedTitle = nil }
            return
        }
        let name = documentURL == nil && writer == nil ? treeRoot?.lastPathComponent ?? window.title : window.title
        var parts = [destination, location.map { "⁨" + $0 + "⁩" }, "⁨" + name + "⁩"].compactMap { $0 }
        if edited { parts.append(writingString("edited")) }
        let title = parts.joined(separator: " · ")
        if tab.attributedTitle?.string != title { tab.attributedTitle = NSAttributedString(string: title) }
    }
}
