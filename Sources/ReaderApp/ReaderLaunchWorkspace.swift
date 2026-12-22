import AppKit
import ReaderRendering

/// Restore only a folder the reader has used before. A stored path is a hint,
/// never a security-scoped grant, a checkout instruction or a request to open a file.
@MainActor
struct ReaderLaunchWorkspace {
    private static let key = "ReaderLastWorkspace"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // Check before restoring, which can discard an expired workspace on upgrade.
    func shouldShowFirstSteps(recentDocuments: [URL]) -> Bool {
        !defaults.bool(forKey: "ReaderHasOpenedWindow") && !hasSavedRoot && recentDocuments.isEmpty
            && defaults.object(forKey: "NSWindow Frame Reader") == nil
            && defaults.object(forKey: "ReaderTheme") == nil && defaults.object(forKey: "ReaderTextSize") == nil
    }

    func recordLaunch() {
        defaults.set(true, forKey: "ReaderHasOpenedWindow")
    }

    var hasSavedRoot: Bool { defaults.string(forKey: Self.key) != nil }

    func clear() { defaults.removeObject(forKey: Self.key) }

    func remember(_ folder: URL) {
        guard let root = accessibleRoot(folder) else { return }
        defaults.set(root.path, forKey: Self.key)
    }

    func restore(recentDocuments: [URL]) -> URL? {
        if let path = defaults.string(forKey: Self.key), path.hasPrefix("/") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if let root = accessibleRoot(url), root.path == path { return root }
            clear()
        }
        // Earlier installations may have native Recent Documents but no saved root.
        for url in recentDocuments where url.isFileURL && ReaderView.isMarkdownFile(url) {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                FileManager.default.isReadableFile(atPath: url.path)
            else { continue }
            if let directory = accessibleRoot(ReaderWindow.inferredRoot(for: url)) { return directory }
        }
        return nil
    }

    private func accessibleRoot(_ folder: URL) -> URL? {
        guard folder.isFileURL else { return nil }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let files = FileManager.default
        guard root.path != "/", root.path != files.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path,
            let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey]),
            values.isDirectory == true, values.volumeIsLocal != false,
            files.isReadableFile(atPath: root.path), files.isExecutableFile(atPath: root.path)
        else { return nil }
        return root
    }

    #if !APP_STORE
        nonisolated static func repositoryRoot(for folder: URL) -> URL? {
            guard folder.isFileURL, (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { return nil }
            return GitInspection.root(containing: folder)
        }
    #endif
}
