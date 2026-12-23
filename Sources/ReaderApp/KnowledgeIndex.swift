import CryptoKit
import Foundation
import ReaderRendering

/// Local evidence for an explicitly opened folder. A topic groups observations,
/// never approves an interpretation, grants access or creates a review request.
struct KnowledgeIndex: Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case clarification, missingLink, missingHeading, ambiguous, repeated, changedCopy, task, topic
    }

    struct Issue: Identifiable, Sendable {
        let id: String
        let kind: Kind
        let title: String
        let source: RelatedPassage
        let related: [RelatedPassage]
        let fingerprint: String
    }

    let generation = UUID()
    var root: URL { library.root }
    let issues: [Issue]
    let fixes: [KnowledgeFix]
    let team: TeamQuestions
    let coverage: KnowledgeCoverage
    private let inventory: RelatedPassageInventory
    fileprivate let library: PassageLibrary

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

    static func scan(root: URL, previous: KnowledgeIndex? = nil) throws -> Self {
        let prior = previous?.root == root ? previous : nil
        let inventory = try RelatedPassageInventory.scan(root: root, previous: prior?.library.documents ?? [])
        let documents = inventory.documents.sorted { $0.file.path < $1.file.path }
        if let prior, prior.inventory.coverage == inventory.coverage,
            prior.inventory.entries == inventory.entries,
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
        let fixes = try KnowledgeFix.find(in: library)
        for fix in fixes {
            review.record(.clarification, fix.source.quote, fix.source, [fix.evidence])
        }
        var topics = KnowledgeTopics()
        for doc in documents {
            try Task.checkCancellation()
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
        return Self(
            issues: issues, fixes: fixes, team: TeamQuestions(library: library), coverage: review.coverage,
            inventory: inventory, library: library)
    }
}

extension KnowledgeIndex.Kind {
    fileprivate var priority: Int {
        switch self {
        case .clarification, .missingLink, .missingHeading: 0
        case .ambiguous: 1
        case .changedCopy: 2
        case .task: 3
        case .topic: 4
        case .repeated: 5
        }
    }
}

extension KnowledgeIndex {
    struct Review {
        let root: URL
        var coverage: KnowledgeCoverage
        var issues = [Issue]()
        private var occurrence = [String: Int]()

        init(root: URL, coverage: KnowledgeCoverage) {
            self.root = root
            self.coverage = coverage
        }

        mutating func record(_ kind: Kind, _ title: String, _ source: RelatedPassage, _ related: [RelatedPassage]) {
            guard issues.count < 1024 else {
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
            let fingerprint = digest([id, source.metadata] + related.flatMap { key($0) + [$0.metadata] })
            issues.append(
                .init(
                    id: id, kind: kind, title: title, source: source, related: related,
                    fingerprint: fingerprint))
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
                    guard let path = directory.relativePath(link, from: page),
                        ProjectDocumentIndex.isDocument(root.appendingPathComponent(path, isDirectory: false)),
                        inventory.confirmsMissing(path)
                    else { continue }
                    record(.missingLink, label, source, [])
                } else if hits.count > 1 {
                    let choices = hits.sorted { $0.path < $1.path }.prefix(8).compactMap {
                        directory.pages[$0]?.excerpt(at: nil, reason: .ambiguous)
                    }
                    record(.ambiguous, label, source, choices)
                } else if let file = hits.first, let target = directory.pages[file] {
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
    private var cached: KnowledgeIndex?
    private var identity: ProjectFolderIdentity?

    func reconcile(_ root: URL, authorizedBy expected: ProjectFolderIdentity) throws -> KnowledgeIndex {
        try Task.checkCancellation()
        guard ProjectFolderIdentity(root) == expected else {
            cached = nil
            throw CocoaError(.fileReadNoPermission)
        }
        let result = try KnowledgeIndex.scan(root: root, previous: identity == expected ? cached : nil)
        try Task.checkCancellation()
        guard ProjectFolderIdentity(root) == expected else {
            cached = nil
            throw CocoaError(.fileReadNoPermission)
        }
        identity = expected
        cached = result
        return result
    }

    /// Only parsed, saved pages cross tab boundaries. The next search
    /// enumerates admitted files again and overlays its own origin.
    func preparedPages(in root: URL) -> PassageLibrary? {
        guard let cached, cached.root == root, ProjectFolderIdentity(root) == identity else { return nil }
        return cached.library
    }
}
