import AppKit

/// One material boundary for a cluster of related, floating controls. The
/// window toolbar, sidebar, inspector and content keep their AppKit materials.
@MainActor
public enum ReaderChrome {
    public static let actionSize: CGFloat = 28
    public static let inset: CGFloat = 12
    public static let gap: CGFloat = 8

    public static func glass(around content: NSView, radius: CGFloat = 18) -> NSView {
        if #available(macOS 26, *) {
            let effect = NSGlassEffectView()
            effect.cornerRadius = radius
            effect.contentView = content
            #if compiler(>=6.4)
                if #available(macOS 27, *) { effect.effectIsInteractive = true }
            #endif
            return effect
        }
        let material = NSVisualEffectView()
        material.material = .popover
        material.blendingMode = .withinWindow
        material.wantsLayer = true
        material.layer?.cornerRadius = radius
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        content.autoresizingMask = [.width, .height]
        content.frame = material.bounds
        material.addSubview(content)
        return material
    }

    /// Keep a full pointer and keyboard target around each symbol. Use inside
    /// existing system surfaces, without adding a second material or border.
    public static func configureAction(_ button: NSButton, title: String, symbol: String) {
        button.controlSize = .regular
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.symbolConfiguration = .init(textStyle: .body, scale: .medium)
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }
}
