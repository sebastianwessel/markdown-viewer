import AppKit

/// Use the same artwork and local-file policy as the reader. Authoring previews
/// never schedule remote downloads, even in the direct distribution.
@MainActor
public enum MarkdownInsertPreview {
    public static func diagram(_ source: String, appearance: NSAppearance) -> (image: NSImage?, diagnostic: String?) {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        do {
            let renderer = try MermaidRenderer(source)
            return (try renderer.image(dark: dark), renderer.warnings.first?.diagnostic)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    public static func image(_ link: URL, below directory: URL) -> NSImage? {
        guard link.scheme == nil, link.host == nil, !link.path.hasPrefix("/") else { return nil }
        return ReaderImage.local(link.path, below: directory)
    }
}
