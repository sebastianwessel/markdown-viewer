import AppKit

/// A temporary label above the document. It never takes focus, obscures
/// the control under the pointer or adds a second VoiceOver element.
@MainActor
final class FileCommandCaption: NSVisualEffectView {
    private let title = NSTextField(wrappingLabelWithString: "")
    private var anchor = NSPoint.zero

    init() {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 0.5
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        title.alignment = .center
        addSubview(title)
        setAccessibilityHidden(true)
        alphaValue = 0
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    func show(_ text: String, below point: NSPoint, in document: NSView) {
        guard superview !== document || title.stringValue != text || point != anchor || alphaValue == 0 else { return }
        if superview !== document {
            alphaValue = 0
            document.addSubview(self)
        } else if title.stringValue != text && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.13
            title.layer?.add(transition, forKey: "command")
        }
        anchor = point
        title.stringValue = text
        title.preferredMaxLayoutWidth = min(260, document.bounds.width - 24)
        let size = title.intrinsicContentSize
        let width = ceil(size.width) + 16
        let height = ceil(size.height) + 8
        let x = min(max(point.x - width / 2, 4), document.bounds.width - width - 4)
        frame = NSRect(
            x: round(x), y: round(document.isFlipped ? point.y : point.y - height), width: width, height: height)
        // The wrapping cell includes its own text padding when drawing.
        // Leave room for it or the last glyph can wrap below the label.
        title.frame = bounds.insetBy(dx: 4, dy: 4)
        fade(to: 1)
    }

    func dismiss() {
        guard alphaValue != 0 else { return }
        fade(to: 0)
    }

    private func fade(to opacity: CGFloat) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = opacity
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.13
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = opacity
            }
        }
    }
}
