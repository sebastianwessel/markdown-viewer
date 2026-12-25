import AppKit
import ReaderRendering

extension NSProgressIndicator {
    static func smallSpinner() -> NSProgressIndicator {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        return spinner
    }

    func indicate(_ activity: String?) {
        isHidden = activity == nil
        setAccessibilityLabel(activity)
        if activity == nil { stopAnimation(nil) } else { startAnimation(nil) }
    }
}

extension NSAlert {
    /// Keep Escape available and never let Return discard a draft or delete a review.
    static func reviewConfirmation(
        _ title: String, detail: String, action: String, cancel: String = reviewString("Cancel")
    ) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: cancel)
        alert.addButton(withTitle: action).hasDestructiveAction = true
        alert.layout()
        alert.window.defaultButtonCell = nil
        alert.buttons[0].keyEquivalent = "\u{1b}"
        alert.buttons[1].keyEquivalent = ""
        return alert
    }
}

extension NSTextView {
    func allowsFindAction(_ item: NSMenuItem) -> Bool {
        switch NSTextFinder.Action(rawValue: item.tag) {
        case .showReplaceInterface: return isEditable
        case .setSearchString: return selectedRange().length > 0
        case .showFindInterface, .nextMatch, .previousMatch: return true
        default: return false
        }
    }
}

/// AppKit can clear a Return key equivalent when a preview text view gets
/// focus. Handle the deliberate shortcut without making Return a default.
@MainActor
final class ReviewSubmissionButton: NSButton {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers == "\r",
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        else { return super.performKeyEquivalent(with: event) }
        guard !event.isARepeat, isEnabled, !isHiddenOrHasHiddenAncestor, window?.sheetParent != nil else {
            return false
        }
        performClick(nil)
        return true
    }
}

/// Keep sheet actions at the trailing edge. The native panel supplies its own
/// material and default-button treatment. Public actions keep their own keys.
@MainActor
enum ReviewSheetLayout {
    static let insets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)

    static func install(_ stack: NSStackView, in panel: NSPanel) {
        let root = NSView(frame: panel.contentLayoutRect)
        panel.contentView = root
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = ReaderChrome.inset
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: insets.top),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: insets.left),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -insets.right),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -insets.bottom),
        ])
    }

    static func footer(
        leading: [NSView], progress: NSProgressIndicator? = nil, cancel: NSButton, primary: NSButton
    ) -> NSStackView {
        let row = NSStackView(views: leading + [NSView()])
        row.spacing = ReaderChrome.gap
        row.alignment = .centerY
        if let progress { row.addArrangedSubview(progress) }
        for button in [cancel, primary] {
            button.controlSize = .regular
            button.bezelStyle = .push
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addArrangedSubview(button)
        }
        return row
    }

    static func symbol(_ button: NSButton, title: String, image: String, destructive: Bool = false) {
        ReaderChrome.configureAction(button, title: title, symbol: image)
        if destructive {
            button.hasDestructiveAction = true
            button.contentTintColor = .systemRed
        }
        for dimension in [button.widthAnchor, button.heightAnchor] {
            dimension.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
        }
    }

    static var headingFont: NSFont { .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold) }
    static var pathFont: NSFont { .monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular) }
}

/// A visible edge separates editable text from a sheet even when both share
/// the same background. Keep the system's scrollers and contrast colors.
@MainActor
final class ReviewScrollView: NSScrollView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        updateBorder()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}
