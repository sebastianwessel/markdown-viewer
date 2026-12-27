import AppKit

extension ReaderWindow {
    var hasDocumentTab: Bool { documentURL != nil || writer != nil || reviewContent != nil }

    func showDocumentTabs() {
        guard hasDocumentTab, let window, window.isVisible, window.tabGroup?.isTabBarVisible == false else { return }
        window.toggleTabBar(nil)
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

    var showsLocalFile: Bool {
        reviewContent == nil && !exploreActive && activePull == nil && !comparison.isPreviewingHistory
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
        let destination =
            visibleReviewTitle ?? (relatedPassages.isExploring ? passageString("related") : duplicateRevision)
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
