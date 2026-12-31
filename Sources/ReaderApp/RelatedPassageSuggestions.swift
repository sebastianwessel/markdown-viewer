import Foundation

extension RelatedPassageIndex {
    /// Keep the strongest matches, then include complementary evidence before
    /// asking the model to decide which passages apply. A single shared word
    /// (for example “timeout”) is insufficient to widen the scope.
    static func exploreRows(in rows: [RelatedPassage]) -> Set<Int> {
        guard let pin = rows.first, pin.reason == .selection, !pin.quote.isEmpty else { return [] }
        var shortlist = strongestRows(in: rows, pin: pin)
        let focus = PassageQuery.Words(String(decoding: pin.quote.utf8.prefix(8192), as: UTF8.self))
            .terms.filter { $0.contains(where: \.isLetter) }
        for index in rows.indices.dropFirst() {
            let item = rows[index]
            // Do not fill spare space with historical rules. A strong match
            // can still be useful, and the full local list remains available.
            guard index != shortlist.excluded, !shortlist.selected.contains(index), !item.isRetired,
                item.scopeEvidence != .manual,
                item.reason != .selection,
                item.reason != .ambiguous,
                item.url != pin.url, item.score > 0, item.range.length > 0, item.isBodyEvidence,
                !item.quote.contains("]("), !item.quote.contains("[[")
            else { continue }
            if item.scopeEvidence == .standard {
                guard item.supportsTask else { continue }
                let shared = focus.intersection(PassageQuery.Words(item.quote).terms)
                guard shared.count >= 2 || (item.reason == .semantic && item.score >= 9) else { continue }
            }
            shortlist.include(item, at: index)
        }
        return shortlist.finalSelection(in: rows)
    }

    /// The budget belongs to saved snapshots, not to the number of excerpts.
    /// Track ranges per file so unrelated files never need pairwise checks.
    private struct Shortlist {
        var selected = Set<Int>()
        var excluded: Int?
        var historical = [Int]()
        var remaining: Int
        var texts: Set<String>
        var snapshots = [URL: Data]()
        var ranges = [URL: IndexSet]()

        init(pin: RelatedPassage) {
            remaining = AssistantProject.maxBytes - pin.bytes.count
            texts = [normalized(pin.quote)]
        }

        // A strong archived copy must not consume the text key or byte
        // budget before a current match in the wider selection pass.
        mutating func finalSelection(in rows: [RelatedPassage]) -> Set<Int> {
            for i in historical { include(rows[i], at: i) }
            return selected
        }

        mutating func include(_ item: RelatedPassage, at index: Int) {
            guard item.range.location >= 0, item.range.length > 0,
                item.range.length <= item.bytes.count - item.range.location
            else { return }
            let range = item.range.location..<NSMaxRange(item.range)
            if let bytes = snapshots[item.url] {
                guard bytes == item.bytes, ranges[item.url]?.intersects(integersIn: range) != true else { return }
            } else if item.bytes.count > remaining {
                return
            }
            guard texts.insert(normalized(item.quote)).inserted else { return }
            if snapshots[item.url] == nil {
                snapshots[item.url] = item.bytes
                remaining -= item.bytes.count
            }
            ranges[item.url, default: []].insert(integersIn: range)
            selected.insert(index)
        }
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Return indices only. Ranking never extends the pinned quote, checks a
    /// box, reads a file or sends a request. Manual selection stays independent.
    static func suggestedRows(in rows: [RelatedPassage]) -> Set<Int> {
        guard let pin = rows.first, pin.reason == .selection, !pin.quote.isEmpty else { return [] }
        var shortlist = strongestRows(in: rows, pin: pin)
        return shortlist.finalSelection(in: rows)
    }

