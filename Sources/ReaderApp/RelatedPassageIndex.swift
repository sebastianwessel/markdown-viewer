import Foundation
import ReaderRendering

struct RelatedPassage: Sendable {
    enum Reason: String, Sendable { case linked, backlink, possible, semantic, ambiguous, selection }
    let url: URL
    let bytes: Data
    let range: NSRange
    let quote: String
    let heading: String?
    let metadata: String
    let reason: Reason
    let score: Int
    var evidence: String? = nil

    var current: Bool {
        (try? ReaderFileData.read(url, maximumBytes: bytes.count, requireSingleLink: true)) == bytes
    }
}

/// A snapshot of one granted folder. Each explicit lookup rereads the bounded
/// inventory. Reuse parsing only for identical bytes, then resolve links again:
/// adding one file can make a previously unique wiki target ambiguous.
struct RelatedPassageIndex: Sendable {
    let matches: [RelatedPassage]
    let partial: Bool
    let semantic: Bool
    let sampled: Bool
    private let root: URL
    private let pages: [URL: Page]

    private struct Line: Sendable {
        let number: Int
        let range: NSRange
        let text: String
        let facts: [String]
    }

    private struct Link: Sendable {
        let line: Int
        let target: String
        let fragment: String?
        let wiki: Bool
    }

    private struct Page: Sendable {
        let url: URL
        let bytes: Data
        let lines: [Line]
        let links: [Link]
        let outline: ReaderDraftOutline
        let metadata: String
        let status: String?
        let aliases: [String]
        let partial: Bool

        init(file: URL, bytes: Data, source: String) throws {
            url = file
            self.bytes = bytes
            let diagram = ReaderMedia.isMermaidFile(file)
            let header = diagram ? nil : ReaderDocumentProperties(markdown: source)
            let fields = header?.items ?? []
            status = fields.first { $0.key == "status" }?.value?.lowercased()
            metadata = fields.compactMap { item -> String? in
                guard ["status", "decision", "release", "superseded_by", "supersedes"].contains(item.key ?? ""),
                    let value = item.value
                else { return nil }
                return String(value.prefix(60))
            }.joined(separator: " · ")
            aliases = fields.filter { $0.key == "aliases" || $0.key == "alias" }.flatMap { item -> [String] in
                item.children.compactMap(\.value) + [item.value].compactMap { $0 }
            }
            outline = ReaderDraftOutline(source: diagram ? "" : source)
            var found = [Line]()
            var truncated = false
            var number = 0
            let raw = source as NSString
            var start = 0
            while start < raw.length && found.count < 4096 {
                try Task.checkCancellation()
                var end = 0
                var next = 0
                raw.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
                number += 1
                defer { start = next }
                guard end > start, number > (header?.sourceLineCount ?? 0) else { continue }
                // Score the same exact excerpt that can later be inspected or shared.
                // Keep UTF-16 offsets even when a long paragraph contains emoji.
                let line = raw.substring(with: NSRange(start..<end))
                var rest = line[...]
                var location = start
                while !rest.isEmpty {
                    try Task.checkCancellation()
                    var chunk = rest.prefix(320)
                    if chunk.endIndex < rest.endIndex,
                        let space = chunk.suffix(96).lastIndex(where: \.isWhitespace)
                    {
                        chunk = rest[...space]
                    }
                    let length = chunk.utf16.count
                    if chunk.contains(where: { !$0.isWhitespace }) {
                        guard found.count < 4096 else { break }
                        found.append(
                            Line(
                                number: number, range: NSRange(location: location, length: length),
                                text: String(chunk), facts: PassageFacts.extract(String(chunk))))
                    }
                    location += length
                    rest = rest[chunk.endIndex...]
                }
                if !rest.isEmpty { truncated = true }
            }
            lines = found
            var incomplete = truncated || start < raw.length
            var references = [Link]()
            if !diagram && source.contains("[") {
                if let parsed = try? AttributedString(
                    markdown: source, options: .init(appliesSourcePositionAttributes: true))
                {
                    for run in parsed.runs {
                        try Task.checkCancellation()
                        guard references.count < 1024 else {
                            incomplete = true
                            break
                        }
                        guard run.imageURL == nil, let line = run.markdownSourcePosition?.startLine,
                            line > (header?.sourceLineCount ?? 0)
                        else { continue }
                        if let url = run.link, url.scheme == nil, url.host == nil, url.query == nil,
                            !url.path.isEmpty, !url.path.hasPrefix("/"), !url.path.contains("\\"),
                            !url.path.contains(":")
                        {
                            references.append(
                                Link(
                                    line: line, target: url.path, fragment: url.fragment?.removingPercentEncoding,
                                    wiki: false))
                        } else if run.link == nil, run.inlinePresentationIntent?.contains(.code) != true,
                            run.presentationIntent?.components.contains(where: {
                                if case .codeBlock = $0.kind { return true }
                                return false
                            }) != true
                        {
                            let text = String(parsed[run.range].characters)
                            guard text.contains("[[") else { continue }
                            for match in text.matches(of: #/\[\[([^\[\]\n|#]+)(?:#([^\[\]\n|]+))?(?:\|[^\]\n]*)?\]\]/#)
                            {
                                guard references.count < 1024 else {
                                    incomplete = true
                                    break
                                }
                                references.append(
                                    Link(
                                        line: line, target: String(match.1), fragment: match.2.map(String.init),
                                        wiki: true))
                            }
                        }
                    }
                } else {
                    incomplete = true
                }
            }
            links = references
            partial = incomplete
        }
    }

