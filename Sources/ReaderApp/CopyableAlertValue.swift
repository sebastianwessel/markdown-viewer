import AppKit
import ReaderRendering

/// A public command or address that people can carry to another app.
/// Only the visible value is copied, never the surrounding report.
@MainActor
final class CopyableAlertValue: NSStackView {
    let field: NSTextField
    let button = NSButton()
    private let pasteboard: NSPasteboard

    init(_ value: String, command: Bool = false, pasteboard: NSPasteboard = .general) {
        field = NSTextField(labelWithString: value)
        self.pasteboard = pasteboard
        super.init(frame: .zero)
        if command { field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }
        field.isSelectable = true
        field.lineBreakMode = .byCharWrapping
        field.maximumNumberOfLines = 0
        // Keep the fixed upgrade command on one line. Long links can wrap.
        field.preferredMaxLayoutWidth = command ? 0 : 380
        field.baseWritingDirection = .leftToRight
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
        ReaderChrome.configureAction(button, title: localized("Copy"), symbol: "doc.on.doc")
        button.target = self
        button.action = #selector(copyValue)
        button.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        button.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        alignment = .centerY
        spacing = ReaderChrome.gap
        addArrangedSubview(field)
        addArrangedSubview(button)
        setFrameSize(fittingSize)
        layoutSubtreeIfNeeded()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func copyValue() {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let copied = pasteboard.setString(field.stringValue, forType: .string)
        let status = assistantString(copied ? "Copied to the clipboard." : "Could not copy the text.")
        button.image = NSImage(
            systemSymbolName: copied ? "checkmark" : "exclamationmark.triangle",
            accessibilityDescription: nil)
        button.toolTip = status
        NSAccessibility.post(
            element: button, notification: .announcementRequested,
            userInfo: [.announcement: status, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
