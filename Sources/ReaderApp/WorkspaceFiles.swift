import Foundation
import ReaderRendering

/// Only relative Markdown paths are saved. The browsing root is the workspace
/// boundary, even when the checkout containing it is larger.
@MainActor
struct WorkspaceFiles {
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
