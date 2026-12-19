import AppKit

private func footerString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "ComparisonFooter")
}

/// The comparison belongs to the repository, not to an individual document. Keep
/// its context with the file tree and disclose commit details on hover.
@MainActor
final class ComparisonFooter: NSViewController {
    var onBaselineChange: ((GitComparisonBaseline) -> Void)?

    private let source = NSTextField(labelWithString: "")
    private let branchIcon = NSImageView()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private var options: GitComparisonOptions?
    private var baseline = GitComparisonBaseline.workingTree
    private var noCommits = false
    private var status: String?
    private var detailText = ""
    private var populatedChoices: [Choice] = []

    private struct Choice: Equatable {
        let title: String
        var baseline: GitComparisonBaseline? = nil
        var indented = false
        var separator = false
        var unavailable = false
    }

    override func loadView() {
        let root = NSView()
        let separator = NSBox()
        separator.boxType = .separator
        branchIcon.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "arrow.triangle.turn.up.right.diamond", accessibilityDescription: nil)
        branchIcon.contentTintColor = .secondaryLabelColor
        branchIcon.imageScaling = .scaleProportionallyDown
        branchIcon.setAccessibilityElement(false)
        source.font = .systemFont(ofSize: 12, weight: .medium)
        source.textColor = .secondaryLabelColor
        source.lineBreakMode = .byTruncatingMiddle
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picker.controlSize = .regular
        picker.cell?.lineBreakMode = .byTruncatingMiddle
        picker.autoenablesItems = false
        picker.target = self
        picker.action = #selector(selectPopupItem)
        picker.setAccessibilityLabel(localized("branchPicker.baseline"))
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picker.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for control in [separator, branchIcon, source, picker] as [NSView] {
            control.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(control)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: root.topAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            source.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            source.leadingAnchor.constraint(equalTo: branchIcon.trailingAnchor, constant: 6),
            source.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            branchIcon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            branchIcon.centerYAnchor.constraint(equalTo: source.centerYAnchor),
            branchIcon.widthAnchor.constraint(equalToConstant: 15),
            branchIcon.heightAnchor.constraint(equalToConstant: 15),
            picker.topAnchor.constraint(equalTo: source.bottomAnchor, constant: 8),
            picker.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            picker.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            picker.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        view = root
        updateContext(snapshot: nil)
    }

    func setComparisonContext(_ options: GitComparisonOptions?, baseline: GitComparisonBaseline,
                              snapshot: GitSnapshot? = nil, status: String? = nil) {
        _ = view
        self.options = options
        self.baseline = baseline
        self.status = status
        noCommits = baseline == .workingTree && snapshot != nil && snapshot?.baseCommit == nil
        updateContext(snapshot: snapshot)
    }

    private var choices: [Choice] {
        guard let options else {
            return [Choice(title: status ?? localized("comparison.loading"))]
        }
        var result = [Choice(title: localized("comparison.baseline"), baseline: .workingTree)]
        if !options.branches.isEmpty {
            result.append(Choice(title: "", separator: true))
            let branchesByName = Dictionary(grouping: options.branches, by: \.name)
            for isRemote in [false, true] {
                let branches = options.branches.filter { $0.isRemote == isRemote }
                guard !branches.isEmpty else { continue }
                result.append(Choice(title: localized(isRemote ? "branchPicker.remote" : "branchPicker.local")))
                for branch in branches {
                    var title = String(format: localized("branchPicker.compareWith"), branch.name)
                    if (branchesByName[branch.name]?.count ?? 0) > 1 {
                        title += " · " + localized(isRemote ? "branchPicker.remoteBranch" : "branchPicker.localBranch")
                    }
                    result.append(Choice(title: title, baseline: .branch(branch.ref), indented: true))
                }
            }
        }
        // A selected remote-tracking ref can disappear after a fetch/prune. Keep
        // that choice visible so the user can recover by selecting another one.
        if case let .branch(ref) = baseline, !options.branches.contains(where: { $0.ref == ref }) {
            let name = ref.split(separator: "/", maxSplits: 2).last.map(String.init) ?? ref
            let title = String(format: localized("branchPicker.compareWith"), name) + " · " + footerString("unavailable")
            result.append(Choice(title: title, baseline: baseline, unavailable: true))
        }
        return result
    }

