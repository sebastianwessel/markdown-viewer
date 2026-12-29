import AppKit

/// The trailing split item is shared by navigation, Assistant and Explore.
/// Only explicit divider changes replace a preferred width. A temporary
/// constraint from another pane must leave that preference intact.
@MainActor
final class ReaderInspector {
    enum Tab { case outline, notes, chat }
    struct State {
        let collapsed: Bool
        let tab: Tab
    }

    let sidebar = ContentsSidebar()
    let item: NSSplitViewItem
    private let split: NSSplitViewController
    private let document: NSSplitViewItem
    private let files: NSSplitViewItem
    private weak var assistant: ReviewAssistant?
    private var inspectorWasCollapsed: Bool?
    private var navigationWidth: CGFloat?
    private var chatWidth: CGFloat?
    private var suggestedChatLayout: (window: CGFloat, inspector: CGFloat)?
    private var discoveryOpenedInspector = false
    private var compactExploreWidth: CGFloat?
    private var filesObservation: NSKeyValueObservation?
    private var openingFilesWidth: CGFloat = 0
    var onFilesTransition: (() -> Void)?
    private static let minimumChatWidth: CGFloat = 400

    init(split: NSSplitViewController, document: NSSplitViewItem, files: NSSplitViewItem) {
        self.split = split
        self.document = document
        self.files = files
        item = NSSplitViewItem(inspectorWithViewController: sidebar)
        // The workspace switcher belongs to the window. A full-height
        // inspector makes AppKit recenter it whenever Assistant changes
        // width or a discussion temporarily covers the document.
        item.allowsFullHeightLayout = false
        item.minimumThickness = 180
        item.maximumThickness = 600
        item.automaticMaximumThickness = 340
        item.preferredThicknessFraction = 0.20
        item.canCollapse = true
        // Opening Assistant for Compare should reflow the document in
        // place, without enlarging the window to preserve its old width.
        item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        item.canCollapseFromWindowResize = true
        item.holdingPriority = .init(255)
        // AppKit measures both Explore columns before restoring Files. Reserve
        // its space synchronously, while Explore can still become one column.
        // Once settled, use the actual layout to honor the user's preference.
        filesObservation = files.observe(\.isCollapsed, options: .prior) { [weak self] _, change in
            MainActor.assumeIsolated {
                guard let self else { return }
                if change.isPrior {
                    guard self.files.isCollapsed, self.compactExploreWidth != nil else { return }
                    self.openingFilesWidth = max(
                        self.files.minimumThickness, self.files.viewController.view.frame.width)
                } else {
                    self.openingFilesWidth = 0
                }
                if self.sidebar.showsDiscovery { self.onFilesTransition?() }
            }
        }
    }

    var state: State {
        let tab: Tab
        if sidebar.showsChat {
            tab = .chat
        } else if sidebar.showsNotes {
            tab = .notes
        } else {
            tab = .outline
        }
        return State(collapsed: item.isCollapsed, tab: tab)
    }

    func navigationChanged() {
        if inspectorWasCollapsed != nil { inspectorWasCollapsed = false }
    }

    func restore(_ state: State) {
        switch state.tab {
        case .chat where assistant != nil: sidebar.showChat()
        case .notes: sidebar.showNotes()
        default: sidebar.showOutline()
        }
        // A previous chat may have been wider than the space now
        // available for Outline. Let the constraints shrink it on return.
        let previous = item.collapseBehavior
        item.collapseBehavior = .useConstraints
        item.isCollapsed = state.collapsed
        item.collapseBehavior = previous
    }

    func canDock(in window: NSWindow?, comparing: Bool) -> Bool {
        guard let size = window?.contentLayoutRect.size else { return false }
        return (comparing || size.width >= (files.isCollapsed ? 790 : 960)) && size.height >= 480
            && availableInspectorWidth >= Self.minimumChatWidth
    }

    func present(_ assistant: ReviewAssistant, in window: NSWindow, comparing: Bool) {
        if canDock(in: window, comparing: comparing) {
            self.assistant = assistant
            inspectorWasCollapsed = item.isCollapsed
            item.isCollapsed = false
            assistant.dock(in: sidebar)
        } else {
            assistant.present(in: window)
        }
    }

    func detachChat() {
        assistant = nil
        guard let inspectorWasCollapsed else { return }
        sidebar.detachChat()
        if sidebar.showsDiscovery {
            self.inspectorWasCollapsed = nil
            return
        }
        resizeInspector(forChat: false)
        self.inspectorWasCollapsed = nil
        if inspectorWasCollapsed && !sidebar.showsNotes { item.isCollapsed = true }
    }

    func dockDiscovery(_ content: NSView, sharingTabs: Bool) {
        discoveryOpenedInspector = item.isCollapsed
        item.isCollapsed = false
        if sidebar.showsChat { assistant?.setChatVisible(false) }
        sidebar.displayDiscovery(content, sharingTabs: sharingTabs)
        resizeInspector(forChat: true)
        split.view.layoutSubtreeIfNeeded()
    }

    var canExpandExplore: Bool { availableInspectorWidth >= 700 }

