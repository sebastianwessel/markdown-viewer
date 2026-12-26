import Foundation
import ReaderRendering

/// Only relative Markdown paths are saved. The browsing root is the workspace
/// boundary, even when the checkout containing it is larger.
@MainActor
struct WorkspaceFiles {
    /// Keep a folder label only where two different files would otherwise
    /// share a name. Never include a common project path or read from disk.
    nonisolated static func distinguishingFolders(_ files: [URL], compact: Bool = false) -> [URL: String] {
        var labels = [URL: String]()
        let groups = Dictionary(grouping: Set(files)) { $0.lastPathComponent }
        for group in groups.values where group.count > 1 {
            let folders = group.map { $0.pathComponents.dropFirst().dropLast() }
            // Keep at least the last folder. Library and Library/Library
            // would both appear as Library if we stripped the entire prefix.
            var shared = folders[0].dropLast()
            for folder in folders.dropFirst() {
                shared = shared.prefix(zip(shared, folder.dropLast()).prefix(while: ==).count)
            }
            let paths = folders.map { $0.dropFirst(shared.count) }
            let names = compact ? tabLabels(paths) : paths.map { $0.joined(separator: " / ") }
            for (file, name) in zip(group, names) { labels[file] = name }
        }
        return labels
    }

    /// Only expand labels that still collide. Looking higher in every path
    /// could reveal an unrelated user's home folder on an already clear tab.
    private nonisolated static func tabLabels(_ paths: [ArraySlice<String>]) -> [String] {
        var labels = paths.map { $0.suffix(1) }
        var unresolved = Array(paths.indices)
        var depth = 1
        while unresolved.contains(where: { paths[$0].count > depth }) {
            let groups = Dictionary(grouping: unresolved) { labels[$0] }
            unresolved = groups.values.filter { $0.count > 1 }.flatMap { $0 }
            depth += 1
            for index in unresolved { labels[index] = paths[index].suffix(depth) }
        }
        // Two pairs of folders can share the same distinguishing parent.
        let counts = Dictionary(grouping: labels, by: \.first)
        return labels.map { label in
            if let name = label.first, counts[name]?.count == 1 { return name }
            return label.joined(separator: " / ")
        }
    }

    private static func isRecentKey(_ key: String) -> Bool {
        key == TimelineVisits.key || key.hasPrefix(WorkspaceFiles.recentPrefix)
            || key.hasPrefix(RepositoryNavigation.recentPrefix)
    }

    static func hasRecents(defaults: UserDefaults = .standard) -> Bool {
        defaults.dictionaryRepresentation().keys.contains { isRecentKey($0) }
    }

    /// File → Open Recent → Clear Menu also clears per-folder lists in all open
    /// readers, including lists cached to keep keyboard traversal stable.
    static func clearRecents(defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where isRecentKey(key) {
            defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: WorkspaceFiles.recentsCleared, object: defaults)
        NotificationCenter.default.post(name: TimelineVisits.cleared, object: defaults)
    }

    static let didChange = Notification.Name("ReaderWorkspaceFilesDidChange")
    static let recentsCleared = Notification.Name("ReaderWorkspaceRecentsCleared")
    static let recentPrefix = "ReaderRecentFiles."
    let root: URL
    let defaults: UserDefaults

    private var recentKey: String { Self.recentPrefix + root.path }
    private var favoriteKey: String { "ReaderFavoriteFiles." + root.path }

    var recents: [URL] { files(for: recentKey) }
    var favorites: [URL] {
        files(for: favoriteKey).sorted {
            let comparison = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return comparison == .orderedSame ? $0.path < $1.path : comparison == .orderedAscending
        }
    }

    private func files(for key: String) -> [URL] {
        (defaults.stringArray(forKey: key) ?? []).compactMap { path in
            let url = root.appendingPathComponent(path, isDirectory: false).standardizedFileURL
            return relativePath(for: url) == path ? url : nil
        }
    }

    func relativePath(for url: URL) -> String? {
        let path = url.standardizedFileURL.pathComponents
        let prefix = root.pathComponents
        guard path.count > prefix.count, path.starts(with: prefix), ReaderView.isMarkdownFile(url)
        else { return nil }
        return path.dropFirst(prefix.count).joined(separator: "/")
    }

    func record(_ url: URL) {
        guard let path = relativePath(for: url) else { return }
        var values = defaults.stringArray(forKey: recentKey) ?? []
        guard values.first != path else { return }
        values.removeAll { $0 == path }
        values.insert(path, at: 0)
        save(Array(values.prefix(20)), to: recentKey)
    }

    func toggleFavorite(_ url: URL) {
        guard let path = relativePath(for: url) else { return }
        var values = defaults.stringArray(forKey: favoriteKey) ?? []
        if values.contains(path) { values.removeAll { $0 == path } } else { values.append(path) }
        save(values, to: favoriteKey)
    }

    func fileMoved(from source: URL, to destination: URL?) {
        guard let old = relativePath(for: source) else { return }
        let new = destination.flatMap { relativePath(for: $0) }
        for key in [recentKey, favoriteKey] {
            guard let paths = defaults.stringArray(forKey: key), paths.contains(old) else { continue }
            let updated = paths.compactMap { path -> String? in
                if path == old { return new }
                return path == new ? nil : path
            }
            if updated.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(updated, forKey: key) }
        }
    }

    private func save(_ values: [String], to key: String) {
        defaults.set(values, forKey: key)
        if key == favoriteKey {
            NotificationCenter.default.post(
                name: Self.didChange, object: defaults, userInfo: ["root": root])
        }
    }
}
