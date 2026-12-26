import Foundation
import ReaderRendering

func reviewSourceString(_ key: String, _ arguments: CVarArg...) -> String {
    let value = localized(key, table: "ReviewSources")
    return arguments.isEmpty ? value : String(format: value, arguments: arguments)
}

/// Kept next to the local decision record. Never included in exported requests,
/// PR comments, assistant prompts or responses imported from another person.
struct ReviewSources: Codable, Sendable {
    struct Watch: Codable, Sendable {
        var originals: [String: String] = [:]
        var revisit: Date?
        var knownPaths: Set<String>?
        var folderKey: String?
        var empty: Bool { originals.isEmpty && revisit == nil && knownPaths == nil }
    }

    var version = 1
    var revision: UUID?
    var watches: [UUID: Watch] = [:]

    func validate(for checkpoint: ReviewCheckpoint) throws {
        let paths = watches.values.flatMap { $0.originals.keys }
        guard version == 1, revision != nil,
            Set(watches.keys).isSubset(of: Set(checkpoint.items.map { $0.note.id })),
            paths.count <= 12, paths.allSatisfy(CheckpointFile.valid),
            watches.values.allSatisfy({ ($0.knownPaths?.count ?? 0) <= 512 }),
            watches.values.flatMap({ $0.originals.values }).reduce(0, { $0 + $1.utf8.count }) <= 512 * 1024
        else { throw CocoaError(.fileReadCorruptFile) }
    }

    enum Change: Sendable {
        case add([URL])
        case remove(String)
        case revisit(Date?)
        case findNew(Bool)
    }

    struct Source: Sendable {
        let path: String
        let baseline: String
        let text: String?
        var changed: Bool { !(text?.utf8.elementsEqual(baseline.utf8) ?? false) }
    }

    struct Check: Sendable {
        var sources: [Source] = []
        var upcoming: Date?
        var due = false
        var suggestions: [String] = []
        var partial = false
        var unavailable: Bool { sources.contains { $0.text == nil } }
        var changed: Bool { due || sources.contains(where: \.changed) }
        var fingerprint: String? {
            // Inferred matches can never overturn a human judgment. Only files
            // chosen by the reviewer and an explicit due date affect validity.
            guard !sources.isEmpty || due else { return nil }
            return ReviewEvidence.key(
                [due ? "due" : "active"]
                    + sources.flatMap {
                        [$0.path, $0.text.map(PassageAnchor.fingerprint) ?? "unavailable"]
                    })
        }
    }

    struct Scope {
        let root: URL
        let grant: URL?
        private let rootID: ProjectFolderIdentity?
        private let grantID: ProjectFolderIdentity?

        init(root: URL, grant: URL?) {
            self.root = root
            self.grant = grant
            rootID = grant == nil ? nil : ProjectFolderIdentity(root)
            grantID = grant.flatMap(ProjectFolderIdentity.init)
        }

        /// The review may span a Git root wider than the opened folder.
        /// Never use the review root itself as proof of permission to scan.
        var folder: URL? {
            guard let grant, grant.isFileURL, root.isFileURL,
                let rootID, let grantID, rootID == ProjectFolderIdentity(root),
                grantID == ProjectFolderIdentity(grant),
                grant.resolvingSymlinksInPath().path == grant.path
            else { return nil }
            if root.pathComponents.starts(with: grant.pathComponents) { return root }
            return grant.pathComponents.starts(with: root.pathComponents) ? grant : nil
        }

        func read(_ files: [URL]) throws -> [String: String] {
            guard !files.isEmpty else { return [:] }
            guard let folder else { throw CocoaError(.fileReadNoPermission) }
            let context = AssistantRelatedContext(document: files[0], source: "", root: folder, included: [])
            guard context.accepts(files) else { throw CocoaError(.fileReadNoPermission) }
            let repo = GitInspection.root(containing: folder)
            let allowed = try AssistantProjectSearch.inventory(folder, limitingTo: files)
            var result: [String: String] = [:]
            for file in files {
                try Task.checkCancellation()
                guard let path = CheckpointFile.path(of: file, in: root),
                    allowed?.contains(file.standardizedFileURL.path) != false,
                    GitInspection.root(containing: file.deletingLastPathComponent()) == repo,
                    try file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                        .ubiquitousItemDownloadingStatus != .notDownloaded
                else { throw CocoaError(.fileReadNoPermission) }
                var parent = file.deletingLastPathComponent()
                while parent.pathComponents.count > folder.pathComponents.count {
                    guard !ProjectDocumentIndex.ignoredDirectories.contains(parent.lastPathComponent.lowercased()),
                        try parent.resourceValues(forKeys: [.isPackageKey]).isPackage != true,
                        !FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path)
                    else { throw CocoaError(.fileReadNoPermission) }
                    parent.deleteLastPathComponent()
                }
                let data = try ReaderFileData.read(file, maximumBytes: 512 * 1024, requireSingleLink: true)
                guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                result[path] = text
            }
            return result
        }

