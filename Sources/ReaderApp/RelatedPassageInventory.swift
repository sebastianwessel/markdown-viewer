import Foundation
import ReaderRendering

/// Discovery and Assistant share a single admission boundary. Diagram support
/// is opt-in and does not change the types accepted for project edits.
struct RelatedPassageInventory: Sendable {
    struct Document: Sendable {
        let file: URL
        let data: Data
        let text: String
    }
    let documents: [Document]
    let partial: Bool

    static func scan(_ context: AssistantRelatedContext, limit: Int, includeDiagrams: Bool = false) throws -> Self {
        guard context.included.contains(context.document), context.included.count < 12,
            let permission = context.boundary(allowMermaid: includeDiagrams),
            let files = FileManager.default.enumerator(
                at: context.root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { throw CocoaError(.fileReadNoPermission) }
        let allowed = try AssistantProjectSearch.inventory(context.root)
        var partial = false
        var candidates = [Document]()
        var budget = 16 * 1024 * 1024
        var visited = 0
        let base = try ReaderFileData.physicalPath(context.root) + "/"
        for case let entry as URL in files {
            let path = try ReaderFileData.physicalPath(entry)
            guard path.hasPrefix(base) else {
                files.skipDescendants()
                continue
            }
            let file = context.root.appendingPathComponent(
                String(path.dropFirst(base.count)), isDirectory: entry.hasDirectoryPath)
            try Task.checkCancellation()
            visited += 1
            if visited > 16_384 || candidates.count >= limit || budget <= 0 {
                partial = true
                break
            }
            guard let info = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                info.isSymbolicLink != true, info.isPackage != true
            else {
                files.skipDescendants()
                continue
            }
            if info.isDirectory == true {
                if ProjectDocumentIndex.ignoredDirectories.contains(file.lastPathComponent.lowercased())
                    || FileManager.default.fileExists(atPath: file.appendingPathComponent(".git").path)
                {
                    files.skipDescendants()
                }
                continue
            }
            guard
                ["md", "markdown", "mkd", "mdown"].contains(file.pathExtension.lowercased())
                    || (includeDiagrams && ReaderMedia.isMermaidFile(file)),
                !context.included.contains(where: { $0.path == file.path }),
                allowed?.contains(file.standardizedFileURL.path) != false
            else { continue }
            var candidate = permission
            let cloud = try? entry.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            guard cloud?.ubiquitousItemDownloadingStatus != .notDownloaded,
                candidate.accept(file),
                let data = try? ReaderFileData.read(
                    file, maximumBytes: min(budget, 512 * 1024), requireSingleLink: true),
                let text = String(data: data, encoding: .utf8), !text.contains("\0")
            else {
                partial = true
                continue
            }
            budget -= data.count
            candidates.append(Document(file: file, data: data, text: text))
        }
        try Task.checkCancellation()
        return Self(documents: candidates, partial: partial)
    }
}
