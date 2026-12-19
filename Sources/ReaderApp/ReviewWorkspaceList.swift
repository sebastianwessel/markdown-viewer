import AppKit
import ReaderRendering

func workspaceString(_ key: String, _ arguments: CVarArg...) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    let format = bundle.localizedString(forKey: key, value: nil, table: "ReviewWorkspace")
    return arguments.isEmpty ? format : String(format: format, arguments: arguments)
}

/// Only eligible requests enter the sheet, including its Select All and integration actions.
struct ReviewSelection {
    let root: URL
    private(set) var drafts: [ReviewDraft]
    private(set) var included: IndexSet
    private var resolved: [UUID: ReviewDraft] = [:]
    var instructions: String?

    init(root: URL, drafts: [ReviewDraft]) {
        self.root = root
        self.drafts = drafts.filter { ReviewDraft.shareable($0.note) }
        included = IndexSet(integersIn: self.drafts.indices)
    }

    var selected: [ReviewDraft] { included.map { drafts[$0] } }
    var markdown: String {
        guard !included.isEmpty else { return "" }
        return ReviewDraft.markdown(selected, root: root) + (instructions.map { "\n\n" + $0 } ?? "")
    }

    mutating func toggle(_ index: Int) {
        guard drafts.indices.contains(index) else { return }
        if included.contains(index) { included.remove(index) } else { included.insert(index) }
    }

    /// A pending GitHub review may omit requests that did not match a line.
    /// Leave those checked, and keep the local notes open for verification.
    mutating func excludeDelivered(_ sent: [ReviewDraft]) {
        let ids = Set(sent.map(\.id))
        for index in drafts.indices where ids.contains(drafts[index].id) { included.remove(index) }
    }

    mutating func toggleAll() {
        included = included.count == drafts.count ? [] : IndexSet(integersIn: drafts.indices)
    }

    mutating func removeStaleRequests() {
        let groups = Dictionary(grouping: drafts.indices) { drafts[$0].url }
        var stale = IndexSet()
        for (url, indices) in groups {
            let notes = (try? ReviewStore(document: url).load()) ?? []
            for index in indices where !notes.contains(drafts[index].note) { stale.insert(index) }
        }
        for index in stale.reversed() { remove(index) }
    }

    private mutating func remove(_ index: Int) {
        drafts.remove(at: index)
        included.remove(index)
        included.shift(startingAt: index + 1, by: -1)
    }

    mutating func setResolved(_ value: Bool, for item: ReviewItem, allowNew: Bool) {
        if !value {
            guard !drafts.contains(where: { $0.id == item.note.id }) else { return }
            if let draft = resolved.removeValue(forKey: item.note.id) {
                drafts.append(draft)
            } else {
                // A waiting CLI review has a fixed file scope. Reopening an
                // unrelated request in history must never broaden that scope.
                let url = root.appendingPathComponent(item.path)
                guard allowNew, let notes = try? ReviewStore(document: url).load(),
                    notes.contains(item.note), ReviewDraft.shareable(item.note)
                else { return }
                drafts.append(ReviewDraft(url: url, note: item.note, source: nil))
            }
            included.insert(drafts.count - 1)
            return
        }
        guard let index = drafts.firstIndex(where: { $0.note.id == item.note.id && $0.path(in: root) == item.path })
        else { return }
        resolved[item.note.id] = drafts[index]
        remove(index)
    }
}

