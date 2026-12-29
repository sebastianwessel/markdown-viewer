import CryptoKit
import Foundation
import ReaderRendering

/// Only an explicit Continue can include another group of saved files in a
/// local review. Refresh has exactly the same scope as before. Assistant
/// retrieval and sharing have separate, unchanged limits.
struct KnowledgeWindow: Equatable, Sendable {
    enum Action { case refresh, more, restart }
    static let batchSize = 512
    var earlier = Set<String>()
    var capacity = batchSize
}

/// Local evidence for an explicitly opened folder. A topic groups observations,
/// never approves an interpretation, grants access or creates a review request.
struct KnowledgeIndex: Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case clarification, missingLink, missingHeading, ambiguous, repeated, changedCopy, gap, task, topic
    }

    struct Issue: Identifiable, Sendable {
        let id: String
        let kind: Kind
        let title: String
        let source: RelatedPassage
        let related: [RelatedPassage]
        let fingerprint: String
        var repeatedRule: KnowledgeRule.NumericContext? = nil
        var conflictingValues: (source: String, peer: String)? = nil
    }

    let generation = UUID()
    var root: URL { library.root }
    let issues: [Issue]
    let fixes: [KnowledgeFix]
    let team: TeamQuestions
    let coverage: KnowledgeCoverage
    var skippedFiles: [String] { inventory.skipped }
    let partialFiles: [String]
    private let dependents: [String: Set<String>]
    let window: KnowledgeWindow
    let inventory: RelatedPassageInventory
    let library: PassageLibrary

    /// Only immediate references in the admitted pages count. Links are not
    /// transitive evidence, and newly scanned batches are not edits.
    func affected(by paths: Set<String>) -> Set<String> {
        var result = paths
        for path in paths {
            if let readers = dependents[path] { result.formUnion(readers) }
        }
        return result
    }

    func edits(since previous: Self?) -> Set<String> {
        guard let previous, previous.root == root, previous.window == window, previous.generation != generation
        else { return [] }
        var paths = Set<String>()
        for (file, page) in library.pages where previous.library.pages[file]?.bytes != page.bytes {
            paths.insert(file.path)
        }
        for file in previous.library.pages.keys where library.pages[file] == nil { paths.insert(file.path) }
        return paths
    }

    /// Only overlay the pinned instruction. Definitions must be admitted by
    /// the current folder scan and separately verified against the Git head.
    func corrections(for snapshot: GitSnapshot?) throws -> [KnowledgeFix] {
        guard let snapshot, snapshot.currentCommit != nil, let bytes = snapshot.new,
            let source = String(data: bytes, encoding: .utf8)
        else { return fixes }
        let file = snapshot.change.url
        guard library.pages[file] != nil else { return [] }
        let origin = try PassageLibrary.Page(file: file, bytes: bytes, source: source)
        let overlay = try PassageLibrary(
            root: root, documents: library.documents, coverage: coverage,
            previous: library, overlay: origin)
        return try KnowledgeFix.find(in: overlay, origin: origin)
    }

    /// A vanished suggestion alone is not proof of a correction. Both pages must
    /// be present and match the original snapshots, apart from the approved span.
    func confirms(_ fix: KnowledgeFix) -> Bool {
        guard let revised = library.pages[fix.source.url], !revised.partial,
            let definition = library.pages[fix.evidence.url], !definition.partial,
            definition.bytes == fix.evidence.bytes,
            var original = String(data: fix.source.bytes, encoding: .utf8),
            let range = Range(fix.source.range, in: original),
            original[range].utf8.elementsEqual(fix.source.quote.utf8)
        else { return false }
        original.replaceSubrange(range, with: fix.replacement)
        return revised.bytes.elementsEqual(original.utf8)
    }

    private func nextWindow(_ action: KnowledgeWindow.Action) -> KnowledgeWindow {
        if action == .restart { return KnowledgeWindow() }
        guard action == .more, coverage.moreFiles else { return window }
        var next = window
        if coverage.byteLimit || issues.count >= Review.maximumIssues {
            // Drop old bytes, never re-use unchecked data across batches.
            next.earlier.formUnion(library.documents.map { $0.file.path })
            next.capacity = KnowledgeWindow.batchSize
        } else {
            next.capacity += KnowledgeWindow.batchSize
        }
        return next
    }

    static func scan(
        root: URL, previous: KnowledgeIndex? = nil, action: KnowledgeWindow.Action = .refresh,
        progress: (@Sendable (Int) -> Void)? = nil
    ) throws -> Self {
        let prior = previous?.root == root ? previous : nil
        let window = prior?.nextWindow(action) ?? KnowledgeWindow()
        let inventory = try RelatedPassageInventory.scan(
            root: root, previous: prior?.library.documents ?? [], review: window)
        return try build(
            root: root, inventory: inventory, window: window, prior: prior, progress: progress)
    }

    /// Both the local review and an explicitly supplied pair of revisions use
    /// exactly the same parsing, link checks, evidence and issue limits.
    static func build(
        root: URL, inventory: RelatedPassageInventory, window: KnowledgeWindow,
        prior: KnowledgeIndex? = nil, progress: (@Sendable (Int) -> Void)? = nil
    ) throws -> Self {
        let documents = inventory.documents.sorted { $0.file.path < $1.file.path }
        if let prior, prior.window == window, prior.inventory.coverage == inventory.coverage,
            prior.inventory.skipped == inventory.skipped,
            prior.inventory.entries == inventory.entries,
            prior.inventory.includesDiagrams == inventory.includesDiagrams,
            prior.inventory.enumeratedFolders == inventory.enumeratedFolders,
            prior.library.matches(documents)
        {
            try Task.checkCancellation()
            return prior
        }
        let library = try PassageLibrary(
            root: root, documents: documents, coverage: inventory.coverage, previous: prior?.library)
        var review = Review(root: root, coverage: library.coverage)
        let directory = PassageLibrary.Directory(library)
        let fixes = try KnowledgeFix.find(in: library, origin: nil) { passage in
            review.record(.gap, passage.quote, passage, [])
        }
        for fix in fixes {
            review.record(.clarification, fix.source.quote, fix.source, [fix.evidence])
        }
        var topics = KnowledgeTopics()
        for (index, doc) in documents.enumerated() {
            try Task.checkCancellation()
            if index > 0, index.isMultiple(of: 16) { progress?(index) }
            guard let page = library.pages[doc.file], !TeamQuestions.isRecord(page, root: root) else { continue }
            let links = try review.checkLinks(of: page, in: inventory, directory: directory)
            try topics.index(page, links: links, review: &review)
        }
        try topics.gather(into: &review)
        let issues = review.issues.sorted {
            if $0.kind.priority != $1.kind.priority { return $0.kind.priority < $1.kind.priority }
            if $0.source.url != $1.source.url { return $0.source.url.path < $1.source.url.path }
            return $0.source.range.location < $1.source.range.location
        }
        let incomplete = library.pages.values.filter(\.partial).map {
            $0.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
        }.sorted()
        return Self(
            issues: issues, fixes: fixes, team: TeamQuestions(library: library), coverage: review.coverage,
            partialFiles: incomplete, dependents: review.dependents, window: window, inventory: inventory,
            library: library)
    }
}

