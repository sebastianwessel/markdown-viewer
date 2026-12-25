import AppKit
import CryptoKit
import ReaderRendering

private func navigationString(_ key: String) -> String {
    localized(key, table: "RepositoryNavigation")
}

/// A disclosure is the only trigger for discovery. Opening a document, changing
/// its comparison or drawing a collapsed section must never contact GitHub.
@MainActor
final class RepositoryNavigation: NSObject {
    final class Item: NSObject {
        enum Kind {
            case branches, pulls, files, group, manual, setup, retry, failure, status, filter
            case branch(GitComparisonBranch)
            case pull(GitHubReviewClient.Pull)
        }

        let kind: Kind
        var title: String
        var help: String?
        var children: [Item]
        var messageHeight: CGFloat?
        var needsLoad = true
        var task: Task<Void, Never>?

        init(_ kind: Kind, _ title: String, children: [Item] = []) {
            self.kind = kind
            self.title = title
            self.children = children
        }

        var isSection: Bool {
            switch kind {
            case .branches, .pulls, .files: return true
            default: return false
            }
        }
    }

    var onOpenPull: ((GitHubReviewClient.Pull?) -> Void)?
    var onSetup: (() -> Void)?
    var onCompare: ((GitComparisonBranch) -> Void)?
    private let onRootChange: () -> Void

    var readBranches: (URL) async throws -> GitComparisonOptions = { root in
        try await GitInspection().comparisonOptions(for: root.appendingPathComponent("README.md"), root: root)
    }
    var readPulls: (URL, String) async throws -> [GitHubReviewClient.Pull] = { root, expectedOrigin in
        let client = GitHubReviewClient(root: root)
        let origin = try await client.origin()
        guard origin == expectedOrigin else { throw GitHubReviewError.stale }
        return try await client.openPulls(in: origin)
    }

    private let outline: NSOutlineView
    let files = Item(.files, sidebarString("Files"))
    let fileStatus = Item(.status, localized("repository.noFolder"))
    var isPresent: Bool { root != nil }
    var sections: [Item] { gitHubOrigin == nil ? [branches, files] : [branches, pulls, files] }
    private let branches = Item(.branches, navigationString("branches"))
    private let pulls = Item(.pulls, navigationString("pulls"))
    private var root: URL?
    private var gitHubOrigin: String?

    func canPropose(_ file: URL) -> Bool {
        guard let root, gitHubOrigin != nil else { return false }
        return GitInspection.root(containing: file.deletingLastPathComponent())?.path == root.path
    }

    private var baseline = GitComparisonBaseline.workingTree
    private var pullNumber: Int?
    private var availableBranches: [GitComparisonBranch] = []
    private var branchQuery = ""

    static let recentPrefix = "ReaderRecentPull."
    var defaults = UserDefaults.standard
    private var recent: (number: Int, repository: String)?

    // Keep only a number per GitHub repository. A moved origin cannot use
    // the previous repository's hint, even if its local folder is unchanged.
    private func recentKey(for repository: String) -> String {
        Self.recentPrefix + Data(SHA256.hash(data: Data(repository.lowercased().utf8))).base64EncodedString()
    }

    func remember(_ pull: GitHubReviewClient.Pull) {
        guard isPresent, pull.state == "open", pull.number > 0, let repository = pull.base.repo?.name else { return }
        defaults.set(pull.number, forKey: recentKey(for: repository))
        recent = (pull.number, repository)
        refreshRows(onlyPulls: true)
    }

    func clearRecentPull() {
        recent = nil
        refreshRows(onlyPulls: true)
    }

