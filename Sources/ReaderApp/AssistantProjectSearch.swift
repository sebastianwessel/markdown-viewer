import Foundation
import ReaderRendering

func relatedString(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: localized(key, table: "AssistantRelated"), arguments: arguments)
}

/// An ephemeral index for one explicit search. Paths and file identities never come from the model.
struct AssistantProjectSearch: Sendable {
    struct Match: Identifiable, Sendable {
        let id: URL
        let bytes: Data
        let excerpt: String
        let score: Double
        let suggested: Bool

        var current: Bool {
            ReaderFileData.matchesSingleLink(id, bytes: bytes)
        }
    }

    let checkout: URL?
    let topic: String
    let matches: [Match]
    let semantic: Bool
    let coverage: KnowledgeCoverage
    let sampled: Bool
    var partial: Bool { coverage.partial || sampled }

    static func inventory(_ root: URL, limitingTo links: [URL]? = nil) throws -> Set<String>? {
        #if !APP_STORE
            if let repo = GitInspection.root(containing: root) {
                if let links, links.isEmpty { return [] }
                let base = root.standardizedFileURL.pathComponents
                let relative = try (links ?? [root]).map { file in
                    let parts = file.standardizedFileURL.pathComponents
                    guard parts.starts(with: base), links == nil || parts.count > base.count else {
                        throw CocoaError(.fileReadNoPermission)
                    }
                    let path = parts.dropFirst(repo.pathComponents.count).joined(separator: "/")
                    return path.isEmpty ? "." : path
                }
                let ignores = try PullUpdateGit.userIgnoreFile(in: repo, user: .init())
                let data = try GitInspection(timeout: .seconds(5), outputLimit: 4 * 1024 * 1024).run(
                    [
                        "--literal-pathspecs", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
                    ] + ignores + ["--"] + relative, in: repo)
                return Set(
                    [UInt8](data).split(separator: 0).compactMap { path in
                        String(bytes: path, encoding: .utf8).map {
                            repo.appendingPathComponent($0, isDirectory: false).standardizedFileURL.path
                        }
                    })
            }
        #endif
        return nil
    }

    /// Automatic suggestions stay inside a document project. Opening a loose
    /// file in a general-purpose folder must not cause a scan of that folder.
    static func canSuggest(in root: URL) -> Bool {
        let path = root.standardizedFileURL.path
        let manager = FileManager.default
        guard root.pathComponents.count > 2, path != manager.homeDirectoryForCurrentUser.standardizedFileURL.path else {
            return false
        }
        let locations: [FileManager.SearchPathDirectory] = [
            .desktopDirectory, .documentDirectory, .downloadsDirectory, .libraryDirectory, .userDirectory,
            .applicationSupportDirectory, .sharedPublicDirectory, .trashDirectory,
        ]
        return !locations.contains { location in
            manager.urls(for: location, in: .userDomainMask).contains { $0.standardizedFileURL.path == path }
        }
    }

    static func scan(
        _ context: AssistantRelatedContext, focus: String?, limit: Int = 512, evidence: [String] = [],
        embeddingProvider: LocalEmbeddingProvider = .apple
    ) throws -> Self {
        let checkout = GitInspection.root(containing: context.root)
        let index = try RelatedPassageIndex.scan(
            context, focus: focus, limit: limit, forAssistant: true, evidence: evidence,
            embeddingProvider: embeddingProvider)
        let matches = index.matches.map { passage in
            Match(
                id: passage.url, bytes: passage.bytes, excerpt: String(passage.quote.prefix(320)),
                score: Double(passage.score), suggested: passage.score >= 8 && passage.reason != .ambiguous)
        }
        return Self(
            checkout: checkout, topic: String((focus ?? context.source).prefix(600)), matches: matches,
            semantic: index.semantic, coverage: index.coverage, sampled: index.sampled)
    }

    private static let localBatchSize = 8

    func candidates(local: Bool, selection: Set<URL>) -> [Match] {
        if !selection.isEmpty { return matches.filter { selection.contains($0.id) } }
        return Array(matches.lazy.filter { $0.score > 0 }.prefix(local ? Self.localBatchSize : 24))
    }

    /// Keep each on-device prompt within its existing excerpt budget. An explicit
    /// selection can exceed that budget. Remote checks remain one approved request.
    func checks(local: Bool, selection: Set<URL>) throws -> [Check] {
        guard local, selection.count > Self.localBatchSize else {
            return [try Check(self, local: local, selection: selection)]
        }
        let files = candidates(local: true, selection: selection)
        return try stride(from: 0, to: files.count, by: Self.localBatchSize).map { offset in
            let batch = files.dropFirst(offset).prefix(Self.localBatchSize)
            return try Check(self, local: true, selection: Set(batch.map(\.id)))
        }
    }

    static func validate(_ candidates: [Match], checkout: URL?, in context: AssistantRelatedContext) async throws {
        try Task.checkCancellation()
        guard GitInspection.root(containing: context.root) == checkout else { throw CocoaError(.fileReadUnknown) }
        // A check only sends these candidates. A second full checkout inventory
        // can exceed the output budget because unrelated paths were added.
        let allowed = try inventory(context.root, limitingTo: candidates.map(\.id))
        for file in candidates {
            try Task.checkCancellation()
            guard allowed?.contains(file.id.standardizedFileURL.path) != false,
                GitInspection.root(containing: file.id.deletingLastPathComponent()) == checkout,
                context.accepts([file.id]), file.current
            else { throw CocoaError(.fileReadUnknown) }
        }
    }

    /// The prompt uses opaque ordinals, never filenames, chat history or the unsent reply.
    struct Check: Sendable {
        struct Suggestion: Codable {
            let id: Int
            let reason: String
        }
        let candidates: [Match]
        let prompt: String

        let checkout: URL?
        let selected: Bool
        init(_ search: AssistantProjectSearch, local: Bool, selection: Set<URL> = []) throws {
            selected = !selection.isEmpty
            checkout = search.checkout
            candidates = search.candidates(local: local, selection: selection)
            struct Excerpt: Encodable {
                let id: Int
                let excerpt: String
            }
            let snippets = candidates.enumerated().map { Excerpt(id: $0.offset + 1, excerpt: $0.element.excerpt) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snippets)
            prompt =
                AssistantLanguage.instruction + " " + relatedString("instructions") + "\n"
                + String(decoding: try encoder.encode(search.topic), as: UTF8.self)
                + "\n" + String(decoding: data, as: UTF8.self)
        }

        nonisolated func validate(in context: AssistantRelatedContext) async throws {
            try await AssistantProjectSearch.validate(candidates, checkout: checkout, in: context)
        }

        func suggestions(_ response: String) throws -> [URL: String] {
            guard response.utf8.count < 32768, let start = response.firstIndex(of: "["),
                let end = response.lastIndex(of: "]"), start < end
            else { throw CocoaError(.fileReadCorruptFile) }
            let results = try JSONDecoder().decode([Suggestion].self, from: Data(response[start...end].utf8))
            var reasons = [URL: String]()
            for result in results {
                let reason = result.reason.trimmingCharacters(in: .whitespacesAndNewlines)
                guard result.id > 0, result.id <= candidates.count, !reason.isEmpty, reason.count <= 280,
                    reason.rangeOfCharacter(from: .controlCharacters) == nil
                else { continue }
                let file = candidates[result.id - 1].id
                if reasons[file] == nil { reasons[file] = reason }
            }
            if !results.isEmpty && reasons.isEmpty { throw CocoaError(.fileReadCorruptFile) }
            return reasons
        }
    }
}
