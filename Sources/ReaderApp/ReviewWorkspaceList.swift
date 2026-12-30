import AppKit
import ReaderRendering

func workspaceString(_ key: String, _ arguments: CVarArg...) -> String {
    let format = localized(key, table: "ReviewWorkspace")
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
    var markdown: String { markdownPreview.text }
    var markdownPreview: (text: String, ranges: [UUID: NSRange]) {
        var preview = ReviewDraft.markdownPreview(selected, root: root)
        if !included.isEmpty, let instructions { preview.text += "\n\n" + instructions }
        return preview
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
        let stale = ReviewDraft.staleIDs(in: drafts)
        for index in drafts.indices.reversed() where stale.contains(drafts[index].id) { remove(index) }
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
    fileprivate enum Row: Equatable {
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

        var identifier: NSUserInterfaceItemIdentifier {
            switch self {
            case .group: .init("group")
            case .request(_, _, _, _, nil): .init("change")
            case .request: .init("request")
            }
        }
    }

    private var rows: [Row] = []
    private var updating = false
    var onToggle: ((Int) -> Void)?
    var onSelect: ((Int) -> Void)?
    var selectedRequest: Int? { rows.indices.contains(selectedRow) ? rows[selectedRow].index : nil }

    init() {
        super.init(frame: .zero)
        addTableColumn(NSTableColumn(identifier: .init("review")))
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        headerView = nil
        usesAutomaticRowHeights = true
        style = .inset
        backgroundColor = .clear
        delegate = self
        dataSource = self
    }

    required init?(coder: NSCoder) { nil }

    func display(_ selection: ReviewSelection) {
        var entries: [Row] = []
        for (path, indices) in ReviewDiscussion.sections(selection.drafts, root: selection.root) {
            entries.append(.group(path ?? workspaceString("Linked requests")))
            for index in indices {
                let note = selection.drafts[index].note
                let file = path == nil ? selection.drafts[index].path(in: selection.root) : nil
                let detail = [file, note.intent.reviewTitle, note.source?.heading].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: " · ")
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
        let previous = rows
        rows = entries
        let sameLayout = previous.map(\.identifier) == entries.map(\.identifier)
        if sameLayout {
            // Update rows in place so a checkbox keeps keyboard focus when it is toggled.
            let changed = IndexSet(entries.indices.filter { previous[$0] != entries[$0] })
            for row in changed {
                (view(atColumn: 0, row: row, makeIfNecessary: false) as? ReviewWorkspaceCell)?.display(entries[row])
            }
            if !changed.isEmpty { noteHeightOfRows(withIndexesChanged: changed) }
        } else {
            reloadData()
        }
        if let selected, let row = rows.firstIndex(where: { $0.index == selected }) {
            guard !sameLayout || row != selectedRow else { return }
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            scrollRowToVisible(row)
        } else {
            deselectAll(nil)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].index != nil }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, let index = selectedRequest else { return }
        onSelect?(index)
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.charactersIgnoringModifiers == " ",
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
            rows.indices.contains(selectedRow),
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
        let entry = rows[row]
        let cell =
            tableView.makeView(withIdentifier: entry.identifier, owner: self) as? ReviewWorkspaceCell
            ?? ReviewWorkspaceCell(entry, target: self, action: #selector(toggle(_:)))
        cell.display(entry)
        return cell
    }
}

private final class ReviewWorkspaceCell: NSTableCellView {
    private let primary = NSTextField(labelWithString: "")
    private let secondary = NSTextField(labelWithString: "")
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    init(_ row: ReviewWorkspaceList.Row, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        identifier = row.identifier
        textField = primary
        let stack = NSStackView()
        stack.spacing = ReaderChrome.gap
        stack.distribution = .fill
        for field in [primary, secondary] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        secondary.textColor = .secondaryLabelColor
        secondary.font = .systemFont(ofSize: 12)
        switch row {
        case .group:
            primary.font = .systemFont(ofSize: 12, weight: .semibold)
            primary.lineBreakMode = .byTruncatingMiddle
            primary.textColor = .secondaryLabelColor
            stack.addArrangedSubview(primary)
        case .request(_, _, _, _, let checked):
            if checked != nil {
                checkbox.target = target
                checkbox.action = action
                checkbox.setContentHuggingPriority(.required, for: .horizontal)
                stack.addArrangedSubview(checkbox)
            }
            primary.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            let lines = NSStackView(views: [primary, secondary])
            lines.orientation = .vertical
            lines.alignment = .leading
            lines.spacing = 2
            for field in [primary, secondary] {
                field.usesSingleLineMode = false
                field.cell?.wraps = true
                field.lineBreakMode = .byWordWrapping
                field.cell?.truncatesLastVisibleLine = true
                field.maximumNumberOfLines = 2
                field.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(lines)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func display(_ row: ReviewWorkspaceList.Row) {
        switch row {
        case .group(let path):
            primary.stringValue = path
            toolTip = path
        case .request(_, let id, let title, let detail, let checked):
            checkbox.setAccessibilityLabel(title)
            checkbox.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
            checkbox.state = checked == true ? .on : .off
            primary.stringValue = title
            secondary.stringValue = detail
            toolTip = title + "\n" + detail
            setAccessibilityLabel(title + " · " + detail)
        }
    }
}
