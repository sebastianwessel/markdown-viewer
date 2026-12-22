import AppKit
import ReaderRendering

func guidanceString(_ key: String) -> String {
    localized(key, table: "CommentGuidance")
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

extension ReaderWindow {
    func makeCommentMenu() -> NSMenu {
        let menu = NSMenu(title: guidanceString("Commenting Mode"))
        let choices: [ReviewIntent?] = [nil] + ReviewIntent.allCases
        for (index, intent) in choices.enumerated() {
            if index == 1 { menu.addItem(.separator()) }
            let title = intent?.modeTitle ?? guidanceString("Off")
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = intent == activeCommentIntent ? .on : .off
            item.image = NSImage(systemSymbolName: intent?.modeSymbol ?? "cursorarrow", accessibilityDescription: nil)
            item.toolTip = intent?.coaching
        }
        return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
        let intents: [ReviewIntent?] = [nil] + ReviewIntent.allCases
        guard intents.indices.contains(sender.tag) else { return }
        chooseCommentMode(intents[sender.tag])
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
        hint.font = .preferredFont(forTextStyle: .callout)
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        finish.title = sidebarString("Done")
        finish.target = self
        finish.action = #selector(stop)
        finish.toolTip = guidanceString("Return to reading")
        next.target = self
        next.action = #selector(proceed)
        for button in [finish, next] {
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
        }
        let row = NSStackView(views: [symbol, hint, NSView(), next, finish])
        row.spacing = ReaderChrome.gap
        row.alignment = .centerY
        let host = NSView()
        let bar = ReaderChrome.glass(around: host)
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        host.addSubview(row)
        height = heightAnchor.constraint(equalToConstant: 0)
        let trailing = row.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -ReaderChrome.gap)
        trailing.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ReaderChrome.inset),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ReaderChrome.inset),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 36),
            row.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: ReaderChrome.inset),
            trailing, row.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            symbol.widthAnchor.constraint(equalToConstant: 16),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func update(_ intent: ReviewIntent?, message: String? = nil, action: String? = nil) {
        let content = Presentation(intent: intent, message: message, action: action)
        guard presentation != content else { return }
        presentation = content
        let visible = intent != nil || message != nil
        height.constant = visible ? 44 : 0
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
