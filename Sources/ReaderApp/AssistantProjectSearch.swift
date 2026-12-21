import Foundation
import NaturalLanguage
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
            (try? ReaderFileData.read(id, maximumBytes: bytes.count, requireSingleLink: true)) == bytes
        }
    }

    let checkout: URL?
    let topic: String
    let matches: [Match]
    let semantic: Bool
    let partial: Bool

    private struct Candidate {
        let file: URL
        let bytes: Data
        let passages: [(String, Set<String>)]
        let terms: Set<String>
    }

    private static func terms(_ text: String) -> Set<String> {
        let tokens: [Substring] = text.lowercased().split { (ch: Character) in !ch.isLetter && !ch.isNumber && ch != "_"
        }
        .filter { $0.count > 2 && $0.count < 90 }
        var result = Set(tokens.map { String($0) })
        // Preserve distinctive phrases across Markdown emphasis and punctuation.
        // Shared boilerplate still receives a low document-frequency weight.
        for index in tokens.indices.dropFirst(2) {
            result.insert(tokens[(index - 2)...index].joined(separator: " "))
        }
        return result
    }

    private static func inventory(_ root: URL) throws -> Set<String>? {
        #if !APP_STORE
            if let repo = GitInspection.root(containing: root) {
                let relative = root.standardizedFileURL.pathComponents.dropFirst(repo.pathComponents.count).joined(
                    separator: "/")
                let ignores = try PullUpdateGit.userIgnoreFile(in: repo, user: .init())
                let data = try GitInspection(timeout: .seconds(5), outputLimit: 4 * 1024 * 1024).run(
                    [
                        "--literal-pathspecs", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
                    ] + ignores + ["--", relative.isEmpty ? "." : relative], in: repo)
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

    static func scan(_ context: AssistantRelatedContext, focus: String?, limit: Int = 512, evidence: [String] = [])
        throws -> Self
    {
        guard context.accepts([], allowExisting: true),
            let files = FileManager.default.enumerator(
                at: context.root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { throw CocoaError(.fileReadNoPermission) }
        let checkout = GitInspection.root(containing: context.root)
        let allowed = try inventory(context.root)
        let topic = String((focus ?? context.source).prefix(600))
        let words = terms(focus ?? context.source)
        // Only verified quotes in the current document can influence the ranking.
        // Never interpret model-generated paths or read a file named in a response.
        let cited = terms(evidence.prefix(12).map { String($0.prefix(300)) }.joined(separator: " ")).intersection(words)
        var frequency = [String: Int]()
        var candidates = [Candidate]()
        var partial = false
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
            guard let info = try? file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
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
            guard ["md", "markdown", "mkd", "mdown"].contains(file.pathExtension.lowercased()),
                !context.included.contains(where: { $0.path == file.path }),
                allowed?.contains(file.standardizedFileURL.path) != false
            else { continue }
            let cloud = try? entry.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            guard cloud?.ubiquitousItemDownloadingStatus != .notDownloaded, context.accepts([file]),
                let data = try? ReaderFileData.read(
                    file, maximumBytes: min(budget, 512 * 1024), requireSingleLink: true),
                let text = String(data: data, encoding: .utf8), !text.contains("\0")
            else {
                partial = true
                continue
            }
            budget -= data.count
            var passages = [(String, Set<String>)]()
            var termsFound = Set<String>()
            lines: for line in text.split(whereSeparator: \.isNewline) {
                var rest = line
                while !rest.isEmpty {
                    let chunk = rest.prefix(320)
                    rest = rest[chunk.endIndex...]
                    let trimmed = String(chunk).trimmingCharacters(in: .whitespaces)
                    if !trimmed.contains(where: { $0.isLetter || $0.isNumber }) { continue }
                    let shared = words.intersection(terms(trimmed))
                    if !shared.isEmpty || passages.count < 12 {
                        termsFound.formUnion(shared)
                        passages.append((trimmed, shared))
                    }
                    if passages.count >= 512 {
                        partial = true
                        break lines
                    }
                }
            }
            guard !passages.isEmpty else { continue }
            for term in termsFound { frequency[term, default: 0] += 1 }
            candidates.append(Candidate(file: file, bytes: data, passages: passages, terms: termsFound))
        }
        try Task.checkCancellation()
        let embedding = NLLanguageRecognizer.dominantLanguage(for: topic).flatMap {
            NLEmbedding.sentenceEmbedding(for: $0)
        }
        // Reuse the query vector across the entire project.
        let query = embedding?.vector(for: topic)
        let norm = sqrt(query?.reduce(0) { $0 + $1 * $1 } ?? 0)
        func similarity(_ passage: String) -> Double {
            guard let query, norm > 0, let vector = embedding?.vector(for: passage) else { return 0 }
            let length = sqrt(vector.reduce(0) { $0 + $1 * $1 })
            guard length > 0 else { return 0 }
            return zip(query, vector).reduce(0) { $0 + $1.0 * $1.1 } / (length * norm)
        }
        // Uncommon shared words (especially identifiers) matter more than repeated boilerplate.
        let weights = frequency.mapValues { log((Double(candidates.count) + 1) / (Double($0) + 1)) + 0.1 }
        func relevance(_ shared: Set<String>) -> Double {
            shared.reduce(0) { sum, word in
                let identifier = word.contains(" ") ? 2.0 : (word.contains("_") ? 3.0 : 1.0)
                return sum + (weights[word] ?? 0) * identifier * (cited.contains(word) ? 2.5 : 1)
            }
        }
        var matches = [Match]()
        for candidate in candidates {
            try Task.checkCancellation()
            // Sample more than the title when a file uses different terminology.
            let ranked = candidate.passages.map { passage, shared in
                // A pointer back to the open file often repeats its exact title
                // and filename. Prefer passages that supply independent evidence.
                let backlink = passage.contains("](") && passage.contains(context.document.lastPathComponent)
                return (passage, relevance(shared) * (backlink ? 0.25 : 1))
            }.sorted { $0.1 > $1.1 }
            var best = ("", -Double.infinity)
            for (passage, weight) in ranked.prefix(6) {
                try Task.checkCancellation()
                if weight + 3 <= best.1 { break }
                let score = weight + 4 * max(0, similarity(passage) - 0.25)
                if score > best.1 { best = (passage, score) }
            }
            // The full chooser remains available for weak matches. Avoid suggesting
            // files just because they share a short word or generic Markdown syntax.
            let substantial = candidate.terms.filter { $0.count >= 5 }
            let identifier = substantial.contains { $0.contains("_") || $0.contains(where: \.isNumber) }
            let suggest =
                identifier || (substantial.count >= 2 && best.1 >= 1.0)
                || (substantial.count >= 1 && best.1 >= 2.0) || best.1 >= 4
                || (substantial.isEmpty && best.1 >= 2.2 && candidate.terms.isEmpty)
            matches.append(
                Match(
                    id: candidate.file, bytes: candidate.bytes, excerpt: best.0,
                    score: best.1 + sqrt(relevance(candidate.terms)), suggested: suggest))
        }
        matches.sort { $0.score == $1.score ? $0.id.path < $1.id.path : $0.score > $1.score }
        return Self(checkout: checkout, topic: topic, matches: matches, semantic: embedding != nil, partial: partial)
    }

    func candidates(local: Bool, selection: Set<URL>) -> [Match] {
        let options = matches.filter { selection.isEmpty ? $0.score > 0 : selection.contains($0.id) }
        return Array(options.prefix(local ? 8 : 24))
    }

    static func validate(_ candidates: [Match], checkout: URL?, in context: AssistantRelatedContext) async throws {
        try Task.checkCancellation()
        guard GitInspection.root(containing: context.root) == checkout else { throw CocoaError(.fileReadUnknown) }
        let allowed = try AssistantProjectSearch.inventory(context.root)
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
                relatedString("instructions") + "\n" + String(decoding: try encoder.encode(search.topic), as: UTF8.self)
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