@MainActor
final class ReviewWorkspaceList: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case group(String)
        case request(Int, UUID, String, String, Bool?)

        var index: Int? {
            if case .request(let index, _, _, _, _) = self { return index }
            return nil
        }

        var id: UUID? {
            if case .request(_, let id, _, _, _) = self { return id }
            return nil
        }
    }

    private var rows: [Row] = []
    private var updating = false
    var onToggle: ((Int) -> Void)?
    var onSelect: ((Int) -> Void)?

    init() {
        super.init(frame: .zero)
        addTableColumn(NSTableColumn(identifier: .init("review")))
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        headerView = nil
        style = .inset
        backgroundColor = .clear
        delegate = self
        dataSource = self
    }

    required init?(coder: NSCoder) { nil }

    func display(_ selection: ReviewSelection) {
        let groups = Dictionary(grouping: selection.drafts.indices) { selection.drafts[$0].path(in: selection.root) }
        var entries: [Row] = []
        for path in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            entries.append(.group(path))
            for index in groups[path] ?? [] {
                let note = selection.drafts[index].note
                let context = note.source?.heading ?? note.anchor.quote
                let detail = [note.intent.reviewTitle, context].filter { !$0.isEmpty }.joined(separator: " · ")
                entries.append(.request(index, note.id, note.comment, detail, selection.included.contains(index)))
            }
        }
        let id = rows.indices.contains(selectedRow) ? rows[selectedRow].id : nil
        let selected = selection.drafts.firstIndex { $0.id == id }
        update(entries, selected: selected)
        setAccessibilityLabel(workspaceString("Include in review"))
    }

    func display(_ evidence: [ReviewEvidence], decisions: [UUID: ReviewDecision], selected: Int?) {
        var entries: [Row] = []
        for other in [false, true] {
            let indices = evidence.indices.filter { (evidence[$0].item == nil) == other }
            guard !indices.isEmpty else { continue }
            entries.append(.group(workspaceString(other ? "Other changes" : "Requests")))
            for index in indices {
                let change = evidence[index]
                let title = change.item?.note.comment ?? change.path
                let decision = decisions[change.id] ?? .pending
                entries.append(.request(index, change.id, title, change.label(for: decision), nil))
            }
        }
        update(entries, selected: selected)
        setAccessibilityLabel(workspaceString("Check Changes"))
    }

    private func update(_ entries: [Row], selected: Int?) {
        updating = true
        defer { updating = false }
        rows = entries
        reloadData()
        if let selected, let row = rows.firstIndex(where: { $0.index == selected }) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            scrollRowToVisible(row)
        } else {
            deselectAll(nil)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].index != nil }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].index == nil ? 29 : 46 }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, rows.indices.contains(selectedRow), let index = rows[selectedRow].index else { return }
        onSelect?(index)
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.charactersIgnoringModifiers == " ", rows.indices.contains(selectedRow),
            case .request(let index, _, _, _, let checked) = rows[selectedRow], checked != nil
        {
            onToggle?(index)
        } else {
            super.keyDown(with: event)
        }
    }

    @objc private func toggle(_ button: NSButton) {
        let row = row(for: button)
        guard isEnabled, rows.indices.contains(row),
            case .request(let index, let id, _, _, .some) = rows[row],
            button.identifier?.rawValue == id.uuidString
        else { return }
        onToggle?(index)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: size, weight: weight)
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return field
        }
        let stack = NSStackView()
        stack.spacing = 6
        switch rows[row] {
        case .group(let path):
            let field = label(path, size: 12, weight: .semibold)
            field.lineBreakMode = .byTruncatingMiddle
            field.textColor = .secondaryLabelColor
            stack.addArrangedSubview(field)
            cell.toolTip = path
            cell.textField = field
        case .request(_, let id, let title, let detail, let checked):
            if let checked {
                let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
                button.setAccessibilityLabel(title)
                button.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
                button.state = checked ? .on : .off
                stack.addArrangedSubview(button)
            }
            let primary = label(title, size: 13, weight: .medium)
            let secondary = label(detail, size: 12)
            secondary.textColor = .secondaryLabelColor
            let lines = NSStackView(views: [primary, secondary])
            lines.orientation = .vertical
            lines.alignment = .leading
            lines.spacing = 2
            stack.addArrangedSubview(lines)
            cell.textField = primary
            cell.toolTip = title + "\n" + detail
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
