import AppKit
import ReaderRendering

func guidanceString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "CommentGuidance")
}

extension ReviewIntent {
    var modeTitle: String {
        switch self {
        case .note: guidanceString("Take Private Notes")
        case .question: guidanceString("Ask Questions")
        case .change: guidanceString("Request Changes")
        case .preserve: guidanceString("Mark What to Keep")
        }
    }

    var modeSymbol: String {
        switch self {
        case .note: "lock"
        case .question: "questionmark.bubble"
        case .change: "pencil.line"
        case .preserve: "shield"
        }
    }

    var example: String {
        switch self {
        case .note: guidanceString("Only you can see these notes. They stay out of reviews.")
        case .question: guidanceString("“Which macOS versions are supported?”")
        case .change: guidanceString("“Add the minimum macOS version here.”")
        case .preserve: guidanceString("“Keep this example for readers using the older version.”")
        }
    }

    var coaching: String {
        switch self {
        case .note: guidanceString("Select text to write a private note.")
        case .question: guidanceString("Select text to ask a question.")
        case .change: guidanceString("Select text to request a change.")
        case .preserve: guidanceString("Select text to explain what to keep.")
        }
    }
}

/// One picker per window. The short label in the toolbar describes the
/// current state, while the menu choices describe what selecting text will do.
@MainActor
final class CommentModePicker: NSObject, NSMenuDelegate {
    private final class ModeButton: NSPopUpButton {
        override var intrinsicContentSize: NSSize {
            var size = super.intrinsicContentSize
            if item(at: 0)?.title.isEmpty == true {
                size.width = 52
                return size
            }
            // AppKit reserves space for the leading symbol, chevron and toolbar bezel.
            // Ignore the longer, verb-based titles of the pull-down menu items.
            size.width =
                ceil(
                    (item(at: 0)?.title as NSString? ?? "").size(withAttributes: [
                        .font: font ?? NSFont.systemFont(ofSize: 13)
                    ]).width) + 72
            return size
        }
    }
    private let picker = ModeButton(frame: .zero, pullsDown: true)
    private var mode: ReviewIntent?
    private var compact = false
    private weak var toolbarItem: NSToolbarItem?
    var onChoose: ((ReviewIntent?) -> Void)?
    var addActions: ((NSMenu) -> Void)?

    func makeItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.autovalidates = false
        item.isNavigational = true
        item.label = guidanceString("Commenting Mode")
        item.paletteLabel = item.label
        picker.setAccessibilityLabel(item.label)
        picker.bezelStyle = .toolbar
        picker.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        picker.removeAllItems()
        picker.addItem(withTitle: "")
        picker.menu?.delegate = self
        item.view = picker
        item.visibilityPriority = .high
        toolbarItem = item
        refresh(mode: mode, enabled: picker.isEnabled, compact: compact)
        return item
    }

    func refresh(mode: ReviewIntent?, enabled: Bool, compact: Bool = false) {
        let changed = self.mode != mode || picker.isEnabled != enabled || self.compact != compact
        self.compact = compact
        self.mode = mode
        picker.isEnabled = enabled
        guard let toolbarItem, changed || picker.item(at: 0)?.image == nil else { return }
        toolbarItem.isEnabled = enabled
        let label = mode?.reviewTitle ?? guidanceString("Reading")
        let tip = mode?.coaching ?? guidanceString("Choose how to comment as you read.")
        toolbarItem.toolTip = compact ? "\(label) — \(tip)" : tip
        picker.toolTip = toolbarItem.toolTip
        picker.item(at: 0)?.title = compact ? "" : label
        picker.item(at: 0)?.image = NSImage(systemSymbolName: mode?.modeSymbol ?? "book", accessibilityDescription: nil)
        picker.setAccessibilityValue(label)
        picker.invalidateIntrinsicContentSize()
        picker.setFrameSize(picker.intrinsicContentSize)
        let overflow = NSMenuItem(title: toolbarItem.label, action: nil, keyEquivalent: "")
        overflow.submenu = makeMenu()
        toolbarItem.menuFormRepresentation = overflow
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === picker.menu else { return }
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        fill(menu)
        addActions?(menu)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: guidanceString("Commenting Mode"))
        fill(menu)
        return menu
    }

    private func fill(_ menu: NSMenu) {
        let choices: [ReviewIntent?] = [nil] + ReviewIntent.allCases
        for (index, intent) in choices.enumerated() {
            if index == 1 { menu.addItem(.separator()) }
            let title = intent?.modeTitle ?? guidanceString("Reading")
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = intent == mode ? .on : .off
            item.image = NSImage(systemSymbolName: intent?.modeSymbol ?? "book", accessibilityDescription: nil)
            item.toolTip = intent?.coaching
        }
    }

    @objc private func choose(_ sender: NSMenuItem) {
        let intents: [ReviewIntent?] = [nil] + ReviewIntent.allCases
        guard intents.indices.contains(sender.tag) else { return }
        onChoose?(intents[sender.tag])
    }
}

/// The reader keeps its full height until someone explicitly starts commenting.
@MainActor
final class CommentGuidance: NSView {
    private let hint = NSTextField(labelWithString: "")
    private let finish = NSButton()
    private let next = NSButton()
    private let symbol = NSImageView()
    private var height: NSLayoutConstraint!
    private var compact = false
    private struct Presentation: Equatable {
        let intent: ReviewIntent?
        let message: String?
        let action: String?
    }
    private var presentation = Presentation(intent: nil, message: nil, action: nil)
    var onFinish: (() -> Void)?
    var onNext: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        symbol.contentTintColor = .controlAccentColor
        hint.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        finish.title = sidebarString("Done")
        finish.target = self
        finish.action = #selector(stop)
        finish.toolTip = guidanceString("Return to reading")
        next.target = self
        next.action = #selector(proceed)
        for action in [finish, next] {
            action.controlSize = .small
            action.bezelStyle = .rounded
        }
        let row = NSStackView(views: [symbol, hint, next, finish])
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        height = heightAnchor.constraint(equalToConstant: 0)
        let trailing = row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        trailing.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            trailing, row.centerYAnchor.constraint(equalTo: centerYAnchor),
            symbol.widthAnchor.constraint(equalToConstant: 16),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.07).setFill()
        dirtyRect.fill()
    }

    func update(_ intent: ReviewIntent?, message: String? = nil, action: String? = nil) {
        let content = Presentation(intent: intent, message: message, action: action)
        guard presentation != content else { return }
        presentation = content
        let visible = intent != nil || message != nil
        height.constant = visible ? 36 : 0
        isHidden = !visible
        guard visible else { return }
        finish.isHidden = intent == nil
        symbol.image = NSImage(
            systemSymbolName: intent?.modeSymbol ?? "bubble.left", accessibilityDescription: intent?.modeTitle)
        hint.stringValue = message ?? intent?.coaching ?? ""
        hint.toolTip = hint.stringValue
        next.isHidden = action == nil
        next.title = action ?? ""
        next.toolTip = action
        next.setAccessibilityLabel(action)
        next.image = NSImage(systemSymbolName: "list.bullet.clipboard", accessibilityDescription: action)
        next.imagePosition = compact ? .imageOnly : .noImage
    }

    override func layout() {
        super.layout()
        if compact != (bounds.width < 495) {
            compact = bounds.width < 495
            next.imagePosition = compact ? .imageOnly : .noImage
        }
    }

    @objc private func stop() { onFinish?() }
    @objc private func proceed() { onNext?() }
}
