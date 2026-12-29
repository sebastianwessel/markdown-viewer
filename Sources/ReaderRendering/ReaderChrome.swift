import AppKit

/// One material boundary for a cluster of related, floating controls. The
/// window toolbar, sidebar, inspector and content keep their AppKit materials.
@MainActor
public enum ReaderChrome {
    public static let actionSize: CGFloat = 28
    public static let inset: CGFloat = 12
    public static let gap: CGFloat = 8

    /// AppKit's high-contrast names are match-only, not appearances that
    /// can be constructed or expected as effectiveAppearance.name.
    private static let increasedContrastNames: [NSAppearance.Name] = [
        .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark,
    ]
    private static let appearances = increasedContrastNames + [.aqua, .darkAqua, .vibrantLight, .vibrantDark]

    public static func increasedContrast(in view: NSView) -> Bool {
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { return true }
        guard let match = view.effectiveAppearance.bestMatch(from: appearances) else { return false }
        return increasedContrastNames.contains(match)
    }

    public static func glass(around content: NSView, radius: CGFloat = 18) -> NSView {
        let effect = NSGlassEffectView()
        effect.cornerRadius = radius
        effect.contentView = content
        #if compiler(>=6.4)
            if #available(macOS 27, *) { effect.effectIsInteractive = true }
        #endif
        return effect
    }

    /// Hidden glass can still leave an empty shape in its sampling container.
    /// Mount the surface only while its controls belong to the current view.
    package static func setVisible(_ visible: Bool, surface: NSView, in parent: NSView) {
        guard visible != (surface.superview != nil) else { return }
        if visible {
            parent.addSubview(surface)
            surface.isHidden = false
        } else {
            surface.isHidden = true
            surface.removeFromSuperview()
        }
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