    func expandExplore(_ expanded: Bool) {
        guard sidebar.showsDiscovery, expanded ? canExpandExplore : compactExploreWidth != nil else { return }
        let panes = split.splitView
        let width = expanded ? min(820, availableInspectorWidth) : compactExploreWidth ?? Self.minimumChatWidth
        compactExploreWidth = expanded ? sidebar.view.frame.width : nil
        // Expanded Explore can leave the document at its minimum width.
        // On the next sidebar toggle, allow the trailing column to shrink
        // via its lower holding priority before AppKit grows the window.
        files.collapseBehavior = expanded ? .useConstraints : .preferResizingSiblingsWithFixedSplitView
        item.maximumThickness = expanded ? 880 : 600
        item.automaticMaximumThickness = expanded ? 820 : 580
        split.view.layoutSubtreeIfNeeded()
        panes.setPosition(panes.bounds.maxX - min(availableInspectorWidth, width), ofDividerAt: 1)
    }

    func closeDiscovery(restoreCollapse: Bool) {
        expandExplore(false)
        guard sidebar.showsDiscovery else { return }
        sidebar.displayDiscovery(nil)
        if !sidebar.showsChat { resizeInspector(forChat: false) }
        if discoveryOpenedInspector && restoreCollapse { item.isCollapsed = true }
        discoveryOpenedInspector = false
        if sidebar.showsChat { assistant?.setChatVisible(!item.isCollapsed, focus: false) }
    }

    private var availableInspectorWidth: CGFloat {
        // The sidebar content can be inset from its split item. Measure from
        // the document's actual leading edge, including any system spacing.
        let panes = split.splitView
        // AppKit can announce a collapsed Files column before it updates
        // the embedded document’s frame, especially in right-to-left layouts.
        if files.isCollapsed { return panes.bounds.width - openingFilesWidth - document.minimumThickness }
        let page = document.viewController.view
        // Converted rectangles are physical coordinates. The inspector
        // occupies the trailing side, which is on the left in Arabic.
        let frame = panes.convert(page.bounds, from: page)
        let remaining =
            panes.userInterfaceLayoutDirection == .rightToLeft
            ? frame.maxX - panes.bounds.minX : panes.bounds.maxX - frame.minX
        return min(remaining, panes.bounds.width - files.minimumThickness) - document.minimumThickness
    }

    func windowDidResize() {
        guard compactExploreWidth == nil, let previous = suggestedChatLayout, !item.isCollapsed,
            sidebar.showsChat || sidebar.showsDiscovery
        else { return }
        let panes = split.splitView
        let width = sidebar.view.frame.width
        let available = availableInspectorWidth
        // A divider adjustment is a preference. A width capped by the other
        // panes is temporary and should not become one.
        if abs(width - previous.inspector) > 1, width < available - 1 {
            chatWidth = width
            suggestedChatLayout = nil
            return
        }
        suggestedChatLayout = (panes.bounds.width, width)
        guard panes.bounds.width < previous.window, document.viewController.view.bounds.width < 450 else { return }
        let suggested = Self.minimumChatWidth
        guard width > suggested + 1 else { return }
        panes.setPosition(panes.bounds.maxX - suggested, ofDividerAt: 1)
        suggestedChatLayout = (panes.bounds.width, sidebar.view.frame.width)
    }

    func resizeInspector(forChat visible: Bool) {
        let panes = split.splitView
        let current = sidebar.view.frame.width
        let available = availableInspectorWidth
        let target: CGFloat
        if visible {
            // Reopening an existing chat must not overwrite the Outline width.
            guard navigationWidth == nil else { return }
            navigationWidth = current > 0 ? current : panes.bounds.width * 0.20
            item.automaticMaximumThickness = 580
            item.minimumThickness = Self.minimumChatWidth
            item.preferredThicknessFraction = 0.37
            // A manually widened Outline or Notes pane already has room.
            // Keep it in place until the reader chooses a separate chat width.
            target = current >= Self.minimumChatWidth ? current : (chatWidth ?? Self.minimumChatWidth)
        } else {
            guard let navigationWidth else { return }
            self.navigationWidth = nil
            // A narrow window can cap Chat without the user moving its divider.
            let moved = suggestedChatLayout.map { abs(current - $0.inspector) > 1 && current < available - 1 } ?? true
            suggestedChatLayout = nil
            if moved && current >= item.minimumThickness {
                chatWidth = current >= available - 1 ? max(chatWidth ?? 0, current) : current
            }
            item.minimumThickness = 180
            item.automaticMaximumThickness = 340
            item.preferredThicknessFraction = 0.20
            target = navigationWidth >= Self.minimumChatWidth && moved ? current : navigationWidth
        }
        split.view.layoutSubtreeIfNeeded()
        guard !item.isCollapsed else { return }
        // AppKit accounts for the divider. Subtracting its thickness again
        // grows the inspector by one point on every tab switch.
        let position = panes.bounds.maxX - max(item.minimumThickness, min(available, target))
        panes.setPosition(position, ofDividerAt: 1)
        if visible && chatWidth == nil {
            suggestedChatLayout = (panes.bounds.width, sidebar.view.frame.width)
        }
    }
}
