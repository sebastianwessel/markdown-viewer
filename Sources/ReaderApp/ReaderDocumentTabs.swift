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

    func fileTab(for url: URL, requiresReading: Bool = false) -> ReaderWindow? {
        for tab in window?.tabGroup?.windows ?? [] {
            guard let owner = tab.windowController as? ReaderWindow, owner !== self, owner.documentURL == url,
                owner.showsLocalFile, owner.window?.attachedSheet == nil,
                owner.treeRoot == treeRoot, owner.openedProjectRoot == openedProjectRoot,
                owner.projectIdentity == projectIdentity, openedProjectRoot == nil || projectAccessCurrent,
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
