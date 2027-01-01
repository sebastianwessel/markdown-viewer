import Foundation

extension RelatedPassageIndex {
    static func exploreRows(in rows: [RelatedPassage]) -> Set<Int> {
        selection(in: rows, includeSupporting: true)
    }

    /// The narrower set is retained for local retrieval comparisons.
    static func suggestedRows(in rows: [RelatedPassage]) -> Set<Int> {
        selection(in: rows, includeSupporting: false)
    }

    /// Qualify a passage once, before spending any of the shared snapshot budget.
    /// Additional evidence cannot bypass source, link, or measurement checks.
    private static func selection(in rows: [RelatedPassage], includeSupporting: Bool) -> Set<Int> {
        guard let pin = rows.first, pin.reason == .selection, !pin.quote.isEmpty else { return [] }
        let focus = String(decoding: pin.quote.utf8.prefix(8192), as: UTF8.self)
        lazy var terms = PassageQuery.Words(focus).terms.filter { $0.contains(where: \.isLetter) }
        func eligible(_ item: RelatedPassage) -> Bool {
            guard item.url != pin.url, item.range.length > 0, item.score > 0, item.scopeEvidence != .manual,
                item.supportsTask || item.scopeEvidence == .complementary, item.isBodyEvidence
            else { return false }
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
            return shared.contains { !evidence.lowercased().contains($0) }
        }

        var primary = [Int]()
        var supporting = [Int]()
        var historical = [Int]()
        var fallback: Int?
        let singleLink = rows.lazy.filter { $0.reason == .linked }.prefix(2).count == 1
        for i in rows.indices.dropFirst() {
            let item = rows[i]
            let strong: Bool
            switch item.reason {
            case .selection, .ambiguous, .context: continue
            case .linked, .backlink: strong = item.score >= 13
            case .possible: strong = item.score >= 10
            case .semantic: strong = item.score >= 9
            }
            guard eligible(item) else { continue }
            if strong && item.supportsTask {
                if item.isRetired { historical.append(i) } else { primary.append(i) }
                continue
            }
            if singleLink, item.reason == .linked, item.soleLinkedBody, item.supportsTask {
                fallback = i
            }
            guard includeSupporting, !item.isRetired, !item.quote.contains("]("), !item.quote.contains("[[")
            else { continue }
            if item.scopeEvidence == .complementary
                || terms.intersection(PassageQuery.Words(item.quote).terms).count >= 2
            {
                supporting.append(i)
            }
        }

        func precedes(_ a: Int, _ b: Int) -> Bool {
            rows[a].score == rows[b].score ? a < b : rows[a].score > rows[b].score
        }
        var result = Shortlist(pin: pin)
        for i in primary.sorted(by: precedes) { result.include(rows[i], at: i) }
        if result.snapshots.count > 1 {
            result.selected.subtract(unrelatedSiblings(result.selected, in: rows, focus: terms))
        }
        if result.selected.isEmpty, historical.isEmpty, let fallback {
            if rows[fallback].isRetired {
                historical.append(fallback)
            } else {
                result.include(rows[fallback], at: fallback)
            }
        }
        for i in supporting { result.include(rows[i], at: i) }
        // Never let an archived copy consume a current quotation's budget.
        let original = normalized(pin.quote)
        for i in historical.sorted(by: precedes) where normalized(rows[i].quote) != original {
            result.include(rows[i], at: i)
        }
        return result.selected
    }

    /// The budget belongs to saved snapshots, not to the number of excerpts.
    /// Track ranges per file so unrelated files never need pairwise checks.
    private struct Shortlist {
        var selected = Set<Int>()
        var remaining: Int
        var texts: Set<String>
        var snapshots = [URL: Data]()
        var ranges = [URL: IndexSet]()

        init(pin: RelatedPassage) {
            remaining = AssistantProject.maxBytes - pin.bytes.count
            texts = pin.isRetired ? [] : [normalized(pin.quote)]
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

    /// Look for a leading subject named by a separate checked source. Only
    /// compare parallel statements in one section with the same following
    /// phrase. A repeated value or a shared verb is not subject evidence.
    private static func unrelatedSiblings(_ primary: Set<Int>, in rows: [RelatedPassage], focus: Set<String>) -> Set<
        Int
    > {
        struct Rule: Hashable {
            let file: URL
            let heading: String?
            let prefix: Substring?
            let predicate: String
        }
        let peers = primary.filter { rows[$0].reason == .possible || rows[$0].reason == .semantic }
        guard Set(peers.map { rows[$0].url }).count < peers.count else { return [] }
        var mentions = [String: Set<URL>]()
        var rules = [Rule: [Int: String]]()
        for i in primary {
            let row = rows[i]
            let words = row.quote.prefix(1024).lowercased().split { !$0.isLetter }
            let phrases = zip(words, words.dropFirst()).map { String($0) + " " + $1 }
            for phrase in phrases { mentions[phrase, default: []].insert(row.url) }
            guard row.reason == .possible || row.reason == .semantic else { continue }
            // Match a leading pair directly or after a shared introductory
            // word. Word length cannot tell an article from a short name.
            for start in 0...1 where phrases.indices.contains(start + 2) {
                let rule = Rule(
                    file: row.url, heading: row.heading, prefix: start == 0 ? nil : words.first,
                    predicate: phrases[start + 2])
                rules[rule, default: [:]][i] = phrases[start]
            }
        }
        var excluded = Set<Int>()
        for (rule, group) in rules where group.count > 1 {
            guard !group.values.contains(where: { $0.split(separator: " ").contains { focus.contains(String($0)) } })
            else { continue }
            let supported = group.filter { _, phrase in mentions[phrase]?.contains { $0 != rule.file } == true }
            if !supported.isEmpty { excluded.formUnion(group.keys.filter { supported[$0] == nil }) }
        }
        return excluded
    }
}
