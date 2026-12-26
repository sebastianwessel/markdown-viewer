import Foundation
import ReaderRendering

/// Sparse passage neighborhoods. Relationships to a seed do not imply
/// relationships to each other. A shared landing page contributes no votes.
struct KnowledgeTopics {
    // A portable discussion accepts one source and up to eight supporting passages.
    private static let supportingPassages = 8

    private struct Entry {
        let passage: RelatedPassage
        let normalized: String
        let terms: Set<String>
        let pairs: Set<String>
        let triples: Set<String>
        let identifiers: Set<String>
        let task: String?
        let header: RelatedPassage?
        let technical: Bool
        let scopeIsKnown: Bool
        let rule: KnowledgeRule?
        var links: [RelatedPassage]

        init(
            passage: RelatedPassage, facts: [String], task: String?, links: [RelatedPassage],
            header: RelatedPassage?, technical: Bool, scope: AssistantClarity.SectionScope?
        ) {
            self.passage = passage
            self.task = task
            self.header = header
            self.technical = technical
            scopeIsKnown = scope != nil
            self.links = links
            let raw = task ?? passage.quote
            // Destinations and repeated path components are not subject words.
            let body =
                raw.contains("](")
                ? raw.replacing(#/\[([^\]]+)\]\([^)]*\)/#) { String($0.1) } : raw
            // Preserve operators, punctuation and units in the equality check.
            normalized = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            rule =
                task == nil && scope?.historical != true && (!technical || header != nil)
                ? KnowledgeRule(normalized, header: header?.quote, scope: scope?.values ?? [:]) : nil
            let words = PassageQuery.Words(body)
            terms = words.terms.filter { $0.contains(where: \.isLetter) }
            identifiers = Set(
                facts.filter {
                    $0.first?.isLetter == true
                        && ($0.contains("_") || ($0.contains("-") && $0.contains(where: \.isUppercase)))
                })
            let tokens = body.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "_" }
            if tokens.count < 4, body.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) {
                pairs = PassageTopic.Field(body).pairs
                triples = words.phrases
            } else {
                pairs = Set(
                    tokens.indices.dropFirst().compactMap { i -> String? in
                        let a = tokens[i - 1]
                        let b = tokens[i]
                        guard a.count >= 4, b.count >= 4, a.first?.isLetter == true, b.first?.isLetter == true else {
                            return nil
                        }
                        return String(a) + " " + String(b)
                    })
                triples = Set(tokens.indices.dropFirst(2).map { tokens[($0 - 2)...$0].joined(separator: " ") })
            }
        }

