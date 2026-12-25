import AppKit
import ReaderRendering

@MainActor
final class NotesTableView: NSTableView {
    var edit: (() -> Void)?
    var deleteSelection: (() -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?

    override func setFrameSize(_ newSize: NSSize) {
        let resized = frame.width != newSize.width
        super.setFrameSize(newSize)
        // The source list may receive its final clip width after AppKit has
        // sized its only column. Keep the row target aligned with that width.
        if resized, newSize.width > 0, numberOfColumns > 0 { sizeLastColumnToFit() }
    }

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

/// The text of a short warning takes precedence over its decorative symbol
/// when a permanent scrollbar leaves room for just the text.
@MainActor
private final class NoteStatus: NSView {
    let icon = NSImageView()
    let label = NSTextField(labelWithString: "")
    var warning = false
    private let symbolSize: CGFloat = 12

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.setAccessibilityElement(false)
        icon.symbolConfiguration = .init(textStyle: .caption1, scale: .small)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .secondaryLabelColor
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(symbolSize, label.intrinsicContentSize.height))
    }

    override func layout() {
        super.layout()
        let leading = symbolSize + 4
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        icon.isHidden = warning && label.intrinsicContentSize.width + leading > bounds.width
        let offset = icon.isHidden ? 0 : leading
        icon.frame = NSRect(
            x: rtl ? bounds.width - symbolSize : 0, y: (bounds.height - symbolSize) / 2,
            width: symbolSize, height: symbolSize)
        label.frame = NSRect(
            x: rtl ? 0 : offset, y: 0, width: max(0, bounds.width - offset), height: bounds.height)
    }
}

@MainActor
final class SidebarSummaryCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let status = NoteStatus(frame: .zero)
    private var detail: NSTextField { status.label }
    var onLabelResize: (() -> Void)?
    let deleteButton = ReaderActionButton()

    init() {
        super.init(frame: .zero)
        imageView = status.icon
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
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
            title.widthAnchor.constraint(equalTo: labels.widthAnchor),
            status.widthAnchor.constraint(equalTo: labels.widthAnchor),
            labels.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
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
        status.warning = warning != nil
        status.needsLayout = true
        toolTip = help
        // The narrow warning replaces the visual subtitle only. Preserve
        // the revision and the reason a passage cannot be opened.
        setAccessibilityLabel(title + ", " + detail)
        setAccessibilityHelp(help)
    }
}