    private static func strongestRows(in rows: [RelatedPassage], pin: RelatedPassage) -> Shortlist {
        var result = Shortlist(pin: pin)
        // The list can hold hundreds of candidates. Tokenize the bounded
        // focus at most once and only when a shared measurement needs a check.
        let focus = String(decoding: pin.quote.utf8.prefix(8192), as: UTF8.self)
        lazy var terms = PassageQuery.Words(focus).terms
        func supportsSelection(_ item: RelatedPassage) -> Bool {
            guard item.supportsTask, item.isBodyEvidence else { return false }
            // Index paragraphs can score highly just because of link labels or
            // destinations. Multiple links need support in the surrounding prose.
            if item.quote.contains("[") {
                let links = #/!?\[[^\]\n]*\]\([^\)\n]*\)|\[\[[^\]\n]+\]\]/#
                if item.quote.matches(of: links).prefix(2).count == 2 {
                    let prose = item.quote.replacing(links, with: " ")
                    guard !terms.isDisjoint(with: PassageQuery.Words(prose).terms) else { return false }
                }
            }
            guard let evidence = item.evidence, evidence.first?.isNumber == true, focus.contains(evidence) else {
                return true
            }
            let shared = terms.intersection(PassageQuery.Words(item.quote).terms)
            return shared.contains { $0.contains(where: \.isLetter) && !evidence.lowercased().contains($0) }
        }
        let ranked = rows.indices.dropFirst().sorted {
            rows[$0].score == rows[$1].score ? $0 < $1 : rows[$0].score > rows[$1].score
        }
        let links = ranked.filter { rows[$0].reason == .linked }
        var fallback: Int?
        for i in ranked {
            let item = rows[i]
            guard item.url != pin.url, item.range.length > 0, item.score > 0, item.scopeEvidence != .manual else {
                continue
            }
            // A direct link contributes five points. Require independent
            // support, except for one nearby link to a single body passage.
            // Keep that fallback behind any better evidence.
            switch item.reason {
            case .selection, .ambiguous, .context: continue
            case .linked, .backlink:
                if item.score < 13 {
                    if links.count == 1, item.soleLinkedBody { fallback = i }
                    continue
                }
            case .possible: guard item.score >= 10 else { continue }
            case .semantic: guard item.score >= 9 else { continue }
            }
            guard supportsSelection(item) else { continue }
            if item.isRetired { result.historical.append(i) } else { result.include(item, at: i) }
        }
        if result.selected.isEmpty, result.historical.isEmpty, let fallback, supportsSelection(rows[fallback]) {
            result.include(rows[fallback], at: fallback)
        }

        // Disambiguate only when one source can settle a competing pair.
        // Conflicting guidance across multiple independent sources stays visible.
        if result.snapshots.count == 2, result.selected.count == 3 {
            let groups = Dictionary(grouping: result.selected) { rows[$0].url }
            if let pair = groups.values.first(where: { $0.count == 2 }),
                let context = result.selected.subtracting(pair).first,
                let weaker = competingRule(pair, in: rows, context: rows[context], focus: terms)
            {
                result.selected.remove(weaker)
                result.excluded = weaker
            }
        }
        return result
    }

    /// A first source can name the subject of a second question. If two
    /// rules otherwise match equally, prefer the one naming that same subject.
    /// Keep competing values for the same subject and independent questions.
    private static func competingRule(
        _ peers: [Int], in rows: [RelatedPassage], context: RelatedPassage, focus: Set<String>
    ) -> Int? {
        guard let a = peers.first, let b = peers.last,
            peers.allSatisfy({ rows[$0].reason == .possible || rows[$0].reason == .semantic }),
            rows[a].heading == rows[b].heading
        else { return nil }
        func words(_ row: RelatedPassage) -> [Substring] {
            row.quote.prefix(1024).lowercased().split { !$0.isLetter }
        }
        let left = words(rows[a])
        let right = words(rows[b])
        let common = Set(left).intersection(right)
        guard common.count >= 3, common.contains(where: { $0.count >= 5 }) else { return nil }
        func phrases(_ words: [Substring]) -> Set<String> {
            Set(
                zip(words, words.dropFirst()).compactMap { first, second in
                    guard first.count >= 3, second.count >= 3, !common.contains(first), !common.contains(second)
                    else { return nil }
                    return String(first) + " " + second
                })
        }
        guard
            ![left, right].contains(where: { rule in
                rule.contains { !common.contains($0) && focus.contains(String($0)) }
            })
        else { return nil }
        let subjects = phrases(words(context))
        let supportsLeft = !subjects.isDisjoint(with: phrases(left))
        let supportsRight = !subjects.isDisjoint(with: phrases(right))
        guard supportsLeft != supportsRight else { return nil }
        return supportsLeft ? b : a
    }
}
