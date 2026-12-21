import Foundation
import ReaderRendering

nonisolated enum ProjectDocumentIndex {
    struct Entry: Sendable {
        let url: URL
        let isDirectory: Bool
        let excluded: Bool
    }

    enum Presence: Sendable { case present, absent, unknown }

    static let ignoredDirectories: Set<String> = [
        "node_modules", "vendor", "bower_components", "build", "dist", "deriveddata", "__pycache__", "venv",
    ]

    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey,
    ]

    static func isDocument(_ url: URL) -> Bool {
        ReaderView.isMarkdownFile(url) || ReaderMedia.isMermaidFile(url)
    }

    private static func entry(at url: URL) throws -> Entry {
        let values = try url.resourceValues(forKeys: keys)
        let directory = values.isDirectory == true
        let excluded =
            values.isSymbolicLink == true || values.isPackage == true
            || values.isHidden == true || url.lastPathComponent.hasPrefix(".")
            || (directory
                ? ignoredDirectories.contains(url.lastPathComponent.lowercased()) : values.isRegularFile != true)
        return Entry(url: url, isDirectory: directory, excluded: excluded)
    }

    // Keep exclusions so overlaying changed paths cannot reintroduce a link or package.
    static func entries(in url: URL) -> [Entry]? {
        guard !Task.isCancelled,
            let urls = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            )
        else { return nil }
        var result: [Entry] = []
        for child in urls {
            guard !Task.isCancelled else { return nil }
            if let item = try? entry(at: child) { result.append(item) }
        }
        return result
    }

    // Called on a utility task for visible folders. Share the budget so a
    // single large subtree cannot starve the rest of the sidebar.
    static func presence(in folders: [URL], limit: Int = 4096) -> [URL: Presence] {
        var result: [URL: Presence] = [:]
        var remaining = limit
        for (index, folder) in folders.enumerated() {
            guard !Task.isCancelled, remaining > 0 else { break }
            let allowance = max(1, remaining / (folders.count - index))
            var budget = allowance
            result[folder] = scan(folder, budget: &budget)
            remaining -= allowance - budget
        }
        return result
    }

    private static func scan(_ folder: URL, budget: inout Int) -> Presence {
        budget -= 1
        var root = folder
        root.removeAllCachedResourceValues()
        guard let item = try? entry(at: root), item.isDirectory, !item.excluded else { return .unknown }
        var failed = false
        guard
            let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    failed = true
                    return false
                }
            )
        else { return .unknown }
        while !Task.isCancelled, budget > 0 {
            guard let url = files.nextObject() as? URL else { return failed ? .unknown : .absent }
            budget -= 1
            guard let child = try? entry(at: url) else { return .unknown }
            if child.excluded {
                if child.isDirectory { files.skipDescendants() }
            } else if !child.isDirectory, isDocument(url) {
                return .present
            }
        }
        return .unknown
    }
}
