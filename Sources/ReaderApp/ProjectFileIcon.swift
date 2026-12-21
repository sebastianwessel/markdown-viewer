import AppKit
import ReaderRendering
import UniformTypeIdentifiers

@MainActor
enum ProjectFileIcon {
    // Reused outline rows share one image per extension. Never ask Finder
    // to inspect a file on disk: a comparison can include deleted paths.
    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    static func image(for url: URL) -> NSImage {
        let ext = url.pathExtension.lowercased()
        let key = ext.isEmpty ? url.lastPathComponent.lowercased() : "." + ext
        if let image = images.object(forKey: key as NSString) { return image }
        let type = ext.isEmpty ? UTType.data : UTType(filenameExtension: ext) ?? .data
        let name = symbol(for: url, key: key, type: type)
        let image =
            name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            ?? NSWorkspace.shared.icon(for: type)
        images.setObject(image, forKey: key as NSString)
        return image
    }

    private static func symbol(for url: URL, key: String, type: UTType) -> String? {
        if ReaderView.isMarkdownFile(url) { return "doc.richtext" }
        if ReaderMedia.isMermaidFile(url) { return "point.3.connected.trianglepath.dotted" }
        switch key {
        case "license", "licence", "copying": return "checkmark.seal"
        case "readme": return "text.book.closed"
        case "dockerfile", "makefile", "justfile": return "hammer"
        case ".swift": return "swift"
        case ".sh", ".zsh", ".bash", ".fish", ".ps1": return "terminal"
        case ".css", ".scss", ".sass": return "paintpalette"
        case ".htm", ".html": return "globe"
        case ".json", ".jsonc", ".json5", ".jsonl": return "curlybraces"
        case ".ini", ".cfg", ".conf", ".toml", ".plist", ".yaml", ".yml", ".xcconfig": return "gearshape"
        case ".sqlite", ".sqlite3", ".db", ".sql": return "cylinder.split.1x2"
        case ".csv", ".tsv": return "tablecells"
        // The system can classify TypeScript as an MPEG transport stream.
        case ".ts", ".tsx", ".jsx", ".js", ".mjs", ".cjs", ".go", ".rs", ".kt", ".vue", ".svelte":
            return "chevron.left.forwardslash.chevron.right"
        default: break
        }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .movie) { return "film" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .pdf) { return "doc.text.image" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "play.rectangle" }
        if type.conforms(to: .font) { return "textformat" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .xml) {
            return "chevron.left.forwardslash.chevron.right"
        }
        if type.conforms(to: .text) { return "doc.plaintext" }
        return nil
    }
}
