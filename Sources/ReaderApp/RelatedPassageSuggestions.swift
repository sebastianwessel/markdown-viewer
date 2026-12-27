import Foundation

extension RelatedPassageIndex {
    /// Keep the strongest matches, then include complementary evidence before
    /// asking the model to decide which passages apply. A single shared word
    /// (for example “timeout”) is insufficient to widen the scope.
    static func exploreRows(in rows: [RelatedPassage]) -> Set<Int> {
        guard let pin = rows.first, pin.reason == .selection, !pin.quote.isEmpty else { return [] }
        let shortlist = strongestRows(in: rows)
        var chosen = shortlist.selected
        var files = Set<URL>()
        var remaining = AssistantProject.maxBytes - pin.bytes.count
        for index in chosen where files.insert(rows[index].url).inserted {
            remaining -= rows[index].bytes.count
        }
        let focus = PassageQuery.Words(String(decoding: pin.quote.utf8.prefix(8192), as: UTF8.self))
            .terms.filter { $0.contains(where: \.isLetter) }
        var seen = Set(chosen.map { normalized(rows[$0].quote) })
        seen.insert(normalized(pin.quote))
        for index in rows.indices.dropFirst() {
            if chosen.count + 1 >= AssistantProject.maxItems { break }
            let item = rows[index]
            // Do not fill spare space with historical rules. A strong match
            // can still be useful, and the full local list remains available.
            guard index != shortlist.excluded, !chosen.contains(index), !item.isRetired, item.scopeEvidence != .manual,
                item.reason != .selection,
                item.reason != .ambiguous,
                item.url != pin.url, item.score > 0, item.range.length > 0, item.isBodyEvidence,
                !item.quote.contains("]("), !item.quote.contains("[["),
                files.contains(item.url) || item.bytes.count <= remaining
            else { continue }
            if item.scopeEvidence == .standard {
                guard item.supportsTask else { continue }
                let shared = focus.intersection(PassageQuery.Words(item.quote).terms)
                guard shared.count >= 2 || (item.reason == .semantic && item.score >= 9) else { continue }
            }
            guard
                chosen.allSatisfy({
                    let other = rows[$0]
                    return item.url != other.url
                        || (item.bytes == other.bytes && NSIntersectionRange(item.range, other.range).length == 0)
                }), seen.insert(normalized(item.quote)).inserted
            else { continue }
            if files.insert(item.url).inserted { remaining -= item.bytes.count }
            chosen.insert(index)
        }
        return chosen
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// Return indices only. Ranking never extends the pinned quote, checks a
    /// box, reads a file or sends a request. Manual selection stays independent.
    static func suggestedRows(in rows: [RelatedPassage]) -> Set<Int> {
        strongestRows(in: rows).selected
    }

    private static func strongestRows(in rows: [RelatedPassage]) -> (selected: Set<Int>, excluded: Int?) {
        guard let pin = rows.first, pin.reason == .selection, !pin.quote.isEmpty else { return ([], nil) }
        var remaining = AssistantProject.maxBytes - pin.bytes.count
        guard remaining > 0 else { return ([], nil) }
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
        var seen = Set([normalized(pin.quote)])
        var documents = Set<URL>()
        var chosen = Set<Int>()
        let ranked = rows.indices.dropFirst().sorted {
            rows[$0].score == rows[$1].score ? $0 < $1 : rows[$0].score > rows[$1].score
        }
        let links = ranked.filter { rows[$0].reason == .linked }
        var fallback: Int?
        var additional = [Int]()
        for i in ranked {
            let item = rows[i]
            guard item.url != pin.url, item.range.length > 0, item.score > 0 else { continue }
            // A direct link contributes five points. Require independent
            // support, except for one nearby link to a single body passage.
            // Keep that fallback behind any better evidence.
            switch item.reason {
            case .selection, .ambiguous: continue
            case .linked, .backlink:
                if item.score < 13 {
                    if links.count == 1, item.soleLinkedBody { fallback = i }
                    continue
                }
            case .possible: guard item.score >= 10 else { continue }
            case .semantic: guard item.score >= 9 else { continue }
            }
            if documents.contains(item.url) {
                additional.append(i)
                continue
            }
            guard item.bytes.count <= remaining, supportsSelection(item),
                seen.insert(normalized(item.quote)).inserted
            else { continue }
            documents.insert(item.url)
            remaining -= item.bytes.count
            chosen.insert(i)
            if chosen.count == 3 { return (chosen, nil) }
        }
        if chosen.isEmpty, let fallback {
            let item = rows[fallback]
            if item.bytes.count <= remaining, supportsSelection(item), !seen.contains(normalized(item.quote)) {
                chosen.insert(fallback)
            }
        }
        for i in additional {
            let item = rows[i]
            guard
                chosen.allSatisfy({ index in
                    let other = rows[index]
                    return other.url != item.url
                        || (other.bytes == item.bytes && NSIntersectionRange(other.range, item.range).length == 0)
                }), supportsSelection(item), seen.insert(normalized(item.quote)).inserted
            else { continue }
            chosen.insert(i)
            if chosen.count == 3 { break }
        }
        // Only a second passage from the same document can be displaced.
        // Compare the final shortlist symmetrically, regardless of score order.
        if chosen.count == 3, documents.count == 2 {
            let groups = Dictionary(grouping: chosen) { rows[$0].url }
            if let pair = groups.values.first(where: { $0.count == 2 }),
                let context = chosen.subtracting(pair).first,
                let weaker = competingRule(pair, in: rows, context: rows[context], focus: terms)
            {
                return (chosen.subtracting([weaker]), weaker)
            }
        }
        return (chosen, nil)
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