    /// The changed lines of both versions matter when an author removes a term.
    static func impact(before: String, current: String) -> (focus: String, anchor: NSRange?) {
        let old = before as NSString
        let new = current as NSString
        let changes = SnapshotEdit.markdown(before: before, current: current)
        let focus = changes.flatMap { edit in
            [old.substring(with: edit.before), new.substring(with: edit.current)]
        }.joined(separator: "\n")
        // A single replacement has an exact current section even when the previous wording is gone.
        guard changes.count == 1, let edit = changes.first, edit.current.length > 0 else { return (focus, nil) }
        return (focus, edit.current)
    }

    static func scan(
        root: URL, document: URL, source: String, focus: String,
        focusRange: NSRange? = nil, previous: Self? = nil, limit: Int = 512
    ) throws -> Self {
        let context = AssistantRelatedContext(document: document, source: source, root: root, included: [document])
        return try scan(
            context, focus: focus, focusRange: focusRange, previous: previous, limit: limit,
            forAssistant: false)
    }

    /// The file chooser retains weak candidates for manual selection and excludes diagrams.
    /// Both surfaces use the same path resolution, lexical evidence and local semantic pass.
    static func scan(
        _ context: AssistantRelatedContext, focus: String?, focusRange: NSRange? = nil, previous: Self? = nil,
        limit: Int = 512, forAssistant: Bool, evidence: [String] = []
    ) throws -> Self {
        let (root, document, source) = (context.root, context.document, context.source)
        guard AssistantProjectSearch.canSuggest(in: root), source.utf8.count <= 512 * 1024 else {
            throw CocoaError(.fileReadNoPermission)
        }
        let inventory = try RelatedPassageInventory.scan(context, limit: limit, includeDiagrams: !forAssistant)
        var pages = [URL: Page]()
        var partial = inventory.partial
        for file in inventory.documents {
            try Task.checkCancellation()
            if previous?.root == root, let cached = previous?.pages[file.file], cached.bytes == file.data {
                pages[file.file] = cached
            } else {
                pages[file.file] = try Page(file: file.file, bytes: file.data, source: file.text)
            }
            if pages[file.file]?.partial == true { partial = true }
        }
        let origin = try Page(file: document, bytes: Data(source.utf8), source: source)
        pages[document] = origin
        var paths = [String: URL]()
        var names = [String: Set<URL>]()
        for page in pages.values {
            let path = page.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            paths[path] = page.url
            let stem = (path as NSString).deletingPathExtension
            for label in [path, stem] {
                var parts = label.split(separator: "/")[...]
                while !parts.isEmpty {
                    names[parts.joined(separator: "/"), default: []].insert(page.url)
                    parts = parts.dropFirst()
                }
            }
            for alias in page.aliases { names[alias, default: []].insert(page.url) }
        }
        func targets(_ link: Link, from page: Page) -> Set<URL> {
            if link.wiki { return names[link.target] ?? [] }
            var parts = Array(page.url.deletingLastPathComponent().pathComponents.dropFirst(root.pathComponents.count))
            for piece in link.target.split(separator: "/") {
                if piece == "." { continue }
                if piece == ".." {
                    guard !parts.isEmpty else { return [] }
                    parts.removeLast()
                } else {
                    parts.append(String(piece))
                }
            }
            if let url = paths[parts.joined(separator: "/")] { return [url] }
            return []
        }
        var outward = [URL: Link]()
        var inbound = [URL: Link]()
        var ambiguous = Set<URL>()
        for page in pages.values {
            try Task.checkCancellation()
            for link in page.links {
                let hits = targets(link, from: page)
                if page.url == document {
                    if hits.count == 1, let hit = hits.first {
                        if outward[hit]?.fragment == nil { outward[hit] = link }
                    } else {
                        ambiguous.formUnion(hits)
                    }
                } else if hits.contains(document) {
                    if hits.count == 1 { inbound[page.url] = link } else { ambiguous.insert(page.url) }
                }
            }
        }
        var query = PassageQuery(
            source: source, subject: focus, range: focusRange, outline: origin.outline, evidence: evidence)
        var ranked = [Candidate]()
        let files = pages.keys.filter { $0 != document }.sorted { $0.path < $1.path }
        for file in files {
            guard let page = pages[file] else { continue }
            for line in page.lines {
                try Task.checkCancellation()
                query.graph.index(file: file, offset: line.range.location, text: line.text, facts: line.facts)
            }
        }
        // First establish the best explicit references, then look for unlinked passages.
        for direct in [true, false] {
            for file in files {
                try Task.checkCancellation()
                let out = outward[file]
                let back = inbound[file]
                guard (out != nil || back != nil) == direct, let page = pages[file], !page.lines.isEmpty else {
                    continue
                }
                let reason: RelatedPassage.Reason =
                    out != nil ? .linked : back != nil ? .backlink : ambiguous.contains(file) ? .ambiguous : .possible
                let fragment = out?.fragment.flatMap { page.outline.range(for: $0) }
                var candidate = Candidate(page: page, reason: reason)
                for (i, line) in page.lines.enumerated() {
                    if i.isMultiple(of: 32) { try Task.checkCancellation() }
                    let edge = query.graph.connection(file: file, offset: line.range.location)
                    var rank = query.rank(line.text, linked: direct, edge: edge)
                    if line.number == back?.line {
                        rank.score += rank.score >= 5 && rank.matchesFocus ? 10 : 1
                    }
                    if fragment?.location == line.range.location { rank.score += 40 }
                    candidate.consider(line, rank: rank, semantic: query.embeddings?.available == true)
                }
                candidate.orderSamples()
                ranked.append(candidate)
            }
            if direct {
                for file in ranked where file.score >= 10 {
                    if let line = file.best { query.corroborate(line.text) }
                }
            }
        }

        // Bound latency independently of file count. Cover different files before
        // revisiting the same one, with stable order for selection revalidation.
        var semantic = false
        var sampled = false
        if let embeddings = query.embeddings, embeddings.available {
            var budget = 96
            let order = ranked.indices.sorted { ranked[$0].priority > ranked[$1].priority }
            sampling: for offset in 0..<(ranked.map { $0.samples.count }.max() ?? 0) {
                for i in order where offset < ranked[i].samples.count {
                    guard budget > 0 else {
                        sampled = true
                        break sampling
                    }
                    budget -= 1
                    let (line, rank) = ranked[i].samples[offset]
                    guard let similarity = try embeddings.similarity(to: String(line.text.prefix(600))) else {
                        continue
                    }
                    semantic = true
                    ranked[i].refine(line, rank: rank, similarity: similarity)
                }
            }
        }
        var matches = ranked.compactMap { $0.match(keepUnmatched: forAssistant, graph: query.graph) }
        matches.sort { $0.score == $1.score ? $0.url.path < $1.url.path : $0.score > $1.score }
        return Self(
            matches: matches, partial: partial || origin.partial || query.partial, semantic: semantic, sampled: sampled,
            root: root, pages: pages)
    }

