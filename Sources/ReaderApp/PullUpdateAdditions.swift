import Foundation
import ReaderRendering

extension PullUpdateGit {
    static func visiblePath(_ path: String, in root: URL) -> Bool {
        guard CheckpointFile.valid(path) else { return false }
        var url = root
        for component in path.split(separator: "/") {
            url.appendPathComponent(String(component))
            guard !component.hasPrefix("."),
                let values = try? url.resourceValues(forKeys: [.isHiddenKey, .isSymbolicLinkKey]),
                values.isHidden == false, values.isSymbolicLink == false
            else { return false }
        }
        return true
    }

    /// An untracked path may still replace a staged deletion, a subtree, or a non-file
    /// entry in the parent commit. Git's Markdown-only blob lookup cannot distinguish these.
    func availableAdditions(_ paths: [String], at head: String, checkIndex: Bool) throws -> Set<Data> {
        guard !paths.isEmpty else { return [] }
        let candidates = paths.filter { path in
            let file = root.appendingPathComponent(path)
            guard Self.visiblePath(path, in: root), ReaderView.isMarkdownFile(file),
                let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions]
                    as? NSNumber
            else { return false }
            return mode.intValue & 0o111 == 0
        }
        guard !candidates.isEmpty else { return [] }
        // Check the complete names, including parent components. A literal Git pathspec
        // for "dir/file.md" would hide a conflicting symlink or submodule named "dir".
        let names = Set(candidates.map { $0.lowercased() })
        var relevant = names
        for path in names {
            for slash in path.indices where path[slash] == "/" {
                relevant.insert(String(path[..<slash]))
            }
        }
        var blocked = Set<String>()
        let git = GitInspection()
        let tree = try git.run(["ls-tree", "-r", "-t", "-z", "--full-tree", head], in: root)
        for entry in tree.split(separator: 0) {
            try Task.checkCancellation()
            guard let tab = entry.firstIndex(of: 9) else { throw PullUpdateError.unsafeCheckout }
            let path = String(decoding: entry[entry.index(after: tab)...], as: UTF8.self).lowercased()
            guard relevant.contains(path) else { continue }
            if !entry.starts(with: "040000 ".utf8) || names.contains(path) { blocked.insert(path) }
        }
        if checkIndex {
            let index = try git.run(["ls-files", "-z", "--cached"], in: root)
            for entry in index.split(separator: 0) {
                try Task.checkCancellation()
                let path = String(decoding: entry, as: UTF8.self).lowercased()
                if relevant.contains(path) { blocked.insert(path) }
                // The index has no explicit directory entries.
                for slash in path.indices where path[slash] == "/" {
                    let parent = String(path[..<slash])
                    if names.contains(parent) { blocked.insert(parent) }
                }
            }
        }
        return Set(
            candidates.compactMap { path in
                let key = path.lowercased()
                guard !blocked.contains(key) else { return nil }
                for slash in key.indices where key[slash] == "/" {
                    if blocked.contains(String(key[..<slash])) { return nil }
                }
                return Data(path.utf8)
            })
    }
}
