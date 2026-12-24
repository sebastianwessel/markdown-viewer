import Foundation
import ReaderRendering

struct KnowledgeCoverage: Sendable, Equatable {
    var checked = 0
    var unavailable = 0
    var truncated = 0
    var limited = false
    // Distinguish files still waiting from an unreadable page, a partial
    // parse or a traversal failure, which another batch cannot repair.
    var moreFiles = false
    var byteLimit = false
    var earlierFiles = 0

    var partial: Bool { unavailable > 0 || truncated > 0 || limited || earlierFiles > 0 }
}

/// Local discovery is independent of the smaller disclosure budget. A cached
/// document can only be reused after a fresh path, grant and Git admission.
struct RelatedPassageInventory: Sendable {
    static let byteLimit = 16 * 1024 * 1024
    static let fileByteLimit = 512 * 1024

    struct Document: Sendable {
        let file: URL
        let data: Data
        let text: String
        // Historical or outgoing bytes must never be reused as a disk hit.
        fileprivate let version: Version?
    }

    /// Only the inventory scanner may attach a version read from disk.
    static func snapshot(_ file: URL, bytes: Data) -> Document? {
        guard bytes.count <= fileByteLimit,
            let text = String(data: bytes, encoding: .utf8), !text.contains("\0")
        else { return nil }
        return Document(file: file, data: bytes, text: text, version: nil)
    }

    /// The cache is for local navigation only. Sending, opening and writing
    /// still require an independent byte-for-byte freshness check.
    fileprivate struct Version: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: Int
        let modifiedNanos: Int
        let changed: Int
        let changedNanos: Int