    private struct Candidate {
        let page: Page
        var reason: RelatedPassage.Reason
        var best: Line?
        var score = -1
        var samples = [(Line, PassageQuery.Rank)]()
        var priority: Int { samples.first?.1.score ?? 0 }

        mutating func consider(_ line: Line, rank: PassageQuery.Rank, semantic: Bool) {
            if rank.score > score {
                score = rank.score
                best = line
            }
            guard semantic, !rank.numericOverlapOnly, !line.text.hasPrefix("#"), !line.text.hasPrefix("|"),
                line.text.prefix(600).filter(\.isLetter).count >= 16
            else { return }
            samples.append((line, rank))
        }

        // Lead with corroborated evidence. Interleave the rest across the page
        // so an unlinked paragraph near the end is eligible even in long files.
        mutating func orderSamples() {
            guard samples.count > 1 else { return }
            samples.sort {
                let left = $0.1
                let right = $1.1
                if left.supportsTopic != right.supportsTopic { return left.supportsTopic }
                if left.score != right.score { return left.score > right.score }
                return $0.0.number < $1.0.number
            }
            let start = samples.firstIndex { $0.1.score == 0 && !$0.1.supportsTopic } ?? samples.count
            let count = samples.count - start
            guard count > 2 else { return }
            // Visit both ends and then the midpoint of each remaining interval.
            let original = samples
            samples.removeSubrange(start...)
            samples.append(original[start])
            samples.append(original[original.count - 1])
            var intervals = [(start + 1)..<(original.count - 1)]
            var index = 0
            while index < intervals.count && samples.count < 97 {
                let interval = intervals[index]
                index += 1
                let mid = interval.lowerBound + interval.count / 2
                samples.append(original[mid])
                if mid > interval.lowerBound { intervals.append(interval.lowerBound..<mid) }
                if mid + 1 < interval.upperBound { intervals.append((mid + 1)..<interval.upperBound) }
            }
        }

