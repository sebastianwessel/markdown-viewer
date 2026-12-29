import AppKit
import ReaderRendering
import SwiftUI

extension NSProgressIndicator {
    static func smallSpinner() -> NSProgressIndicator { spinner(size: .small) }

    static func spinner(size: NSControl.ControlSize) -> NSProgressIndicator {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = size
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

/// Keep the operation, progress and outcome together without shifting the
/// buttons when a check starts. The text also conveys the result without color.
@MainActor
final class ReviewStatusLine: NSStackView {
    enum Outcome { case attention, confirmed }

    private let icon = NSImageView()
    private let progress = NSProgressIndicator.smallSpinner()
    private let label = NSTextField(wrappingLabelWithString: "")

    init(width: CGFloat, outcomeIdentifier: String) {
        super.init(frame: .zero)
        alignment = .centerY
        spacing = ReaderChrome.gap
        icon.identifier = .init(outcomeIdentifier)
        icon.setAccessibilityElement(false)
        icon.isHidden = true
        for accessory in [icon, progress] as [NSView] {
            accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
            accessory.setContentHuggingPriority(.required, for: .horizontal)
            addArrangedSubview(accessory)
        }
        label.isSelectable = true
        label.preferredMaxLayoutWidth = width
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addArrangedSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    var message: String {
        get { label.stringValue }
        set {
            if !progress.isHidden { progress.indicate(nil) }
            showHint(newValue)
        }
    }

    /// Typing can change the next step while discovery is still in progress.
    func showHint(_ text: String) {
        icon.isHidden = true
        if label.stringValue != text { label.stringValue = text }
    }

    func working(_ activity: String) {
        showHint(activity)
        indicate(activity)
    }

    /// When the heading already describes the operation, keep the current help text.
    func indicate(_ activity: String?) {
        if activity != nil { icon.isHidden = true }
        progress.indicate(activity)
    }

    func report(_ message: String, outcome: Outcome = .attention) {
        self.message = message
        icon.image = NSImage(
            systemSymbolName: outcome == .confirmed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            accessibilityDescription: nil)
        icon.contentTintColor = outcome == .confirmed ? .systemGreen : .systemOrange
        icon.isHidden = false
        NSAccessibility.announce(message, from: label)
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
        leading: [NSView], cancel: NSButton, primary: NSButton
    ) -> NSStackView {
        let row = NSStackView(views: leading + [NSView()])
        row.spacing = ReaderChrome.gap
        row.alignment = .centerY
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

/// The SwiftUI counterpart of `ReviewSheetLayout.footer`. Extras lead, then
/// Cancel (Escape) and the confirming action (Command-Return) trail.
struct ReviewEditorFooter<Leading: View>: View {
    let title: String
    var enabled = true
    /// Turn off in a shared window while the editor does not have focus.
    var shortcuts = true
    let cancel: () -> Void
    let confirm: () -> Void
    @ViewBuilder var leading: Leading

    var body: some View {
        HStack(spacing: ReaderChrome.gap) {
            leading
            Spacer(minLength: 0)
            Button(reviewString("Cancel"), action: cancel)
                .keyboardShortcut(shortcuts ? KeyboardShortcut.cancelAction : nil)
            Button(title) {
                // Holding the keys must not carry a preview on to sending it.
                if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
                confirm()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(shortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .disabled(!enabled)
        }
    }
}