        init?(_ file: URL) {
            var info = stat()
            guard let path = try? ReaderFileData.physicalPath(file),
                lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
            else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    let documents: [Document]
    let coverage: KnowledgeCoverage
    // Review only. Never disclose a path rejected by Git or the file boundary.
    let skipped: [String]
    /// Presence alone prevents a false broken-link report. No path found
    /// in an excluded or unavailable directory becomes evidence or context.
    let entries: Set<String>
    let enumeratedFolders: Set<String>
    var includesDiagrams = true

    func confirmsMissing(_ relativePath: String) -> Bool {
        enumeratedFolders.contains((relativePath as NSString).deletingLastPathComponent)
            && !entries.contains(relativePath.lowercased())
    }

    var partial: Bool { coverage.partial }

    static func scan(
        _ context: AssistantRelatedContext, limit: Int, includeDiagrams: Bool = false, previous: [Document] = []
    ) throws -> Self {
        guard context.included.contains(context.document),
            context.boundary(allowMermaid: includeDiagrams) != nil
        else { throw CocoaError(.fileReadNoPermission) }
        return try scan(
            root: context.root, includeDiagrams: includeDiagrams, limit: limit,
            excluding: Set(context.included.map(\.path)), previous: previous)
    }

    static func scan(
        root: URL, includeDiagrams: Bool = true, limit: Int = 512,
        excluding: Set<String> = [], previous: [Document] = [], review: KnowledgeWindow? = nil
    ) throws -> Self {
        var unavailable = 0
        // Content may be unreadable even though we enumerated every path.
        // Conversely a stopped traversal cannot establish a missing target.
        var enumerationComplete = true
        guard AssistantProjectSearch.canSuggest(in: root),
            let permission = AssistantRelatedContext.Boundary(folder: root, allowMermaid: includeDiagrams),
            let tree = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey],
                options: [.skipsPackageDescendants],
                errorHandler: { _, _ in
                    enumerationComplete = false
                    unavailable += 1
                    return !Task.isCancelled
                })
        else { throw CocoaError(.fileReadNoPermission) }
        let allowed = try AssistantProjectSearch.inventory(root)
        let cache = Dictionary(previous.map { ($0.file, $0) }, uniquingKeysWith: { first, _ in first })
        var coverage = KnowledgeCoverage()
        coverage.earlierFiles = review?.earlier.count ?? 0
        let capacity = review?.capacity ?? min(512, limit)
        var candidates = [Document]()
        var skipped = [String]()
        var entries = Set<String>()
        var folders: Set<String> = [""]
        var budget = byteLimit
        var visited = 0
        let base = permission.path + "/"
        // A newly saved question must not disappear behind the file limit.
        // Prioritize its root-level filename, then subject it to exactly the
        // same admission and byte limits as any other document. No lookup
        // through a question's links or outside the selected folder.
        var records =
            review == nil
            ? nil
            : FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [], options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        var priority = Set<String>()
        func next() throws -> (URL, FileManager.DirectoryEnumerator)? {
            while let record = records?.nextObject() as? URL {
                try Task.checkCancellation()
                if !record.hasDirectoryPath && TeamQuestions.hasRecordName(record), let records {
                    priority.insert(record.path)
                    return (record, records)
                }
            }
            records = nil
            while let file = tree.nextObject() as? URL {
                try Task.checkCancellation()
                if !priority.contains(file.path) { return (file, tree) }
            }
            return nil
        }
        while let (entry, files) = try next() {
            try Task.checkCancellation()
            visited += 1
            if visited > 16_384 {
                coverage.limited = true
                enumerationComplete = false
                break
            }
            let path = try ReaderFileData.physicalPath(entry)
            // DirectoryEnumerator can carry skipDescendants past a file or
            // symlink, silently skipping the next sibling directory instead.
            guard path.hasPrefix(base) else {
                enumerationComplete = false
                unavailable += 1
                if entry.hasDirectoryPath { files.skipDescendants() }
                continue
            }
            if entry.lastPathComponent.hasPrefix(".") {
                if entry.hasDirectoryPath { files.skipDescendants() }
                continue
            }
            let relative = String(path.dropFirst(base.count))
            entries.insert(relative.lowercased())
            let file = root.appendingPathComponent(relative, isDirectory: entry.hasDirectoryPath)
            guard
                let info = try? entry.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey,
                ])
            else {
                unavailable += 1
                if entry.hasDirectoryPath { files.skipDescendants() }
                continue
            }
            if info.isHidden == true || info.isSymbolicLink == true || info.isPackage == true {
                if info.isDirectory == true && info.isSymbolicLink != true { files.skipDescendants() }
                continue
            }
            if info.isDirectory == true {
                var metadata = stat()
                if ProjectDocumentIndex.ignoredDirectories.contains(file.lastPathComponent.lowercased())
                    || lstat(path, &metadata) != 0 || metadata.st_dev != permission.device
                    || metadata.st_mode & S_IFMT != S_IFDIR
                    || FileManager.default.fileExists(atPath: file.appendingPathComponent(".git").path)
                {
                    files.skipDescendants()
                } else {
                    folders.insert(relative)
                }
                continue
            }
            guard
                ["md", "markdown", "mkd", "mdown"].contains(file.pathExtension.lowercased())
                    || (includeDiagrams && ReaderMedia.isMermaidFile(file)),
                !excluding.contains(file.path), review?.earlier.contains(file.path) != true,
                allowed?.contains(file.standardizedFileURL.path) != false
            else { continue }
            if candidates.count >= capacity || budget <= 0 {
                coverage.limited = true
                coverage.moreFiles = true
                coverage.byteLimit = budget <= 0
                enumerationComplete = false
                break
            }
            var candidate = permission
            let cloud = try? entry.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            guard cloud?.ubiquitousItemDownloadingStatus != .notDownloaded,
                candidate.accept(file), let version = Version(file)
            else {
                unavailable += 1
                continue
            }
            guard version.size <= fileByteLimit else {
                if review != nil { skipped.append(relative) }
                unavailable += 1
                continue
            }
            guard version.size <= budget else {
                coverage.limited = true
                coverage.moreFiles = true
                coverage.byteLimit = true
                enumerationComplete = false
                break
            }
            if let cached = cache[file], cached.version == version {
                budget -= cached.data.count
                candidates.append(cached)
                continue
            }
            guard
                let data = try? ReaderFileData.read(
                    file, maximumBytes: min(budget, fileByteLimit), requireSingleLink: true),
                let text = String(data: data, encoding: .utf8), !text.contains("\0"), version == Version(file)
            else {
                if review != nil, version == Version(file) { skipped.append(relative) }
                unavailable += 1
                continue
            }
            budget -= data.count
            candidates.append(Document(file: file, data: data, text: text, version: version))
        }
        try Task.checkCancellation()
        coverage.checked = candidates.count
        coverage.unavailable = unavailable
        return Self(
            documents: candidates, coverage: coverage, skipped: skipped.sorted(), entries: entries,
            enumeratedFolders: enumerationComplete ? folders : [], includesDiagrams: includeDiagrams)
    }
}
