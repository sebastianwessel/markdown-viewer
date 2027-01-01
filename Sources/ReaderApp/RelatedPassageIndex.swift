import Foundation
import ReaderRendering

struct RelatedPassage: Sendable {
    enum Reason: String, Sendable { case linked, backlink, possible, semantic, ambiguous, selection, context }
    let url: URL
    let bytes: Data
    let range: NSRange
    let quote: String
    let heading: String?
    let metadata: String
    let reason: Reason
    var score: Int
    var evidence: String? = nil
    var sourceLine: Int? = nil
    var soleLinkedBody = false
    var supportsTask = true
    var topicCorroborated = false
    enum ScopeEvidence: Sendable { case standard, complementary, manual }
    var scopeEvidence: ScopeEvidence = .standard
    var overlapsComment = false
    var isRetired = false

    func sameSource(as other: RelatedPassage) -> Bool {
        url == other.url && bytes == other.bytes && range == other.range && reason == other.reason
    }

    var current: Bool {
        ReaderFileData.matchesSingleLink(url, bytes: bytes)
    }

    /// Recheck Git admission and the exact saved bytes before visiting a result.
    func admitted(in root: URL) async -> Bool {
        let check = Task.detached(priority: .userInitiated) {
            let context = AssistantRelatedContext(document: url, source: "", root: root, included: [])
            return (try? context.admits([url], checkout: GitInspection.root(containing: root))) == true && current
        }
        return await withTaskCancellationHandler(operation: { await check.value }, onCancel: { check.cancel() })
    }
}

/// A snapshot of one granted folder. Each explicit lookup revalidates the bounded
/// inventory. Reuse parsing only for unchanged inputs, then resolve links again:
/// adding one file can make a previously unique wiki target ambiguous.
struct RelatedPassageIndex: Sendable {
    let matches: [RelatedPassage]
    var partial: Bool { coverage.partial }
    let semantic: Bool
    let sampled: Bool
    let coverage: KnowledgeCoverage
    let library: PassageLibrary
    let directory: PassageLibrary.Directory
    /// Positions to check for the selection of this search, counted from the
    /// selection itself. Prepared with the results to keep the list responsive.
    private(set) var suggestions: Set<Int>?
    private let origin: URL
    private let focusRange: NSRange?

    /// Project a folder finding onto the freshly admitted set. The caller
    /// keeps control over display order, never over access or source identity.
    func including(_ additional: [RelatedPassage]) -> Self {
        guard !additional.isEmpty else { return self }
        var rows = [RelatedPassage]()
        func overlaps(_ item: RelatedPassage) -> Bool {
            rows.contains { $0.url == item.url && NSIntersectionRange($0.range, item.range).length > 0 }
        }
        for item in additional {
            guard item.reason != .selection, item.reason != .ambiguous,
                !LegacyDiscussion.isRecord(item.url, bytes: item.bytes),
                let page = library.pages[item.url], page.bytes == item.bytes,
                item.range.location >= 0, item.range.length > 0, item.range.location < page.bytes.count,
                item.range.length <= page.bytes.count - item.range.location,
                item.url != origin || focusRange.map({ NSIntersectionRange($0, item.range).length == 0 }) == true,
                !overlaps(item), !matches.contains(where: { $0.url == item.url && $0.reason == .ambiguous }),
                let text = String(data: page.bytes, encoding: .utf8), let range = Range(item.range, in: text),
                text[range].utf8.elementsEqual(item.quote.utf8), item.current
            else { continue }
            // Preserve the fresh ranking and its scope checks when an
            // earlier folder result points to exactly the same evidence.
            let scored = matches.first { $0.url == item.url && $0.range == item.range && $0.bytes == item.bytes }
            var fresh = scored ?? item
            fresh.isRetired = page.isRetired
            rows.append(fresh)
        }
        guard !rows.isEmpty else { return self }
        let retained = matches.filter { !overlaps($0) }
        return Self(
            matches: rows + retained, semantic: semantic, sampled: sampled, coverage: coverage,
            library: library, directory: directory, origin: origin, focusRange: focusRange)
    }

