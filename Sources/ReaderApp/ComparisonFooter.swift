import AppKit
import ReaderRendering

private func footerString(_ key: String) -> String {
    localized(key, table: "ComparisonFooter")
}

/// Keep the two selectors in the same order as the revision panes. Each
/// selection describes a complete comparison so a cancelled change can restore both.
@MainActor
final class ComparisonFooter: NSViewController {
    var onBaselineChange: ((GitComparisonBaseline) -> Void)?
    private let previous = NSPopUpButton(frame: .zero, pullsDown: false)
    private let current = NSPopUpButton(frame: .zero, pullsDown: false)
    private var options: GitComparisonOptions?
    private var baseline = GitComparisonBaseline.workingTree
    private var status: String?
    private var historical = false
    private var dates: (before: Date?, after: Date)?
    private var menuGeneration = 0

    override func loadView() {
        let root = NSView()
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(separator)
        let before = addRow(previous, title: localized("changes.before"), to: root)
        let after = addRow(current, title: localized("changes.current"), to: root)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: root.topAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: ReaderChrome.inset),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -ReaderChrome.inset),
            before.widthAnchor.constraint(equalTo: after.widthAnchor),
            previous.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            current.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: ReaderChrome.gap),
            current.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        view = root
        updateContext(snapshot: nil, reloadChoices: true)
    }

    private func addRow(_ picker: NSPopUpButton, title: String, to root: NSView) -> NSTextField {
        let caption = NSTextField(labelWithString: title)
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        caption.textColor = .secondaryLabelColor
        caption.setContentCompressionResistancePriority(.required, for: .horizontal)
        caption.setAccessibilityElement(false)
        picker.controlSize = .regular
        picker.cell?.lineBreakMode = .byTruncatingMiddle
        picker.autoenablesItems = false
        picker.target = self
        picker.action = #selector(selectPopupItem(_:))
        picker.setAccessibilityLabel(title)
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picker.setContentHuggingPriority(.init(240), for: .horizontal)
        for control in [caption, picker] as [NSView] {
            control.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(control)
        }
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            caption.centerYAnchor.constraint(equalTo: picker.centerYAnchor),
            picker.leadingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 6),
            picker.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        ])
        return caption
    }

    func setComparisonContext(
        _ options: GitComparisonOptions?, baseline: GitComparisonBaseline,
        snapshot: GitSnapshot? = nil, status: String? = nil, dates: (before: Date?, after: Date)? = nil
    ) {
        _ = view
        let reloadChoices =
            self.options != options || self.baseline != baseline || (options == nil && self.status != status)
        self.dates = dates
        self.options = options
        self.baseline = baseline
        self.status = status
        updateContext(snapshot: snapshot, reloadChoices: reloadChoices)
    }

    private var checkout: GitComparisonBranch? {
        guard let options else { return nil }
        if let name = options.source {
            return GitComparisonBranch(ref: "refs/heads/" + name, name: name, isRemote: false)
        }
        guard let commit = options.sourceCommit else { return nil }
        return GitComparisonBranch(
            ref: "HEAD", name: localized("branchPicker.detached"), isRemote: false, pinnedCommit: commit)
    }

    private var selection: (source: GitComparisonBranch?, target: GitComparisonBranch?) {
        switch baseline {
        case .workingTree:
            return (checkout, nil)
        case .branch(let ref):
            let target =
                options?.branches.first { $0.ref == ref }
                ?? GitComparisonBranch(
                    ref: ref, name: String(ref.split(separator: "/", maxSplits: 2).last ?? ""),
                    isRemote: ref.hasPrefix("refs/remotes/"))
            return (checkout, target)
        case .pair(let source, let target):
            return (source, target)
        }
    }

    /// Picking a line on the other side reverses a comparison without an
    /// intermediate self-comparison. Carry pinned PR commits across side changes.
    private func comparison(
        picking branch: GitComparisonBranch, for picker: NSPopUpButton,
        source: GitComparisonBranch?, target: GitComparisonBranch?
    ) -> GitComparisonBaseline? {
        if let target {
            let other = picker === current ? target : source
            if branch == other {
                guard let source else { return nil }
                return .pair(source: target, target: source)
            }
            if picker === current {
                if branch == source { return baseline }
                return .pair(source: branch, target: target)
            }
            if case .pair(let source, _) = baseline { return .pair(source: source, target: branch) }
            return .branch(branch.ref)
        }
        guard branch != source else { return nil }
        if picker === previous { return .branch(branch.ref) }
        guard let source else { return nil }
        return .pair(source: branch, target: source)
    }

    private func rebuildMenus() {
        // The View menu can still be tracking a choice from a previous repository.
        menuGeneration += 1
        for picker in [previous, current] {
            picker.removeAllItems()
            guard options != nil else {
                picker.addItem(withTitle: status ?? localized("comparison.loading"))
                continue
            }
            let title = footerString(picker === previous ? "lastChange" : "workingCopy")
            picker.addItem(withTitle: title)
            picker.lastItem?.tag = menuGeneration
            picker.lastItem?.representedObject = GitComparisonBaseline.workingTree
            picker.lastItem?.toolTip = localized("comparison.baseline")
        }
        guard let options else { return }
        var branches = options.branches
        if let checkout { branches.insert(checkout, at: 0) }
        let (source, target) = selection
        let selected = [source, target].compactMap { $0 }
        let extras = selected.filter { !branches.contains($0) }
        let names = Dictionary(grouping: branches, by: \.name)
        for (heading, group) in [
            ("", extras),
            (localized("branchPicker.local"), branches.filter { !$0.isRemote }),
            (localized("branchPicker.remote"), branches.filter(\.isRemote)),
        ] where !group.isEmpty {
            for picker in [previous, current] {
                picker.menu?.addItem(.separator())
                if !heading.isEmpty {
                    picker.menu?.addItem(NSMenuItem(title: heading, action: nil, keyEquivalent: ""))
                    picker.lastItem?.isEnabled = false
                }
                for branch in group {
                    let missing = heading.isEmpty && branch.pinnedCommit == nil
                    var title = branch.name
                    if missing {
                        title += " · " + footerString("unavailable")
                    } else if let commit = branch.pinnedCommit {
                        title += " · " + String(commit.prefix(8))
                    } else if (names[branch.name]?.count ?? 0) > 1 {
                        title +=
                            " · "
                            + localized(branch.isRemote ? "branchPicker.remoteBranch" : "branchPicker.localBranch")
                    }
                    let value = comparison(picking: branch, for: picker, source: source, target: target)
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    item.tag = menuGeneration
                    item.representedObject = value
                    item.isEnabled = !missing && value != nil
                    item.indentationLevel = heading.isEmpty ? 0 : 1
                    item.toolTip = [branch.ref, branch.pinnedCommit].compactMap { $0 }.joined(separator: "\n")
                    picker.menu?.addItem(item)
                }
            }
        }
    }

    private func updateContext(snapshot: GitSnapshot?, reloadChoices: Bool) {
        let wasHistorical = historical
        historical = baseline == .workingTree && snapshot?.currentCommit != nil
        if reloadChoices || historical || wasHistorical {
            rebuildMenus()
        }
        for picker in [previous, current] {
            let item = picker.itemArray.first { $0.representedObject as? GitComparisonBaseline == baseline }
            if historical {
                let id = picker === current ? snapshot?.currentCommit : snapshot?.baseCommit
                let date = picker === current ? dates?.after : dates?.before
                let label =
                    date?.formatted(date: .abbreviated, time: .omitted) ?? id.map {
                        timelineString("revision") + " · " + $0.prefix(8)
                    } ?? timelineString("created")
                let revision = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                revision.state = .on
                revision.toolTip = id
                picker.menu?.insertItem(revision, at: 0)
                picker.select(revision)
            } else {
                picker.select(item ?? picker.item(at: 0))
            }
            picker.isEnabled = options != nil
        }

        let (source, target) = selection
        let name = source?.name ?? localized("branchPicker.detached")
        var sourceDetail = String(
            format: localized(baseline == .workingTree ? "branchPicker.workingCopy" : "branchPicker.source"), name)
        if let ref = source?.ref { sourceDetail += "\n" + ref }
        let head = snapshot?.currentCommit ?? source?.pinnedCommit ?? (source == checkout ? options?.sourceCommit : nil)
        if historical { sourceDetail = current.titleOfSelectedItem ?? "" }
        if let head { sourceDetail += "\n" + head }
        var baseDetail = previous.titleOfSelectedItem ?? localized("comparison.loading")
        if let target {
            baseDetail += "\n" + target.ref
            if let tip = snapshot?.targetCommit ?? target.pinnedCommit { baseDetail += "\n" + tip }
        }
        if let base = snapshot?.baseCommit {
            baseDetail +=
                "\n" + (baseline == .workingTree ? base : String(format: localized("branchPicker.sharedCommit"), base))
        } else if baseline == .workingTree && snapshot != nil {
            baseDetail += "\n" + localized("branchPicker.noCommits")
        }
        if let status, previous.titleOfSelectedItem != status { baseDetail += "\n" + status }
        current.toolTip = options == nil ? baseDetail : sourceDetail
        current.setAccessibilityHelp(current.toolTip)
        previous.toolTip = baseDetail
        previous.setAccessibilityHelp(baseDetail)
    }

    /// Reuse the popup choices in View, including the selected and unavailable
    /// refs. Previous stays at the top level and Current has its own submenu.
    func makeBaselineMenu() -> NSMenu {
        _ = view
        let menu = NSMenu(title: localized("branchPicker.baseline"))
        menu.autoenablesItems = false
        guard options != nil else {
            menu.addItem(withTitle: previous.title, action: nil, keyEquivalent: "").isEnabled = false
            return menu
        }
        let title = localized("changes.current") + " · " + (current.titleOfSelectedItem ?? "")
        let source = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        source.isEnabled = current.isEnabled
        source.toolTip = current.toolTip
        source.submenu = NSMenu(title: title)
        source.submenu?.autoenablesItems = false
        menu.addItem(.separator())
        for picker in [previous, current] {
            let destination = picker === previous ? menu : source.submenu
            for entry in picker.itemArray {
                let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                item.tag = menuGeneration
                item.isEnabled = entry.isEnabled && picker.isEnabled
                item.indentationLevel = entry.indentationLevel
                item.representedObject = entry.representedObject
                item.toolTip = entry.toolTip
                if entry.representedObject != nil {
                    item.action = #selector(selectMenuItem(_:))
                    item.target = self
                    if picker === previous {
                        item.title = String(format: localized("branchPicker.compareWith"), entry.title)
                    }
                }
                let active =
                    historical
                    ? entry === picker.item(at: 0) : entry.representedObject as? GitComparisonBaseline == baseline
                if active {
                    item.state = .on
                    item.toolTip = picker.toolTip
                }
                destination?.addItem(entry.isSeparatorItem ? .separator() : item)
            }
        }
        return menu
    }

    @objc private func selectMenuItem(_ item: NSMenuItem) {
        if item.tag == menuGeneration, item.isEnabled, let value = item.representedObject as? GitComparisonBaseline {
            onBaselineChange?(value)
        }
    }

    @objc private func selectPopupItem(_ picker: NSPopUpButton) {
        if let item = picker.selectedItem { selectMenuItem(item) }
    }
}