        mutating func refine(_ line: Line, rank: PassageQuery.Rank, similarity: Double) {
            let supported = rank.supportsTopic && rank.matchesFocus
            guard rank.score > 0 || similarity >= (supported ? 0.48 : 0.75) else { return }
            let refined = rank.score + Int((similarity * 12).rounded())
            guard refined > score else { return }
            score = refined
            best = line
            if reason == .possible || reason == .semantic { reason = rank.score == 0 ? .semantic : .possible }
        }

        func match(keepUnmatched: Bool, graph: PassageGraph) -> RelatedPassage? {
            guard let line = best else { return nil }
            let direct = reason == .linked || reason == .backlink
            let supported = direct || score >= 5
            guard keepUnmatched || supported || reason == .ambiguous else { return nil }
            let heading = page.outline.headingID(at: line.range.location).flatMap { id in
                page.outline.headings.first { $0.id == id }?.title
            }
            let status = page.status ?? ""
            let weight =
                ["accepted", "approved"].contains(status)
                ? 5 : ["draft", "superseded", "rejected"].contains(status) ? -6 : 0
            let total = score + (direct ? 5 : 0) + (score >= 5 ? weight : 0)
            return RelatedPassage(
                url: page.url, bytes: page.bytes, range: line.range, quote: line.text,
                heading: heading, metadata: page.metadata, reason: reason, score: supported ? max(1, total) : 0,
                evidence: graph.connection(file: page.url, offset: line.range.location)?.literal)
        }
    }
}