    private func updateContext(snapshot: GitSnapshot?) {
        let branch = options?.source ?? localized("branchPicker.detached")
        let titleKey = baseline == .workingTree ? "workingCopy" : "currentVersion"
        source.stringValue = options == nil ? footerString("comparisonContext") : String(format: footerString(titleKey), branch)
        source.setAccessibilityLabel(source.stringValue)
        let visibleChoices = choices
        if visibleChoices != populatedChoices {
            populatedChoices = visibleChoices
            picker.removeAllItems()
            for choice in visibleChoices {
                if choice.separator {
                    picker.menu?.addItem(.separator())
                } else if let value = choice.baseline {
                    // Native popup insertion requires a unique title; use full ref
                    // for insertion and restore the localized display title.
                    let insertionTitle: String
                    switch value {
                    case .workingTree: insertionTitle = choice.title
                    case .branch(let ref): insertionTitle = ref
                    }
                    picker.addItem(withTitle: insertionTitle)
                    guard let item = picker.lastItem else { continue }
                    item.title = choice.title
                    item.representedObject = value
                    item.isEnabled = !choice.unavailable
                    if case let .branch(ref) = value { item.toolTip = ref }
                    item.indentationLevel = choice.indented ? 1 : 0
                } else {
                    let heading = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
                    heading.isEnabled = false
                    picker.menu?.addItem(heading)
                }
            }
        }
        if let item = picker.itemArray.first(where: { $0.representedObject as? GitComparisonBaseline == baseline }) {
            if picker.selectedItem !== item { picker.select(item) }
        } else {
            picker.selectItem(at: 0)
        }
        picker.isEnabled = options != nil
        var sourceDetail = options == nil ? footerString("comparisonContext") : String(format: localized(baseline == .workingTree ? "branchPicker.workingCopy" : "branchPicker.source"), branch)
        if let sourceRef = options?.source { sourceDetail += "\nrefs/heads/" + sourceRef }
        if let commit = snapshot?.currentCommit ?? options?.sourceCommit { sourceDetail += "\n" + commit }
        var baseDetail = picker.titleOfSelectedItem ?? status ?? localized("comparison.loading")
        if case let .branch(ref) = baseline { baseDetail += "\n" + ref }
        if let base = snapshot?.baseCommit {
            baseDetail += "\n" + (baseline == .workingTree ? base : String(format: localized("branchPicker.sharedCommit"), base))
        }
        if noCommits { baseDetail += "\n" + localized("branchPicker.noCommits") }
        if let status, picker.titleOfSelectedItem != status { baseDetail += "\n" + status }
        detailText = sourceDetail + "\n" + baseDetail
        source.toolTip = sourceDetail
        source.setAccessibilityHelp(sourceDetail)
        branchIcon.toolTip = sourceDetail
        picker.toolTip = detailText
        picker.setAccessibilityHelp(baseDetail + "\n" + sourceDetail)
    }

    /// The View menu or a compact-window action can offer the same selection
    /// even while the leading sidebar is collapsed.
    func makeBaselineMenu() -> NSMenu {
        _ = view
        let menu = NSMenu(title: localized("branchPicker.baseline"))
        menu.autoenablesItems = false
        let context = NSMenuItem(title: source.stringValue, action: nil, keyEquivalent: "")
        context.isEnabled = false
        context.toolTip = detailText
        menu.addItem(context)
        for choice in choices {
            if choice.separator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: choice.title, action: choice.baseline == nil ? nil : #selector(selectMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = choice.baseline != nil && !choice.unavailable
            item.representedObject = choice.baseline
            item.indentationLevel = choice.indented ? 1 : 0
            if case let .branch(ref)? = choice.baseline { item.toolTip = ref }
            if choice.baseline == baseline { item.state = .on; item.toolTip = detailText }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func selectMenuItem(_ item: NSMenuItem) {
        guard item.isEnabled, let baseline = item.representedObject as? GitComparisonBaseline else { return }
        onBaselineChange?(baseline)
    }

    @objc private func selectPopupItem() {
        guard let selected = picker.selectedItem else { return }
        selectMenuItem(selected)
    }
}