        func inventory() throws -> RelatedPassageInventory {
            guard let folder, AssistantProjectSearch.canSuggest(in: folder) else {
                throw CocoaError(.fileReadNoPermission)
            }
            return try RelatedPassageInventory.scan(root: folder, includeDiagrams: false)
        }
    }

    mutating func update(_ change: Change, item: ReviewItem, scope: Scope) throws {
        let id = item.note.id
        var watch = watches[id] ?? Watch()
        switch change {
        case .add(let files):
            let sources = try scope.read(files)
            guard !sources.keys.contains(item.path) else { throw CocoaError(.fileReadNoPermission) }
            watch.originals.merge(sources) { original, _ in original }
        case .remove(let path):
            watch.originals.removeValue(forKey: path)
        case .revisit(let date):
            watch.revisit = date
        case .findNew(let enabled):
            if enabled {
                guard let folder = scope.folder else { throw CocoaError(.fileReadNoPermission) }
                let inventory = try scope.inventory()
                watch.folderKey = PassageAnchor.fingerprint(folder.path)
                guard !inventory.partial else { throw CocoaError(.fileReadTooLarge) }
                watch.knownPaths = Set(
                    inventory.documents.compactMap { document in
                        CheckpointFile.path(of: document.file, in: scope.root).map(PassageAnchor.fingerprint)
                    })
            } else {
                watch.knownPaths = nil
                watch.folderKey = nil
            }
        }
        watches[id] = watch.empty ? nil : watch
        revision = UUID()
    }

    func apply(to rows: inout [ReviewEvidence], scope: Scope, discover: Bool, now: Date = Date()) {
        guard !watches.isEmpty else { return }
        let key = scope.folder.map { PassageAnchor.fingerprint($0.path) }
        let search = discover && key != nil && watches.values.contains { $0.folderKey == key }
        let inventory = search ? try? scope.inventory() : nil
        let paths = Set(watches.values.flatMap { $0.originals.keys })
        let urls = paths.map { scope.root.appendingPathComponent($0, isDirectory: false) }
        // One Git inventory in the usual case. If one file is missing, keep
        // checking other requests independently.
        let texts =
            (try? scope.read(urls))
            ?? urls.reduce(into: [String: String]()) { result, url in
                if !Task.isCancelled, let single = try? scope.read([url]) { result.merge(single) { value, _ in value } }
            }
        var remaining = 4096
        for i in rows.indices {
            if Task.isCancelled { return }
            guard let watch = watches[rows[i].id], let item = rows[i].item else { continue }
            var check = Check()
            check.sources = watch.originals.sorted { $0.key < $1.key }.map {
                Source(path: $0.key, baseline: $0.value, text: texts[$0.key])
            }
            check.upcoming = watch.revisit
            check.due = watch.revisit.map { $0 <= now } ?? false
            if discover, let known = watch.knownPaths {
                let inventory = key == watch.folderKey ? inventory : nil
                check.partial = inventory?.partial ?? true
                // New files are leads only. Require a distinctive shared
                // phrase or identifier, never a shared number or a title alone.
                let quote = String(item.note.anchor.quote.prefix(1024))
                var query: PassageQuery?
                for file in inventory?.documents ?? [] {
                    if Task.isCancelled { return }
                    guard !TeamQuestions.isRecord(file.file, bytes: file.data),
                        let path = CheckpointFile.path(of: file.file, in: scope.root),
                        !known.contains(PassageAnchor.fingerprint(path)), path != rows[i].path,
                        watch.originals[path] == nil
                    else { continue }
                    if check.suggestions.count == 6 || remaining == 0 {
                        check.partial = true
                        break
                    }
                    if query == nil {
                        query = PassageQuery(
                            source: quote, subject: quote, range: nil,
                            outline: ReaderDraftOutline(source: quote), evidence: [])
                    }
                    guard let query else { continue }
                    var matched = false
                    for line in file.text.split(whereSeparator: \.isNewline) {
                        if Task.isCancelled { return }
                        guard remaining > 0 else {
                            check.partial = true
                            break
                        }
                        remaining -= 1
                        if line.hasPrefix("#") { continue }
                        let excerpt = String(line.prefix(1024))
                        if line.prefix(1024).endIndex != line.endIndex { check.partial = true }
                        let rank = query.rank(excerpt, linked: false, edge: nil, heading: nil)
                        if rank.score >= 14 && rank.matchesFocus && !rank.incidental {
                            matched = true
                            break
                        }
                    }
                    if matched { check.suggestions.append(path) }
                }
            }
            rows[i].sources = check
        }
    }
}