    private func pullRows(_ list: [GitHubReviewClient.Pull]) -> [Item] {
        var ordered = list
        if let repository = list.first?.base.repo?.name {
            let number = defaults.integer(forKey: recentKey(for: repository))
            if let index = list.firstIndex(where: {
                $0.number == number && $0.state == "open" && $0.belongs(to: repository)
            }) {
                recent = (number, repository)
                ordered.insert(ordered.remove(at: index), at: 0)
            }
        }
        return ordered.map { Item(.pull($0), "#\($0.number)  \($0.title)") }
    }

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled {
                load(branches)
                load(pulls)
            } else {
                cancelLoading()
            }
            refreshRows()
        }
    }

    init(outline: NSOutlineView, onRootChange: @escaping () -> Void) {
        self.outline = outline
        self.onRootChange = onRootChange
    }

    func update(root: URL?, gitHubOrigin: String?, baseline: GitComparisonBaseline, pullNumber: Int?) {
        let origin = root == nil ? nil : gitHubOrigin
        let previousOrigin = self.gitHubOrigin
        guard
            root != self.root || origin != previousOrigin || baseline != self.baseline
                || pullNumber != self.pullNumber
        else { return }
        self.baseline = baseline
        self.pullNumber = pullNumber
        if root != self.root {
            for section in [branches, pulls] where outline.isItemExpanded(section) {
                outline.collapseItem(section)
            }
            self.root = root
            self.gitHubOrigin = origin
            reset(branches)
            reset(pulls)
            onRootChange()
        } else {
            if origin != previousOrigin {
                // Local discovery may finish after a file was selected. Only
                // change the PR section, preserving expanded folders and focus.
                if outline.isItemExpanded(pulls) { outline.collapseItem(pulls) }
                reset(pulls)
                self.gitHubOrigin = origin
                if previousOrigin == nil {
                    outline.insertItems(at: IndexSet(integer: 1), inParent: nil, withAnimation: [])
                } else if origin == nil {
                    outline.removeItems(at: IndexSet(integer: 1), inParent: nil, withAnimation: [])
                }
            }
            refreshRows()
        }
    }

    private func refreshRows(onlyPulls: Bool = false) {
        guard isPresent, !onlyPulls || outline.isItemExpanded(pulls) else { return }
        let start = onlyPulls ? outline.row(forItem: pulls) + 1 : 0
        let end = outline.row(forItem: files)
        guard end > start else { return }
        outline.reloadData(forRowIndexes: IndexSet(integersIn: start..<end), columnIndexes: IndexSet(integer: 0))
    }

    func refreshAfterGitChange(branchesChanged: Bool) {
        guard isPresent else { return }
        for section in branchesChanged ? [branches, pulls] : [pulls] {
            reset(section)
            load(section)
        }
    }

    func cancelLoading() {
        for section in [branches, pulls] where section.task != nil {
            section.task?.cancel()
            section.task = nil
            outline.collapseItem(section)
        }
    }

    private func reset(_ section: Item) {
        if section === branches {
            branchQuery = ""
            availableBranches = []
        } else {
            recent = nil
        }
        section.task?.cancel()
        section.task = nil
        section.needsLoad = true
        let message = navigationString(section === pulls ? "loadingPulls" : "loadingBranches")
        replaceChildren(of: section, with: [Item(.status, message)])
    }

    // reloadItem(..., reloadChildren: true) can synthesize another expansion.
    // Update only the changing rows, keeping the open section and manual entry alive.
    private func replaceChildren(of section: Item, with rows: [Item], keepingFilter: Bool = false) {
        guard outline.isItemExpanded(section) else {
            section.children = section === pulls ? [Item(.manual, navigationString("manual"))] + rows : rows
            return
        }
        let start = section === pulls || keepingFilter ? 1 : 0
        let oldRows = IndexSet(integersIn: start..<section.children.count)
        outline.beginUpdates()
        section.children.removeSubrange(start...)
        outline.removeItems(at: oldRows, inParent: section, withAnimation: [])
        section.children.append(contentsOf: rows)
        outline.insertItems(
            at: IndexSet(integersIn: start..<section.children.count), inParent: section, withAnimation: [])
        outline.endUpdates()
        if let first = rows.first, case .failure = first.kind { resizeMessages() }
        for row in rows where !row.children.isEmpty { outline.expandItem(row) }
    }

    // AppKit caches row heights. Measure after insertion, when the actual
    // column width and indentation are available, outside the height delegate.
    func resizeMessages() {
        var changed = IndexSet()
        // A failure replaces the list. Only Pull Requests keeps its manual entry above it.
        for item in [branches.children.first, pulls.children.dropFirst().first, fileStatus].compactMap({ $0 }) {
            if item !== fileStatus {
                guard case .failure = item.kind else { continue }
            }
            let row = outline.row(forItem: item)
            guard row >= 0 else { continue }
            let width = outline.frameOfCell(atColumn: 0, row: row).width
            guard width > 0, let cell = messageLabel(item).cell else { continue }
            let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
            let height = max(ReaderChrome.actionSize, ceil(size.height))
            guard item.messageHeight != height else { continue }
            item.messageHeight = height
            changed.insert(row)
        }
        if !changed.isEmpty { outline.noteHeightOfRows(withIndexesChanged: changed) }
    }

    private func load(_ section: Item) {
        guard let root, isEnabled, section.needsLoad, outline.isItemExpanded(section) else { return }
        section.needsLoad = false
        let showPulls = section === pulls
        let origin = gitHubOrigin
        let readPulls = readPulls
        let readBranches = readBranches
        section.task = Task { [weak self, weak section] in
            guard !Task.isCancelled else { return }
            var children: [Item] = []
            do {
                if showPulls {
                    guard let origin else { return }
                    let result = try await readPulls(root, origin)
                    guard !Task.isCancelled, let self else { return }
                    children = pullRows(result)
                } else {
                    let options = try await readBranches(root)
                    guard !Task.isCancelled, let self else { return }
                    availableBranches = options.branches
                    if availableBranches.count > 12 { children.append(Item(.filter, navigationString("filter"))) }
                    children += branchRows()
                }
                if children.isEmpty {
                    let hint = Item(.status, navigationString(showPulls ? "emptyPulls" : "emptyBranches"))
                    if !showPulls { hint.help = navigationString("fetchHint") }
                    children = [hint]
                }
            } catch {
                let failure = error as? GitHubReviewError ?? .cannotRead
                let message = showPulls ? failure.message : navigationString("branchFailure")
                children = [Item(.failure, message)]
                #if !APP_STORE
                    if showPulls, self?.onSetup != nil, PullRequestGuide.Issue(failure)?.tools == true {
                        children.append(Item(.setup, assistantString("setup.open")))
                    }
                #endif
                let retry = Item(.retry, navigationString("retry"))
                retry.help = message
                children.append(retry)
            }
            guard !Task.isCancelled, let self, let section, self.root == root, outline.isItemExpanded(section) else {
                return
            }
            section.task = nil
            replaceChildren(of: section, with: children)
        }
    }

    private func isCurrent(_ item: Item) -> Bool {
        switch item.kind {
        case .pull(let pull): return pull.number == pullNumber
        case .branch(let branch):
            guard pullNumber == nil else { return false }
            switch baseline {
            case .workingTree: return false
            case .branch(let ref): return ref == branch.ref
            case .pair(_, let target): return target == branch
            }
        default: return false
        }
    }

    @objc private func press(_ sender: NSButton) {
        let row = outline.row(for: sender)
        guard row >= 0, outline.view(atColumn: 0, row: row, makeIfNecessary: false) === sender,
            let item = outline.item(atRow: row) as? Item
        else { return }
        choose(item)
    }

    private func choose(_ item: Item) {
        guard root != nil, isEnabled || item === files, outline.row(forItem: item) >= 0 else { return }
        switch item.kind {
        case .branches, .pulls, .files, .group:
            if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
        case .branch(let branch): onCompare?(branch)
        case .pull(let pull): onOpenPull?(pull)
        case .manual: onOpenPull?(nil)
        case .setup: onSetup?()
        case .retry:
            guard let section = outline.parent(forItem: item) as? Item else { return }
            reset(section)
            load(section)
        case .status, .failure, .filter: break
        }
    }

    func disclosureChanged(_ item: Item, expanded: Bool) {
        guard item === branches || item === pulls else { return }
        if expanded { load(item) } else { reset(item) }
    }

    private func messageLabel(_ item: Item) -> NSTextField {
        let reason = NSTextField(wrappingLabelWithString: item.title)
        reason.font = .preferredFont(forTextStyle: .callout)
        reason.textColor = .secondaryLabelColor
        reason.toolTip = item.title
        return reason
    }

    func rowView(_ item: Item) -> NSView {
        if item === fileStatus { return messageLabel(item) }
        if case .failure = item.kind { return messageLabel(item) }
        if case .status = item.kind {
            let message = NSTextField(labelWithString: item.title)
            message.font = .systemFont(ofSize: 11)
            message.textColor = .secondaryLabelColor
            message.lineBreakMode = .byTruncatingTail
            message.toolTip = item.help ?? item.title
            message.setAccessibilityHelp(message.toolTip)
            return message
        }
        if case .filter = item.kind {
            let field = NSSearchField()
            field.placeholderString = item.title
            field.setAccessibilityLabel(item.title)
            field.toolTip = navigationString("filterHelp")
            field.setAccessibilityHelp(field.toolTip)
            field.controlSize = .regular
            field.isEnabled = isEnabled
            field.stringValue = branchQuery
            field.delegate = self
            return field
        }
        let entry: NSButton
        switch item.kind {
        case .branch:
            let button = BranchButton(title: item.title, target: self, action: #selector(press(_:)))
            button.navigation = self
            button.focusRingType = .exterior
            entry = button
        case .setup, .manual, .retry:
            entry = ReaderActionButton(title: item.title, target: self, action: #selector(press(_:)))
        default:
            entry = NSButton(title: item.title, target: self, action: #selector(press(_:)))
        }
        entry.isBordered = false
        entry.isEnabled = isEnabled || item === files
        entry.alignment = entry.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        entry.toolTip = item.help ?? item.title
        entry.cell?.lineBreakMode = .byTruncatingMiddle
        entry.setAccessibilityLabel(item.title)
        switch item.kind {
        case .branches, .pulls, .files:
            entry.font = .systemFont(ofSize: 12, weight: .semibold)
            entry.contentTintColor = .secondaryLabelColor
            if item !== files { entry.toolTip = navigationString(item === pulls ? "pullsHelp" : "branchesHelp") }
        case .group:
            entry.font = .systemFont(ofSize: 12, weight: .medium)
        case .branch(let branch):
            entry.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
            entry.toolTip = String(format: localized("branchPicker.compareWith"), branch.name)
        case .setup:
            entry.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
            entry.contentTintColor = .controlAccentColor
        case .retry:
            entry.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
            entry.contentTintColor = .controlAccentColor
            entry.setAccessibilityHelp(item.help)
        case .manual:
            entry.font = .systemFont(ofSize: 12)
        case .pull(let pull):
            entry.image =
                NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "arrow.triangle.merge", accessibilityDescription: nil)
            let refs = "\(pull.head.ref) → \(pull.base.ref)"
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            var title = item.title
            if let recent, recent.number == pull.number, pull.belongs(to: recent.repository), !isCurrent(item) {
                title = String(format: navigationString("resume"), pull.number, pull.title)
            }
            let text = NSMutableAttributedString(
                string: title,
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
            text.append(
                NSAttributedString(
                    string: "\n" + refs,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            entry.cell?.usesSingleLineMode = false
            entry.attributedTitle = text
            entry.toolTip = text.string
            entry.setAccessibilityLabel(title + ", " + refs)
        case .status, .failure, .filter: break
        }
        if isCurrent(item) {
            entry.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
            entry.setAccessibilityValue(navigationString("active"))
        }
        if entry.image != nil {
            entry.imagePosition = .imageLeading
            entry.imageScaling = .scaleProportionallyDown
        }
        entry.setAccessibilityHelp(entry.toolTip)
        return entry
    }
}

extension RepositoryNavigation: NSSearchFieldDelegate {
    private func branchRows() -> [Item] {
        let query = branchQuery.trimmingCharacters(in: .whitespaces)
        let matches =
            query.isEmpty ? availableBranches : availableBranches.filter { $0.name.localizedStandardContains(query) }
        if matches.isEmpty && !query.isEmpty { return [Item(.status, navigationString("noMatches"))] }
        var rows: [Item] = []
        for remote in [false, true] {
            let group = matches.filter { $0.isRemote == remote }.map { Item(.branch($0), $0.name) }
            guard !group.isEmpty else { continue }
            if group.count == availableBranches.count {
                rows = group
            } else {
                let title = localized(remote ? "branchPicker.remoteBranch" : "branchPicker.localBranch")
                rows.append(Item(.group, title, children: group))
            }
        }
        return rows
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, outline.row(for: field) >= 0,
            outline.isItemExpanded(branches),
            isEnabled, field.stringValue != branchQuery
        else { return }
        branchQuery = field.stringValue
        replaceChildren(of: branches, with: branchRows(), keepingFilter: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard isEnabled, outline.row(for: control) >= 0, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            let rows = branches.children.dropFirst()
            if rows.count == 1, let row = rows.first, row.children.count == 1, let branch = row.children.first {
                choose(branch)
            } else {
                focusBranch(from: control, step: 1)
            }
        case #selector(NSResponder.moveDown(_:)):
            focusBranch(from: control, step: 1)
        default: return false
        }
        return true
    }

    // Keyboard focus moves through action buttons, keeping the open file
    // as the outline's sole selection. Never compare on arrow-key traversal.
    fileprivate func focusBranch(from view: NSView, step: Int) {
        var row = outline.row(for: view)
        guard row >= 0, isEnabled else { return }
        if step == 0 {
            guard let first = branches.children.first, case .filter = first.kind else { return }
            row = outline.row(forItem: first)
        } else {
            row += step
        }
        while row >= 0, row < outline.numberOfRows, let item = outline.item(atRow: row) as? Item {
            switch item.kind {
            case .filter, .branch:
                outline.scrollRowToVisible(row)
                let target = outline.view(atColumn: 0, row: row, makeIfNecessary: true)
                outline.window?.makeFirstResponder(target)
                return
            case .group where step != 0: row += step
            default: return
            }
        }
    }
}

private final class BranchButton: NSButton {
    weak var navigation: RepositoryNavigation?
    override var acceptsFirstResponder: Bool { isEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        contentTintColor = .controlAccentColor
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        contentTintColor = nil
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            return super.keyDown(with: event)
        }
        switch event.keyCode {
        case 36, 76: if !event.isARepeat { performClick(nil) }
        case 125: navigation?.focusBranch(from: self, step: 1)
        case 126: navigation?.focusBranch(from: self, step: -1)
        case 53: navigation?.focusBranch(from: self, step: 0)
        default: super.keyDown(with: event)
        }
    }
}
