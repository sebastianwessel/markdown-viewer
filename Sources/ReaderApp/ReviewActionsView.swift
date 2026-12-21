import AppKit
import ReaderRendering

/// The bottom of Notes is the one place to hand off a review or revisit it.
/// A pending agent request is scoped to its original file, even after navigation.
@MainActor
final class ReviewActionsView: NSView {
    var onPrepare: (() -> Void)?
    var onHistory: (() -> Void)?
    var onCancel: (() -> Void)?
    var onNoChanges: (() -> Void)?
    private let title = NSTextField(labelWithString: "")
    private let prepare = NSButton()
    private let history = NSButton()
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private let row = NSStackView()
    private var agentFile: String?
    private var changed = false
    private var hasHistory = false
    private var branch = false
    private var checking: Bool { changed && agentFile == nil && !branch }
    var primaryTitle: String { prepare.title }

    func setBranch(_ active: Bool) {
        guard active != branch else { return }
        branch = active
        update()
    }

    func performPrimary() { begin() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let separator = NSBox()
        separator.boxType = .separator
        title.font = .preferredFont(forTextStyle: .caption1)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        prepare.target = self
        prepare.action = #selector(begin)
        prepare.bezelStyle = .push
        prepare.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        prepare.cell?.lineBreakMode = .byTruncatingTail
        history.target = self
        history.action = #selector(check)
        history.bezelStyle = .accessoryBarAction
        history.showsBorderOnlyWhileMouseInside = true
        history.imagePosition = .imageOnly
        more.isBordered = false
        more.addItem(withTitle: "")
        more.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        more.setAccessibilityLabel(sidebarString("Review request options"))
        for (key, action) in [
            ("Return without requests", #selector(finish)), ("Cancel request", #selector(cancelRequest)),
        ] {
            more.menu?.addItem(withTitle: sidebarString(key), action: action, keyEquivalent: "").target = self
        }
        row.spacing = ReaderChrome.gap
        for button in [prepare, history, more] { row.addArrangedSubview(button) }
        for element in [separator, title, row] as [NSView] {
            element.translatesAutoresizingMaskIntoConstraints = false
            addSubview(element)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ReaderChrome.inset),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ReaderChrome.inset),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ReaderChrome.inset),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -ReaderChrome.inset),
            history.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            more.widthAnchor.constraint(equalToConstant: 34),
        ])
        update()
    }

    required init?(coder: NSCoder) { nil }

    func setAgent(_ file: String?) {
        agentFile = file
        update()
    }

    func setChanged(_ value: Bool, historyAvailable: Bool) {
        hasHistory = historyAvailable
        changed = value
        update()
    }

    private func update() {
        title.stringValue =
            agentFile.map { sidebarString("Agent waiting") + " · " + $0 }
            ?? (branch
                ? summaryString("branch") : sidebarString(checking ? "Files changed since handoff" : "Folder review"))
        title.toolTip = title.stringValue
        title.textColor = checking || agentFile != nil ? .controlAccentColor : .secondaryLabelColor
        prepare.title =
            agentFile != nil
            ? sidebarString("Preview feedback…")
            : reviewString(checking ? "Check Changes…" : "Prepare Review…")
        prepare.toolTip = agentFile == nil ? reviewString(checking ? "historyHelp" : "prepareHelp") : prepare.title
        history.isHidden = agentFile != nil || !hasHistory
        more.isHidden = agentFile == nil
        let alternate = reviewString(checking ? "Prepare Review…" : "Check Changes…")
        history.toolTip = reviewString(checking ? "prepareHelp" : "historyHelp")
        history.setAccessibilityLabel(alternate)
        history.image = NSImage(
            systemSymbolName: checking ? "square.and.pencil" : "clock.arrow.circlepath",
            accessibilityDescription: alternate)
    }

    @objc private func begin() { if checking { onHistory?() } else { onPrepare?() } }
    @objc private func check() { if checking { onPrepare?() } else { onHistory?() } }
    @objc private func finish() { onNoChanges?() }
    @objc private func cancelRequest() { onCancel?() }
}