extension KnowledgeIndex.Kind {
    fileprivate var priority: Int {
        switch self {
        case .clarification, .missingLink, .missingHeading: 0
        case .ambiguous: 1
        case .changedCopy, .gap: 2
        case .task: 3
        case .topic: 4
        case .repeated: 5
        }
    }
}

extension KnowledgeIndex {
    struct Review {
        static let maximumIssues = 1024
        let root: URL
        var coverage: KnowledgeCoverage
        private(set) var dependents = [String: Set<String>]()
        var issues = [Issue]()
        private var occurrence = [String: Int]()

        init(root: URL, coverage: KnowledgeCoverage) {
            self.root = root
            self.coverage = coverage
        }

        mutating func record(
            _ kind: Kind, _ title: String, _ source: RelatedPassage, _ related: [RelatedPassage],
            repeatedRule: KnowledgeRule.NumericContext? = nil,
            conflictingValues: (source: String, peer: String)? = nil
        ) {
            guard issues.count < Self.maximumIssues else {
                coverage.limited = true
                return
            }
            func digest(_ fields: [String]) -> String {
                var hash = SHA256()
                for field in fields {
                    hash.update(data: Data(field.utf8))
                    hash.update(data: Data([0]))
                }
                return Data(hash.finalize()).base64EncodedString()
            }
            func key(_ row: RelatedPassage) -> [String] {
                [
                    row.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/"),
                    row.heading ?? "", row.quote,
                ]
            }
            let seed = digest([kind.rawValue, title] + key(source))
            let index = occurrence[seed, default: 0]
            occurrence[seed] = index + 1
            let id = seed + "-" + String(index)
            // A new qualifier or definition elsewhere on a supporting page
            // can invalidate a prior decision even if the quote did not move.
            let fingerprint = digest(
                [id, source.metadata, version(of: source)]
                    + related.flatMap {
                        key($0) + [$0.metadata, version(of: $0)]
                    })
            issues.append(
                .init(
                    id: id, kind: kind, title: title, source: source, related: related,
                    fingerprint: fingerprint, repeatedRule: repeatedRule, conflictingValues: conflictingValues))
        }

        private var versions = [URL: String]()
        private mutating func version(of row: RelatedPassage) -> String {
            if let value = versions[row.url] { return value }
            let value = Data(SHA256.hash(data: row.bytes)).base64EncodedString()
            versions[row.url] = value
            return value
        }