    func suggesting(for selection: RelatedPassage) -> Self {
        var next = self
        next.suggestions = Self.exploreRows(in: [selection] + matches)
        return next
    }

    func selection(in document: URL, range: NSRange, text: String, bytes: Data) -> RelatedPassage {
        let origin = library.pages[document]
        let heading = origin?.heading(at: range.location)
        return RelatedPassage(
            url: document, bytes: bytes, range: range, quote: text, heading: heading,
            metadata: origin?.metadata ?? "", reason: .selection, score: 0, isRetired: origin?.isRetired ?? false)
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
        focusRange: NSRange? = nil, previous: PassageLibrary? = nil, limit: Int = .max, includeAdditional: Bool = false,
        impact: Bool = false, includeOrigin: Bool = false, embeddingProvider: LocalEmbeddingProvider = .apple
    ) throws -> Self {
        let context = AssistantRelatedContext(document: document, source: source, root: root, included: [document])
        return try scan(
            context, focus: focus, focusRange: focusRange, previous: previous, limit: limit,
            forAssistant: false, includeAdditional: includeAdditional, impact: impact, includeOrigin: includeOrigin,
            embeddingProvider: embeddingProvider)
    }

    /// The file chooser retains weak candidates for manual selection and excludes diagrams.
    /// Both surfaces use the same path resolution, lexical evidence and local semantic pass.
    static func scan(
        _ context: AssistantRelatedContext, focus: String?, focusRange: NSRange? = nil, previous: PassageLibrary? = nil,
        limit: Int = .max, forAssistant: Bool, evidence: [String] = [], includeAdditional: Bool = false,
        impact: Bool = false, includeOrigin: Bool = false, useLanguageModels: Bool = true,
        embeddingProvider: LocalEmbeddingProvider = .apple
    ) throws -> Self {
        let (root, document, source) = (context.root, context.document, context.source)
        guard AssistantProjectSearch.canSuggest(in: root), source.utf8.count <= 512 * 1024 else {
            throw CocoaError(.fileReadNoPermission)
        }
        let prior = previous?.root == root ? previous : nil
        let inventory = try RelatedPassageInventory.scan(
            context, limit: limit, includeDiagrams: !forAssistant, previous: prior?.documents ?? [])
        let origin: PassageLibrary.Page
        if let page = prior?.pages[document], page.bytes.elementsEqual(source.utf8) {
            origin = page
        } else {
            origin = try PassageLibrary.Page(file: document, bytes: Data(source.utf8), source: source)
        }
        let library = try PassageLibrary(
            root: root, documents: inventory.documents, coverage: inventory.coverage, previous: prior, overlay: origin)
        // Discussions link back to the pages under review. They are not independent
        // instructions or evidence. Keep an explicitly opened question as the origin.
        let pages = library.pages.filter { url, page in
            url == document || !LegacyDiscussion.isRecord(url, bytes: page.bytes)
        }
        let directory = PassageLibrary.Directory(library)
        var outward = [URL: PassageLibrary.Link]()
        let task = PassageTaskFocus(page: origin, range: focusRange)
        let localLines = task?.lines ?? origin.localLinkLines(near: focusRange)
        var localLinks = Set<URL>()
        var inbound = [URL: PassageLibrary.Link]()
        var ambiguous = Set<URL>()
        for page in pages.values {
            try Task.checkCancellation()
            for link in page.links {
                let hits = directory.targets(link, from: page)
                if page.url == document {
                    if hits.count == 1, let hit = hits.first {
                        if localLines.contains(link.line) {
                            if !localLinks.contains(hit) || outward[hit]?.fragment == nil { outward[hit] = link }
                            localLinks.insert(hit)
                        } else if outward[hit] == nil {
                            outward[hit] = link
                        }
                    } else {
                        ambiguous.formUnion(hits)
                    }
                } else if hits.contains(document) {
                    if hits.count == 1 { inbound[page.url] = link } else { ambiguous.insert(page.url) }
                }
            }
        }
        var query = PassageQuery(
            source: source, subject: focus, range: focusRange, outline: origin.outline, evidence: evidence,
            isolateTask: task != nil, matchFields: includeAdditional && !forAssistant && !impact,
            useLanguageModels: useLanguageModels, embeddingProvider: embeddingProvider)
        var ranked = [Candidate]()
        var reserve = [RelatedPassage]()
        func retain(_ line: PassageLibrary.Line, in page: PassageLibrary.Page, semantic: Bool) {
            var item = Candidate(page: page, reason: semantic ? .semantic : .possible)
            item.best = line
            item.score = 5
            guard var match = item.match(keepUnmatched: false, graph: query.graph), match.isBodyEvidence else { return }
            match.score = 5
            match.supportsTask = false
            reserve.append(match)
        }
        let files = pages.keys.filter { $0 != document }.sorted { $0.path < $1.path }
        for file in files where query.graph.hasAnchors {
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
                let linked = direct && (task == nil || localLinks.contains(file))
                let fragment =
                    linked
                    ? out?.fragment.flatMap { page.outline.heading(named: $0) }.flatMap {
                        page.outline.range(for: $0.id)
                    }
                    : nil
                var candidate = Candidate(
                    page: page, reason: reason, impact: impact, linkedNearPin: localLinks.contains(file))
                var heading: PassageTopic.Field?
                var headingIndex = 0
                for (i, line) in page.lines.enumerated() {
                    while query.topic != nil && headingIndex < page.outline.headings.count {
                        let item = page.outline.headings[headingIndex]
                        guard let start = page.outline.range(for: item.id)?.location, start <= line.range.location
                        else {
                            break
                        }
                        heading = PassageTopic.Field(item.title)
                        headingIndex += 1
                    }
                    if i.isMultiple(of: 32) { try Task.checkCancellation() }
                    let edge = query.graph.connection(file: file, offset: line.range.location)
                    var rank = query.rank(
                        line.text, linked: linked, edge: edge, heading: heading, prepared: line.prepared)
                    if !rank.incidental, line.number == back?.line {
                        rank.score += rank.score >= 5 && rank.matchesFocus ? 10 : 1
                    }
                    if fragment?.location == line.range.location {
                        rank.score += 40
                    } else if focus?.isEmpty == false, out != nil, fragment == nil, line.text.hasPrefix("#") {
                        // A file link identifies the page. A repeated title is weaker
                        // evidence for a selection than a matching passage on that page.
                        rank.score = 0
                    }
                    if includeAdditional, let task, !linked, reason == .possible,
                        !rank.incidental, rank.score == 0
                    {
                        if rank.secondary && task.hasCompoundEvidence(rank.terms) {
                            rank.score = 10
                        } else if rank.secondary || task.containsJoinedTerms(rank.terms) {
                            retain(line, in: page, semantic: false)
                        }
                    }
                    // Samples outlive this pass. Do not keep the words of every line.
                    rank.terms = []
                    candidate.consider(line, rank: rank, semantic: query.embeddings?.available == true)
                    if includeAdditional, rank.matchesFocus, !rank.incidental, rank.score >= 10,
                        !line.text.hasPrefix("#"), reason != .ambiguous
                    {
                        candidate.remember(line, score: rank.score)
                    }
                }
                candidate.orderSamples()
                ranked.append(candidate)
            }
            if direct {
                for file in ranked where file.score >= 10 && (task == nil || file.linkedNearPin) {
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
            // On tasks without lexical support, compare the selected
            // wording on its own. A generic page title can otherwise
            // dominate similarity across an entire list of questions.
            let isolated =
                includeAdditional && task != nil && !ranked.contains { $0.score >= 5 }
                ? focus.map { PassageEmbeddings(query: String($0.prefix(600)), provider: embeddingProvider) } : nil
            var nearest = [(page: PassageLibrary.Page, line: PassageLibrary.Line, score: Double)]()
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
                    if includeAdditional, task != nil, similarity >= 0.75, rank.score == 0,
                        ranked[i].reason == .possible || ranked[i].reason == .semantic
                    {
                        retain(line, in: ranked[i].page, semantic: true)
                    }
                    if let isolated, ranked[i].reason == .possible, rank.score == 0,
                        let score = try isolated.similarity(to: String(line.text.prefix(600)))
                    {
                        nearest.append((ranked[i].page, line, score))
                    }
                    ranked[i].refine(line, rank: rank, similarity: similarity)
                }
            }
            // When there is no lexical winner, a separated nearest
            // neighbour can be useful for inspection even below the
            // semantic admission threshold. It is never preselected.
            if !ranked.contains(where: { $0.score >= 5 }), nearest.count >= 2 {
                nearest.sort { $0.score > $1.score }
                let first = nearest[0]
                if first.score >= 0.6 && first.score - nearest[1].score >= 0.05 {
                    retain(first.line, in: first.page, semantic: true)
                }
            }
        }
        var matches = ranked.compactMap { $0.match(keepUnmatched: forAssistant, graph: query.graph) }
        matches.sort { $0.score == $1.score ? $0.url.path < $1.url.path : $0.score > $1.score }
        // Cover separate documents first. Reuse the same lexical pass for
        // additional evidence, without consuming more embedding budget.
        if includeAdditional {
            let extra = ranked.flatMap { $0.additionalMatches(graph: query.graph) }
            let original = matches.count
            matches += extra
            try query.topic?.rerank(
                &matches, task: task != nil, useLanguageModels: useLanguageModels, embeddingProvider: embeddingProvider)
            matches =
                matches.prefix(original).sorted {
                    $0.score == $1.score ? $0.url.path < $1.url.path : $0.score > $1.score
                }
                + matches.dropFirst(original).sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    if $0.url != $1.url { return $0.url.path < $1.url.path }
                    return $0.range.location < $1.range.location
                }
        }
        // The controller enables this only on a saved, current selection.
        // Never displace cross-file evidence or auto-share neighboring text.
        if includeOrigin, !forAssistant, let range = focusRange, range.length > 0, Range(range, in: source) != nil {
            let labels = try origin.contextLabels(for: range, in: source)
            var local = Candidate(page: origin, reason: .possible)
            let currentLine = (source as NSString).lineRange(for: range)
            for line in origin.lines {
                try Task.checkCancellation()
                guard NSIntersectionRange(line.range, currentLine).length == 0,
                    !line.text.hasPrefix("#"), !line.text.contains("](")
                else { continue }
                let rank = query.rank(line.text, linked: false, edge: nil, heading: nil)
                guard rank.matchesFocus, !rank.incidental, rank.score >= 10 else { continue }
                local.remember(line, score: rank.score)
            }
            matches += local.additionalMatches(graph: query.graph).filter { item in
                !labels.contains { NSIntersectionRange(item.range, $0.range).length > 0 }
            }
            matches.insert(contentsOf: labels, at: 0)
        }
        if let task {
            for i in matches.indices where matches[i].score > 0 {
                try Task.checkCancellation()
                let item = matches[i]
                matches[i].supportsTask = task.supports(item, linked: localLinks.contains(item.url))
            }
            task.preferSpecificEvidence(in: &matches, direct: localLinks)
            // Keep plausible secondary passages even when earlier paths fill
            // the list. Index each document's ranges and text only once.
            let rankedCount = matches.count
            if !reserve.isEmpty {
                var ranges = [URL: Set<NSRange>]()
                var quotes = [URL: Set<String>]()
                for item in matches {
                    ranges[item.url, default: []].insert(item.range)
                    quotes[item.url, default: []].insert(item.quote)
                }
                for item in reserve {
                    try Task.checkCancellation()
                    guard ranges[item.url, default: []].insert(item.range).inserted,
                        quotes[item.url, default: []].insert(item.quote).inserted
                    else { continue }
                    matches.append(item)
                }
            }
            if includeAdditional { task.assessComplements(in: &matches, origin: document) }
            let leads = matches.suffix(from: rankedCount)
            matches.removeSubrange(rankedCount...)
            matches += leads.filter { $0.scopeEvidence == .complementary }
            matches += leads.filter { $0.scopeEvidence != .complementary }
        }
        // An entire question can live in its own document. A shared
        // folder heading and one broad word are not sufficient evidence for
        // automatically sharing other documents in that folder.
        if task == nil, !query.partial, let focus, let end = focus.last,
            "?？؟".contains(end) || !query.identifiers.isEmpty
        {
            let terms = PassageQuery.Words(focus).terms
            let checkOverlap = "?？؟".contains(end) && terms.count >= 3 && PassageTopic.Field(focus).pairs.isEmpty
            if checkOverlap || !query.identifiers.isEmpty {
                for i in matches.indices where matches[i].reason == .possible && matches[i].score > 0 {
                    try Task.checkCancellation()
                    let item = matches[i]
                    if query.identifiers.definesField(in: item.quote) {
                        // A literal definition is strong evidence for this key, but
                        // a historical value alone should remain available for inspection.
                        if item.isRetired || item.heading != nil && !item.topicCorroborated {
                            matches[i].scopeEvidence = .manual
                        }
                    } else if checkOverlap, !item.topicCorroborated,
                        terms.intersection(PassageQuery.Words(item.quote).terms).count < 2,
                        query.topic?.hasReciprocalEvidence(in: item) != true
                    {
                        matches[i].supportsTask = false
                    }
                }
            }
        }
        var coverage = library.coverage
        if query.partial { coverage.limited = true }
        return Self(
            matches: matches, semantic: semantic, sampled: sampled, coverage: coverage,
            library: library, directory: directory, origin: document, focusRange: focusRange)
    }

    private struct Candidate {
        let page: PassageLibrary.Page
        var reason: RelatedPassage.Reason
        var impact = false
        var linkedNearPin = false
        var incidental = false
        var best: PassageLibrary.Line?
        var score = -1
        var samples = [(PassageLibrary.Line, PassageQuery.Rank)]()
        // A physical Markdown line can have multiple chunks. Keep its best
        // excerpt and deduplicate repeated text only after ranking all lines.
        var alternatives = [Int: (line: PassageLibrary.Line, score: Int)]()
        var priority: Int { samples.first?.1.score ?? 0 }

        mutating func remember(_ line: PassageLibrary.Line, score: Int) {
            guard score > (alternatives[line.number]?.score ?? -1) else { return }
            alternatives[line.number] = (line, score)
        }

        func additionalMatches(graph: PassageGraph) -> [RelatedPassage] {
            var seen = Set([best?.text].compactMap { $0 })
            return alternatives.values.sorted {
                $0.score == $1.score ? $0.line.number < $1.line.number : $0.score > $1.score
            }.compactMap { alternative in
                guard alternative.line.number != best?.number, seen.insert(alternative.line.text).inserted else {
                    return nil
                }
                var candidate = Candidate(page: page, reason: reason == .semantic ? .possible : reason, impact: impact)
                candidate.best = alternative.line
                candidate.score = alternative.score
                return candidate.match(keepUnmatched: false, graph: graph)
            }
        }

        mutating func consider(_ line: PassageLibrary.Line, rank: PassageQuery.Rank, semantic: Bool) {
            let bodyOverTitle =
                rank.score == score && best?.text.hasPrefix("#") == true
                && !line.text.hasPrefix("#") && reason == .linked
            if rank.score > score || bodyOverTitle {
                score = rank.score
                best = line
                incidental = rank.incidental
            }
            guard semantic, !rank.incidental, line.canSample else { return }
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

        mutating func refine(_ line: PassageLibrary.Line, rank: PassageQuery.Rank, similarity: Double) {
            let supported = rank.supportsTopic && rank.matchesFocus
            guard rank.score > 0 || similarity >= (supported ? 0.48 : 0.75) else { return }
            let refined = max(supported && rank.score == 0 ? 9 : 0, rank.score + Int((similarity * 12).rounded()))
            guard refined > score else { return }
            score = refined
            best = line
            incidental = false
            if reason == .possible || reason == .semantic { reason = rank.score == 0 ? .semantic : .possible }
        }

        func match(keepUnmatched: Bool, graph: PassageGraph) -> RelatedPassage? {
            guard let line = best else { return nil }
            let direct = reason == .linked || reason == .backlink
            let supported = direct || score >= 5
            guard keepUnmatched || supported || reason == .ambiguous else { return nil }
            let status = page.status ?? ""
            let weight: Int
            switch status {
            case _ where page.isRetired: weight = -6
            case "draft": weight = impact ? 4 : -6
            case "accepted", "approved": weight = impact ? 0 : 5
            default: weight = 0
            }
            let total = incidental ? 5 : score + (direct ? 5 : 0) + (score >= 5 ? weight : 0)
            var match = page.excerpt(line, reason: reason)
            match.score = supported ? max(1, total) : 0
            match.evidence = graph.connection(file: page.url, offset: line.range.location)?.literal
            if incidental { match.scopeEvidence = .manual }
            match.soleLinkedBody =
                !incidental && linkedNearPin && reason == .linked && !page.partial
                && page.lines.allSatisfy { $0.range == line.range || $0.text.hasPrefix("#") }
            return match
        }
    }
}

