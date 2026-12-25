import AppKit
import ReaderRendering

@MainActor
final class NotesTableView: NSTableView {
    var edit: (() -> Void)?
    var deleteSelection: (() -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?

    // On mouse-down AppKit can claim the hit for row selection. Trash acts
    // on the clicked note without switching the reader to that passage.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self else { return hit }
        let index = row(at: convert(point, from: superview))
        guard index >= 0,
            let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? SidebarSummaryCell,
            cell.deleteButton.isEnabled
        else { return hit }
        let button = cell.deleteButton
        let target = button.bounds.intersection(button.visibleRect)
        return target.contains(button.convert(point, from: superview)) ? button : hit
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        return menuForRow?(index)
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 76: if !event.isARepeat { edit?() }
        case 51, 117: if !event.isARepeat { deleteSelection?() }
        default: super.keyDown(with: event)
        }
    }
}

@MainActor
final class SidebarSummaryCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    var onLabelResize: (() -> Void)?
    let deleteButton = ReaderActionButton()

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        icon.symbolConfiguration = .init(textStyle: .caption1, scale: .small)
        imageView = icon
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        // Put the status icon with the status. The comment gets the full
        // width up to its trash button, even at the narrowest inspector size.
        let status = NSStackView(views: [icon, detail])
        status.spacing = 4
        status.alignment = .centerY
        let labels = NSStackView(views: [title, status])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        for label in [title, detail] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(labelResized),
                name: NSView.frameDidChangeNotification, object: label)
        }
        labels.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labels)
        textField = title
        // Keep the entire inline control as the row's hit target. The
        // destructive confirmation carries the prominent warning color.
        deleteButton.isBordered = false
        deleteButton.hasDestructiveAction = true
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        deleteButton.imagePosition = .imageOnly
        deleteButton.contentTintColor = .secondaryLabelColor
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(deleteButton)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 12),
            icon.heightAnchor.constraint(equalToConstant: 12),
            title.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor),
            labels.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            labels.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            deleteButton.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            deleteButton.heightAnchor.constraint(equalTo: deleteButton.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    @objc private func labelResized() { onLabelResize?() }

    func showsEntireComment(_ comment: String) -> Bool {
        !comment.isEmpty && title.stringValue == comment
            && [title, detail].allSatisfy { $0.intrinsicContentSize.width <= $0.bounds.width }
    }

    func configure(title: String, detail: String, symbol: String, help: String, warning: String?) {
        imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imageView?.contentTintColor = warning == nil ? .secondaryLabelColor : .systemOrange
        self.title.stringValue = title
        self.detail.stringValue = warning ?? detail
        toolTip = help
        setAccessibilityLabel(title + ", " + detail)
        setAccessibilityHelp(help)
    }
}