        var label: String {
            if task != nil {
                if let title = try? AttributedString(
                    markdown: normalized,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                {
                    return String(title.characters)
                }
                return normalized
            }
            return passage.heading ?? String(normalized.prefix(120))
        }

        var features: Set<String> { pairs.union(triples).union(identifiers).union(rule?.features ?? []) }

        /// A table row and its units must fit together. A long checklist
        /// can exhaust the local preview before we reach the next row.
        func appendEvidence(to rows: inout [RelatedPassage]) {
            guard rows.count < supportingPassages,
                !rows.contains(where: { $0.url == passage.url && $0.range == passage.range })
            else { return }
            if let header, !rows.contains(where: { $0.sameSource(as: header) }) {
                guard rows.count + 2 <= supportingPassages else { return }
                rows.append(header)
            }
            rows.append(passage)
        }

        /// A stronger claim than topical similarity. Only quote values for the
        /// same instruction and scope, with all other source text intact.
        func conflictingValues(with other: Entry) -> (source: String, peer: String)? {
            guard scopeIsKnown, other.scopeIsKnown, KnowledgeRule.compatibleHeadings([passage, other.passage]),
                let context = rule?.numericContext,
                context == other.rule?.numericContext,
                let pair = KnowledgeRule.alternatives(in: [passage.quote, other.passage.quote], requireSameFrame: true)
            else { return nil }
            return (pair[0], pair[1])
        }

        func relation(to other: Entry) -> (KnowledgeIndex.Kind, Int)? {
            let overlap = terms.intersection(other.terms)
            let identifier = !identifiers.isDisjoint(with: other.identifiers)
            let common = triples.intersection(other.triples).count
            let pair = !pairs.isDisjoint(with: other.pairs)
            let sameTitle = passage.heading != nil && passage.heading == other.passage.heading
            let distinct =
                pair
                && (sameTitle || task != nil || other.task != nil
                    || (overlap.count >= 4 && (common >= 1 || pairs.intersection(other.pairs).count >= 2)))
            let score = overlap.count + (identifier ? 10 : 0) + common * 2 + (sameTitle ? 2 : 0)
            if let rule, let peer = other.rule, rule.differs(from: peer) {
                return (.changedCopy, score)
            }
            if technical || other.technical {
                return identifier ? (.topic, score) : nil
            }
            if task == nil, other.task == nil {
                if normalized == other.normalized, normalized.count >= 32 { return (.repeated, score) }
                // A role added to an otherwise identical procedure changes who
                // can carry out the step. Merely sharing a prefix is insufficient.
                if rule == nil && other.rule == nil && common >= 2 {
                    let short = normalized.count < other.normalized.count ? normalized : other.normalized
                    let long = short == normalized ? other.normalized : normalized
                    let base = short.trimmingCharacters(in: CharacterSet(charactersIn: ".。"))
                    if long.hasPrefix(base),
                        long.dropFirst(base.count).firstMatch(
                            of: #/^ (?:as|by|als|par|comme|por|como|da|come|ως|από) \S/#) != nil
                    {
                        return (.changedCopy, score)
                    }
                }
            }
            guard
                identifier || distinct || (common >= 2 && overlap.count >= 4)
                    || (pair && pairs.intersection(other.pairs).count >= 3)
            else { return nil }
            return (.topic, score)
        }
    }

    private var entries = [Entry]()
    private var postings = [String: [Int]]()
    private var tokens = 0

    mutating func index(
        _ page: PassageLibrary.Page, links: [Int: [RelatedPassage]], review: inout KnowledgeIndex.Review
    ) throws {
        // Keep links to archived material navigable. A retired page should
        // not create a new maintenance task or supply a proposed correction.
        guard !page.isRetired else { return }
        var fence: (Character, Int)?
        var activeTask: Int?
        var comment = false
        let diagram = ReaderMedia.isMermaidFile(page.url)
        var header: RelatedPassage?
        var prior: PassageLibrary.Line?
        for line in page.lines {
            try Task.checkCancellation()
            guard entries.count < 16_384, tokens < 160_000 else {
                review.coverage.limited = true
                break
            }
            let body = line.text.trimmingCharacters(in: .whitespaces)
            defer { prior = line }
            if let (marker, count) = fence, body.prefix(while: { $0 == marker }).count >= count,
                body.drop(while: { $0 == marker }).isEmpty
            {
                fence = nil
                continue
            }
            if fence == nil, let first = body.first, first == "`" || first == "~",
                body.prefix(while: { $0 == first }).count >= 3
            {
                fence = (first, body.prefix(while: { $0 == first }).count)
                header = nil
                activeTask = nil
                continue
            }
            if comment || body.contains("<!--") {
                comment = !body.contains("-->")
                continue
            }
            if line.text.first?.isWhitespace != true { activeTask = nil }
            if !body.contains("|") || prior?.number != line.number - 1 { header = nil }
            if fence == nil, body.contains("|"), body.contains("-"),
                body.allSatisfy({ "|: -".contains($0) }), let prior,
                prior.number == line.number - 1, prior.text.contains("|")
            {
                header = page.excerpt(prior)
                continue
            }
            // An example can explain the same identifier as a current rule.
            // Keep the technical reference without promoting it to an instruction.
            let scope = page.instructionScope(at: line.range.location)
            let technical = fence != nil || header != nil || diagram || scope?.historical == true
            let linked = links[line.number] ?? []
            if let activeTask { entries[activeTask].links += linked }
            let passage = page.excerpt(line)
            let task = technical ? nil : line.text.firstMatch(of: #/^ {0,3}[-*+]\s+\[ \]\s+(.+)/#).map { String($0.1) }
            if task == nil, scope?.historical != true, !diagram, fence == nil,
                !line.text.hasPrefix("    "), !line.text.hasPrefix("\t"),
                KnowledgeRule.hasMissingValue(body, header: header?.quote)
            {
                review.record(.gap, body, passage, header.map { [$0] } ?? [])
            }
            // Keep explicit tasks, including short ones. Exclude headings,
            // tables of links and repeated navigation links from topic evidence.
            guard
                task != nil || (technical && !line.facts.isEmpty) || (header != nil && body.contains(where: \.isNumber))
                    || (passage.isBodyEvidence && (body.count >= 12 || body.contains(where: \.isNumber))
                        && !body.hasPrefix("|")
                        && !body.contains("[[") && !body.hasPrefix("![") && linked.count < 2
                        && body.firstMatch(of: #/^[-*+]\s+\[[xX]\]/#) == nil)
            else { continue }
            let entry = Entry(
                passage: passage, facts: line.facts, task: task, links: linked, header: header, technical: technical,
                scope: scope)
            let features = entry.features
            if features.isEmpty && task == nil { continue }
            if technical && entry.identifiers.isEmpty && entry.rule == nil { continue }
            tokens += features.count
            let index = entries.count
            if task != nil { activeTask = index }
            entries.append(entry)
            for key in features where postings[key, default: []].count <= 24 {
                postings[key, default: []].append(index)
            }
        }
    }

    /// Common words are dropped from the sparse search. Do not lose the
    /// one differing instruction in a library of otherwise identical copies.
    /// Group exact peers in one pass instead of comparing every pair.
    private func recordSharedRules(in review: inout KnowledgeIndex.Review) throws -> Set<Int> {
        var groups = [KnowledgeRule.NumericContext: [Int]]()
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            if let context = entry.rule?.numericContext { groups[context, default: []].append(index) }
        }
        var grouped = Set<Int>()
        for first in entries.indices {
            try Task.checkCancellation()
            guard let rule = entries[first].rule, let context = rule.numericContext,
                let copies = groups.removeValue(forKey: context), copies.count > 2,
                let alternate = copies.first(where: { entries[$0].rule.map(rule.differs) == true })
            else { continue }
            // Every group starts with opposing statements. This keeps both
            // alternatives visible, including when a discussion fills up.
            let conflict = entries[first].conflictingValues(with: entries[alternate])
            let peers = copies.filter { $0 != first && $0 != alternate }
            var remaining = peers[...]
            while !remaining.isEmpty {
                try Task.checkCancellation()
                let batch = remaining.prefix(Self.supportingPassages - 1)
                let rows = [entries[alternate].passage] + batch.map { entries[$0].passage }
                review.record(
                    .changedCopy, entries[first].label, entries[first].passage, rows, repeatedRule: context,
                    conflictingValues: conflict)
                remaining = remaining.dropFirst(batch.count)
            }
            grouped.formUnion(copies)
        }
        return grouped
    }

    mutating func gather(into review: inout KnowledgeIndex.Review) throws {
        let grouped = try recordSharedRules(in: &review)
        var used = Set<Int>()
        var comparisons = 0
        // Explicit checklist items are primary seeds. Reuse an existing task
        // rather than promoting each passage that refers to it separately.
        let order =
            entries.indices.filter { entries[$0].task != nil } + entries.indices.filter { entries[$0].task == nil }
        for i in order {
            try Task.checkCancellation()
            if review.issues.count >= KnowledgeIndex.Review.maximumIssues || comparisons >= 65_536 {
                review.coverage.limited = true
                break
            }
            let seed = entries[i]
            var candidates = Set<Int>()
            for key in seed.features {
                guard let ids = postings[key], ids.count <= 24 else { continue }
                candidates.formUnion(ids)
            }
            var matches = [(index: Int, kind: KnowledgeIndex.Kind, score: Int)]()
            // Shared roles and boilerplate recur under unrelated tasks.
            // A common phrase needs corroboration outside the common words.
            let commonPairs =
                seed.task == nil
                ? Set<String>()
                : seed.pairs.filter { pair in
                    guard let peers = postings[pair] else { return false }
                    return peers.count > 3 || peers.contains { $0 != i && entries[$0].task != nil }
                }
            let commonWords = Set(commonPairs.flatMap { $0.split(separator: " ").map(String.init) })
            for j in candidates.sorted() where i != j {
                if comparisons.isMultiple(of: 64) { try Task.checkCancellation() }
                comparisons += 1
                let other = entries[j]
                if grouped.contains(i), grouped.contains(j),
                    seed.rule?.numericContext == other.rule?.numericContext
                {
                    continue
                }
                guard other.task == nil,
                    let (kind, score) = seed.relation(to: other)
                else { continue }
                if !commonPairs.isEmpty && !commonPairs.isDisjoint(with: other.pairs),
                    seed.identifiers.isDisjoint(with: other.identifiers),
                    seed.terms.subtracting(commonWords).isDisjoint(with: other.terms),
                    seed.pairs.subtracting(commonPairs).isDisjoint(with: other.pairs)
                {
                    continue
                }
                matches.append((j, kind, score))
            }
            matches.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
            if seed.task != nil {
                var related = [RelatedPassage]()
                for link in seed.links where !related.contains(where: { $0.sameSource(as: link) }) {
                    if related.count == Self.supportingPassages { break }
                    related.append(link)
                }
                for match in matches {
                    if related.count == Self.supportingPassages { break }
                    entries[match.index].appendEvidence(to: &related)
                }
                review.record(.task, seed.label, seed.passage, related)
                continue
            }
            // Each group has a direct relation to its first member. A later
            // seed can still use previously covered passages as evidence for
            // another topic, without chaining the two groups together.
            let new = matches.filter { !used.contains($0.index) }
            if used.contains(i) && new.isEmpty { continue }
            guard !matches.isEmpty else { continue }
            let kind: KnowledgeIndex.Kind =
                matches.contains { $0.kind == .changedCopy }
                ? .changedCopy
                : matches.contains { $0.kind == .repeated } ? .repeated : .topic
            let related = matches.filter { $0.kind == kind }.prefix(Self.supportingPassages)
            guard !used.contains(i) || related.contains(where: { !used.contains($0.index) }) else { continue }
            used.insert(i)
            used.formUnion(related.map(\.index))
            var rows = [RelatedPassage]()
            if let header = seed.header { rows.append(header) }
            for match in related { entries[match.index].appendEvidence(to: &rows) }
            // Show the two competing statements in the list. Keep the table
            // headings as evidence, never as the other side of a difference.
            if kind == .changedCopy, let first = related.first,
                let index = rows.firstIndex(where: { $0.sameSource(as: entries[first.index].passage) }), index != 0
            {
                let counterpart = rows.remove(at: index)
                rows.insert(counterpart, at: 0)
            }
            var conflict: (source: String, peer: String)?
            var repeatedRule: KnowledgeRule.NumericContext?
            if kind == .changedCopy, let first = related.first,
                rows.first?.sameSource(as: entries[first.index].passage) == true
            {
                let peer = entries[first.index]
                conflict = seed.conflictingValues(with: peer)
                // A larger group can shrink to just these two statements.
                // Keep the rule identity even when no batching was necessary.
                if rows.count == 1, let context = seed.rule?.numericContext, context == peer.rule?.numericContext {
                    repeatedRule = context
                }
            }
            review.record(kind, seed.label, seed.passage, rows, repeatedRule: repeatedRule, conflictingValues: conflict)
        }
    }
}
