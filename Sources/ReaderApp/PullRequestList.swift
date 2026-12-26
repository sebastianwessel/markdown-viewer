import AppKit
import ReaderRendering

/// Search is local. A pasted PR reference always goes through repository
/// validation, even if its text also appears in a title.
enum PullRequestQuery {
    case reference(PullRequestTarget)
    case results([GitHubReviewClient.Pull])

    init(_ text: String, repository: String, pulls: [GitHubReviewClient.Pull]) throws {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            self = .results(pulls)
        } else if query.contains("#") || query.contains("://") || query.hasPrefix("pull/") || query.hasPrefix("/pull/")
            || query.allSatisfy(\.isNumber)
        {
            self = .reference(try PullRequestTarget(input: query, repository: repository))
        } else {
            let words = query.split(whereSeparator: \.isWhitespace)
            self = .results(
                pulls.filter { pull in
                    let description = [pull.title, pull.metadata].joined(separator: " ")
                    return words.allSatisfy { description.localizedStandardContains(String($0)) }
                })
        }
    }
}

extension GitHubReviewClient.Pull {
    fileprivate var metadata: String {
        ["#\(number)", user.map { "@\($0.login)" }, "\(head.ref) → \(base.ref)"]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }
}

/// Keep selection independent from the search text. Filtering never changes
/// the repository, starts a checkout or requests comments.
@MainActor
final class PullRequestList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = ReviewScrollView(frame: .zero)
    let table = NSTableView(frame: .zero)
    var onSelection: ((GitHubReviewClient.Pull?) -> Void)?
    var onOpen: (() -> Void)?
    private var rows = [GitHubReviewClient.Pull]()
    private var updating = false

    override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("pull"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.autoresizingMask = [.width]
        table.rowHeight = 62
        table.setAccessibilityLabel(pullRequestString("matches"))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(open)
        scroll.documentView = table
        scroll.isHidden = true
    }

    func height(for count: Int) -> CGFloat {
        CGFloat(count) * (table.rowHeight + table.intercellSpacing.height)
    }

    func display(_ pulls: [GitHubReviewClient.Pull], selected: Int?) {
        updating = true
        defer { updating = false }
        if pulls != rows {
            rows = pulls
            table.reloadData()
        }
        if let index = rows.firstIndex(where: { $0.number == selected }) {
            if table.selectedRow != index {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
    }

    func moveSelection(by step: Int) -> Bool {
        guard !scroll.isHidden, table.isEnabled, !rows.isEmpty else { return false }
        let start = step > 0 ? 0 : rows.count - 1
        let index = table.selectedRow < 0 ? start : min(rows.count - 1, max(0, table.selectedRow + step))
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        return true
    }

    @objc private func open() {
        guard table.isEnabled, rows.indices.contains(table.clickedRow), table.clickedRow == table.selectedRow else {
            return
        }
        onOpen?()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        table.enumerateAvailableRowViews { row, _ in
            (row.view(atColumn: 0) as? PullRequestCell)?.showCheckmark(row.isSelected)
        }
        guard !updating, table.isEnabled else { return }
        onSelection?(rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, rows.indices.contains(row) else { return nil }
        let cell =
            tableView.makeView(withIdentifier: column.identifier, owner: self) as? PullRequestCell
            ?? PullRequestCell(frame: .zero)
        cell.identifier = column.identifier
        cell.display(rows[row])
        cell.showCheckmark(tableView.isRowSelected(row))
        return cell
    }
}

private final class PullRequestCell: NSTableCellView {
    private let checkmark = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let metadata = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = ReviewSheetLayout.headingFont
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        metadata.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        metadata.textColor = .secondaryLabelColor
        metadata.lineBreakMode = .byTruncatingMiddle
        let stack = NSStackView(views: [title, metadata])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        checkmark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        checkmark.symbolConfiguration = .init(textStyle: .body, scale: .large)
        checkmark.contentTintColor = .controlAccentColor
        checkmark.setContentHuggingPriority(.required, for: .horizontal)
        checkmark.setContentCompressionResistancePriority(.required, for: .horizontal)
        checkmark.setAccessibilityElement(false)
        checkmark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(checkmark)
        for label in [title, metadata] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ReaderChrome.gap),
            stack.trailingAnchor.constraint(equalTo: checkmark.leadingAnchor, constant: -ReaderChrome.gap),
            checkmark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ReaderChrome.gap),
            checkmark.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            checkmark.contentTintColor =
                backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .controlAccentColor
            title.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
            metadata.textColor =
                backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        }
    }

    func showCheckmark(_ selected: Bool) {
        checkmark.isHidden = !selected
    }

    func display(_ pull: GitHubReviewClient.Pull) {
        title.stringValue = pull.title
        metadata.stringValue = pull.metadata
        toolTip = pull.title + "\n" + pull.metadata
    }
}