        /// Consult paths observed during this scan. Neither a rejected path nor
        /// an indirect link is authority to inspect new files or directories.
        mutating func checkLinks(
            of page: PassageLibrary.Page, in inventory: RelatedPassageInventory,
            directory: PassageLibrary.Directory
        ) throws -> [Int: [RelatedPassage]] {
            guard !page.links.isEmpty else { return [:] }
            let sourceLines = Dictionary(grouping: page.lines, by: \.number)
            var seen = Set<String>()
            var resolved = [Int: [RelatedPassage]]()
            for link in page.links {
                try Task.checkCancellation()
                let label = link.target + (link.fragment.map { "#" + $0 } ?? "")
                guard seen.insert("\(link.line)\u{0}\(label)").inserted,
                    let chunks = sourceLines[link.line], chunks.count == 1, let line = chunks.first
                else { continue }
                let source = page.excerpt(line)
                let hits = directory.targets(link, from: page)
                if hits.isEmpty {
                    guard let path = directory.relativePath(link, from: page) else { continue }
                    let file = root.appendingPathComponent(path, isDirectory: false)
                    guard ProjectDocumentIndex.isDocument(file),
                        inventory.includesDiagrams || !ReaderMedia.isMermaidFile(file),
                        inventory.confirmsMissing(path)
                    else { continue }
                    dependents[file.path, default: []].insert(page.url.path)
                    record(.missingLink, label, source, [])
                } else if hits.count > 1 {
                    let choices = hits.sorted { $0.path < $1.path }.prefix(8).compactMap {
                        directory.pages[$0]?.excerpt(at: nil, reason: .ambiguous)
                    }
                    record(.ambiguous, label, source, choices)
                } else if let file = hits.first, let target = directory.pages[file] {
                    if file != page.url { dependents[file.path, default: []].insert(page.url.path) }
                    var position: Int?
                    if let anchor = link.fragment, !anchor.isEmpty {
                        let found =
                            target.outline.range(for: anchor)
                            ?? target.outline.headings.first { $0.title == anchor }.flatMap {
                                target.outline.range(for: $0.id)
                            }
                        if let found {
                            position = found.location
                        } else {
                            // Embedded HTML, wiki block references and custom anchor dialects
                            // cannot be disproved using the reader's heading model.
                            if !target.partial, !link.wiki, !ReaderMedia.isMermaidFile(file),
                                anchor.wholeMatch(of: #/[\p{L}\p{M}\p{N}_-]+/#) != nil,
                                !target.hasCustomAnchors
                            {
                                record(.missingHeading, label, source, [target.excerpt(at: nil)].compactMap { $0 })
                            }
                            continue
                        }
                    }
                    if let passage = target.excerpt(at: position),
                        passage.url != source.url || source.range != passage.range
                    {
                        resolved[link.line, default: []].append(passage)
                    }
                }
            }
            return resolved
        }
    }
}

/// Sibling tabs of one grant can reuse a parse. An event or a manual
/// refresh always rechecks admission. Serialization keeps concurrent
/// refreshes from parsing the same generation independently.
actor KnowledgeSession {
    nonisolated let integrity = KnowledgeIntegrityScopes()
    private var cached: KnowledgeIndex?
    private var identity: ProjectFolderIdentity?

    func reconcile(
        _ root: URL, authorizedBy expected: ProjectFolderIdentity, action: KnowledgeWindow.Action = .refresh,
        progress: (@Sendable (Int) -> Void)? = nil
    ) throws -> KnowledgeIndex {
        try Task.checkCancellation()
        guard ProjectFolderIdentity(root) == expected else {
            cached = nil
            throw CocoaError(.fileReadNoPermission)
        }
        let result = try KnowledgeIndex.scan(
            root: root, previous: identity == expected ? cached : nil, action: action, progress: progress)
        try Task.checkCancellation()
        guard ProjectFolderIdentity(root) == expected else {
            cached = nil
            throw CocoaError(.fileReadNoPermission)
        }
        identity = expected
        cached = result
        return result
    }

    /// Do not parse a folder just because someone looked at private notes.
    /// Only root-level records can be discussions. In a project with such
    /// records, use the same validated inventory and version checks as review.
    func questions(in root: URL, authorizedBy expected: ProjectFolderIdentity) throws -> [TeamQuestion] {
        try Task.checkCancellation()
        guard ProjectFolderIdentity(root) == expected, AssistantProjectSearch.canSuggest(in: root),
            let names = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [], options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        else { throw CocoaError(.fileReadNoPermission) }
        for case let file as URL in names {
            try Task.checkCancellation()
            if TeamQuestions.hasRecordName(file) {
                return try reconcile(root, authorizedBy: expected).team.records
            }
        }
        return []
    }

    /// Only parsed, saved pages cross tab boundaries. The next search
    /// enumerates admitted files again and overlays its own origin.
    func preparedPages(in root: URL) -> PassageLibrary? {
        guard let cached, cached.root == root, ProjectFolderIdentity(root) == identity else { return nil }
        return cached.library
    }
}