extension RelatedPassage {
    var isBodyEvidence: Bool {
        let body = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !overlapsComment, body != heading, body.contains(where: \.isLetter),
            !body.hasPrefix("#"), !body.hasPrefix("```"), !body.hasPrefix("~~~"), !body.hasPrefix("<!--"),
            !body.contains("[") || body.wholeMatch(of: #/(?:[-*+]\s+)?!?(?:\[[^\]]*\]\(.*\)|\[\[.*\]\])/#) == nil
        else { return false }
        return true
    }
}

extension PassageLibrary.Page {
    /// A file-level link alone is weak evidence. Keep it local to the
    /// selected section, or to adjacent nonblank lines in unheaded text.
    fileprivate func localLinkLines(near range: NSRange?) -> Set<Int> {
        guard !partial, !links.isEmpty, let range, range.length > 0,
            let first = lines.firstIndex(where: { NSMaxRange($0.range) > range.location }),
            let last = lines.lastIndex(where: { $0.range.location < NSMaxRange(range) }),
            first <= last
        else { return [] }
        let section = outline.headingID(at: range.location)
        guard section == outline.headingID(at: NSMaxRange(range) - 1) else { return [] }
        let candidates = Set(links.map(\.line))
        let nearby = max(0, first - 1)...min(lines.count - 1, last + 1)
        return Set(
            lines.indices.compactMap { index in
                let line = lines[index]
                guard candidates.contains(line.number), section != nil || nearby.contains(index),
                    outline.headingID(at: line.range.location) == section
                else { return nil }
                return line.number
            })
    }
}

extension RelatedPassageIndex {
    /// Reuse a displayed ranking only for that same immutable request. Recheck
    /// the namespace too, as new or removed documents may change link resolution.
    func stillAdmitted(for context: AssistantRelatedContext, range: NSRange?) throws -> Bool {
        guard library.root == context.root, origin == context.document, focusRange == range,
            library.pages[origin]?.bytes == Data(context.source.utf8)
        else { return false }
        let current = try RelatedPassageInventory.scan(
            context, limit: .max, includeDiagrams: true, previous: library.documents)
        return library.matches(current.documents)
    }
}
