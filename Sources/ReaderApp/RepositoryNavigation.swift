import AppKit

private func navigationString(_ key: String) -> String {
    localized(key, table: "RepositoryNavigation")
}

/// A disclosure is the only trigger for discovery. Opening a document, changing
/// its comparison or drawing a collapsed section must never contact GitHub.
@MainActor
final class RepositoryNavigation: NSObject {
    final class Item: NSObject {
        enum Kind {
            case branches, pulls, files, group, manual, retry, status
            case branch(GitComparisonBranch)
            case pull(GitHubReviewClient.Pull)
        }

        let kind: Kind
        var title: String
        var help: String?
        var children: [Item]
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
    var onCompare: ((GitComparisonBranch) -> Void)?
    private let onRootChange: () -> Void

    var readBranches: (URL) async throws -> GitComparisonOptions = { root in
        try await GitInspection().comparisonOptions(for: root.appendingPathComponent("README.md"), root: root)
    }
    var readPulls: (URL) async throws -> [GitHubReviewClient.Pull] = { root in
        let client = GitHubReviewClient(root: root)
        let origin = try await client.origin()
        return try await client.openPulls(in: origin)
    }

    private let outline: NSOutlineView
    let files = Item(.files, sidebarString("Files"))
    let fileStatus = Item(.status, localized("repository.noFolder"))
    var isPresent: Bool { root != nil }
    var sections: [Item] { [branches, pulls, files] }
    private let branches = Item(.branches, navigationString("branches"))
    private let pulls = Item(.pulls, navigationString("pulls"))
    private var root: URL?
    private var baseline = GitComparisonBaseline.workingTree
    private var pullNumber: Int?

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

    func update(root: URL?, baseline: GitComparisonBaseline, pullNumber: Int?) {
        guard root != self.root || baseline != self.baseline || pullNumber != self.pullNumber else { return }
        self.baseline = baseline
        self.pullNumber = pullNumber
        if root != self.root {
            for section in [branches, pulls] where outline.isItemExpanded(section) {
                outline.collapseItem(section)
            }
            self.root = root
            reset(branches)
            reset(pulls)
            onRootChange()
        } else {
            refreshRows()
        }
    }

    private func refreshRows() {
        guard isPresent else { return }
        let count = outline.row(forItem: files)
        guard count > 0 else { return }
        outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<count), columnIndexes: IndexSet(integer: 0))
    }

    func refreshAfterCreation() {
        guard isPresent else { return }
        for section in [branches, pulls] {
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
        section.task?.cancel()
        section.task = nil
        section.needsLoad = true
        let message = navigationString(section === pulls ? "loadingPulls" : "loadingBranches")
        replaceChildren(of: section, with: [Item(.status, message)])
    }

    // reloadItem(..., reloadChildren: true) can synthesize another expansion.
    // Update only the changing rows, keeping the open section and manual entry alive.
    private func replaceChildren(of section: Item, with rows: [Item]) {
        guard outline.isItemExpanded(section) else {
            section.children = section === pulls ? [Item(.manual, navigationString("manual"))] + rows : rows
            return
        }
        let start = section === pulls ? 1 : 0
        let oldRows = IndexSet(integersIn: start..<section.children.count)
        outline.beginUpdates()
        section.children.removeSubrange(start...)
        outline.removeItems(at: oldRows, inParent: section, withAnimation: [])
        section.children.append(contentsOf: rows)
        outline.insertItems(
            at: IndexSet(integersIn: start..<section.children.count), inParent: section, withAnimation: [])
        outline.endUpdates()
    }

    private func load(_ section: Item) {
        guard let root, isEnabled, section.needsLoad, outline.isItemExpanded(section) else { return }
        section.needsLoad = false
        let showPulls = section === pulls
        let readPulls = readPulls
        let readBranches = readBranches
        section.task = Task { [weak self, weak section] in
            guard !Task.isCancelled else { return }
            var children: [Item] = []
            do {
                if showPulls {
                    let result = try await readPulls(root)
                    children = result.map { Item(.pull($0), "#\($0.number)  \($0.title)") }
                } else {
                    let options = try await readBranches(root)
                    for remote in [false, true] {
                        let group = options.branches.filter { $0.isRemote == remote }.map { Item(.branch($0), $0.name) }
                        guard !group.isEmpty else { continue }
                        let title = localized(remote ? "branchPicker.remoteBranch" : "branchPicker.localBranch")
                        if group.count == options.branches.count {
                            children = group
                        } else {
                            children.append(Item(.group, title, children: group))
                        }
                    }
                }
                if children.isEmpty {
                    let hint = Item(.status, navigationString(showPulls ? "emptyPulls" : "emptyBranches"))
                    if !showPulls { hint.help = navigationString("fetchHint") }
                    children = [hint]
                }
            } catch {
                let message =
                    showPulls
                    ? (error as? GitHubReviewError ?? .cannotRead).message : navigationString("branchFailure")
                let retry = Item(.retry, navigationString("retry"))
                retry.help = message
                children = [retry]
            }
            guard !Task.isCancelled, let self, let section, self.root == root, outline.isItemExpanded(section) else {
                return
            }
            section.task = nil
            replaceChildren(of: section, with: children)
            for child in children where !child.children.isEmpty { outline.expandItem(child) }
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
        case .retry:
            guard let section = outline.parent(forItem: item) as? Item else { return }
            reset(section)
            load(section)
        case .status: break
        }
    }

    func disclosureChanged(_ item: Item, expanded: Bool) {
        guard item === branches || item === pulls else { return }
        if expanded { load(item) } else { reset(item) }
    }

    func rowView(_ item: Item) -> NSView {
        if case .status = item.kind {
            let message = NSTextField(labelWithString: item.title)
            message.font = .systemFont(ofSize: 11)
            message.textColor = .secondaryLabelColor
            message.lineBreakMode = .byTruncatingTail
            message.toolTip = item.help ?? item.title
            message.setAccessibilityHelp(message.toolTip)
            return message
        }
        let entry = NSButton(title: item.title, target: self, action: #selector(press(_:)))
        entry.isBordered = false
        entry.isEnabled = isEnabled || item === files
        entry.alignment = .left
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
        case .manual, .retry:
            entry.font = .systemFont(ofSize: 12)
        case .pull(let pull):
            entry.image =
                NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "arrow.triangle.merge", accessibilityDescription: nil)
            let refs = "\(pull.head.ref) → \(pull.base.ref)"
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let text = NSMutableAttributedString(
                string: item.title,
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
            text.append(
                NSAttributedString(
                    string: "\n" + refs,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            entry.cell?.usesSingleLineMode = false
            entry.attributedTitle = text
            entry.toolTip = text.string
            entry.setAccessibilityLabel(item.title + ", " + refs)
        case .status: break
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
