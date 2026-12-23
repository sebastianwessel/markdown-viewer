import Foundation
import ReaderRendering

/// Sibling checklist items can refer to unrelated procedures even under
/// the same heading. Keep broad matches browseable, but require evidence
/// for the selected task before suggesting a passage for disclosure.
struct PassageTaskFocus {
    let lines: Set<Int>
    private let terms: Set<String>
    private let distinctive: Set<String>
    private let alternatives: [Set<String>]
    private let sequence: [String]
    private let identifiers: Set<String>
    private let pairs: Set<String>
    private let isQuestion: Bool

    init?(page: PassageLibrary.Page, range: NSRange?) {
        guard let range, range.length > 0,
            let first = page.lines.firstIndex(where: { NSMaxRange($0.range) > range.location }),
            NSMaxRange(range) <= NSMaxRange(page.lines[first].range)
        else { return nil }
        // A question can stand alone or be a numbered or bulleted
        // instruction. Never depend on its language or a checked state.
        let marker = #/^( {0,3})(?:[-*+]|[0-9]{1,9}[.)])\s+(?:\[[ xX]\]\s+)?(.+)/#
        func question(_ value: String) -> String? {
            let body = value.trimmingCharacters(in: .whitespaces)
            guard let last = body.last, "?？؟。".contains(last) else { return nil }
            return body
        }
        let pin = page.lines[first]
        let task = pin.text.firstMatch(of: marker)
        guard let text = task.map({ String($0.2) }) ?? question(pin.text),
            pin.text.contains("[ ]") || range.length >= text.utf16.count
        else { return nil }
        let indent = task?.1.count ?? 0
        var scope = Set([pin.number])
        for line in page.lines.dropFirst(first + 1) {
            guard line.text.prefix(while: \.isWhitespace).count > indent,
                line.text.firstMatch(of: marker) == nil
            else { break }
            scope.insert(line.number)
        }
        // With no sibling question there is no competing scope to
        // isolate. Keep ordinary heading, compound and link evidence.
        if task == nil,
            !page.lines.contains(where: {
                $0.number != pin.number && (question($0.text) != nil || $0.text.firstMatch(of: marker) != nil)
            })
        {
            return nil
        }
        lines = scope
        let visible = Self.labelText(text)
        let words = PassageQuery.Words(visible).terms.filter { $0.contains(where: \.isLetter) }
        isQuestion = visible.last.map { "?？؟".contains($0) } == true
        terms = words
        sequence = Self.tokens(visible)
        identifiers = Self.keys(visible == text ? pin.facts : PassageFacts.extract(visible))
        pairs = PassageTopic.Field(visible).pairs
        var subject = words
        var competitors = [Set<String>]()
        for line in page.lines where line.number != pin.number {
            guard let peer = line.text.firstMatch(of: marker).map({ String($0.2) }) ?? question(line.text)
            else { continue }
            let other = PassageQuery.Words(Self.labelText(peer)).terms
            subject.subtract(other)
            // Nearby tasks may share vocabulary while describing different
            // steps. Keep the work per candidate bounded on long checklists.
            if competitors.count < 32, !other.isDisjoint(with: words) {
                competitors.append(other)
            }
            if subject.isEmpty && competitors.count == 32 { break }
        }
        distinctive = subject
        alternatives = competitors
    }

    // A filename in a Markdown destination is navigation evidence, not
    // an independent word in the question or the proposed answer.
    private static func labelText(_ text: String) -> String {
        guard text.contains("](") else { return text }
        return text.replacing(#/\[([^\]\n]*)\]\([^\)\n]*\)/#) { String($0.1) }
    }

    private static func keys(_ facts: [String]) -> Set<String> {
        Set(facts.filter { $0.contains("_") || ($0.contains("-") && $0.contains(where: \.isUppercase)) })
    }

    private static func codePrefix(_ word: String) -> Substring? {
        let prefix = word.prefix(while: \.isLetter)
        let digits = word.dropFirst(prefix.count)
        guard !prefix.isEmpty, !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        return prefix
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "_" }
            .prefix(80).map(String.init)
    }

    // Include short words and quantities when comparing parallel
    // instructions. Bag-of-words equality cannot distinguish A before B
    // from B before A. Use only consecutive pairs actually in the pin.
    private func phraseSupport(_ tokens: [String]) -> Set<Int> {
        guard sequence.count >= 2 else { return [] }
        let pairs = Set(zip(tokens, tokens.dropFirst()).map { $0 + " " + $1 })
        return Set(
            sequence.indices.dropFirst().filter { i in
                pairs.contains(sequence[i - 1] + " " + sequence[i])
            })
    }

    private struct Support {
        let terms: Set<String>
        let exact: Set<String>
        let phrases: Set<Int>
        let tokens: [String]
        let matchesOpening: Bool
    }

    // A pair of otherwise parallel rules can change both the group
    // named at the start and the outcome. Prefer the requested group
    // even when the outcome disagrees with the question.
    private func matchesOpening(_ tokens: [String]) -> Bool {
        let opening = tokens.prefix(3)
        guard opening.count == 3, opening.filter(terms.contains).count >= 2 else { return false }
        return sequence.indices.contains { sequence[$0...].starts(with: opening) }
    }

    // A phrase repeated verbatim may be just the name of the object.
    // Without a link, value, heading or a second piece of evidence,
    // leave that lead for inspection instead of offering to share it.
    private func nameOnly(_ evidence: Support, in item: RelatedPassage) -> Bool {
        guard isQuestion, item.reason == .possible, identifiers.isEmpty, pairs.isEmpty,
            evidence.exact.count >= 2, evidence.exact.count * 2 <= terms.count,
            evidence.exact == evidence.terms, !item.quote.contains(where: \.isNumber),
            terms.isDisjoint(with: PassageQuery.Words(item.heading ?? "").terms),
            let first = sequence.firstIndex(where: evidence.exact.contains),
            let last = sequence.lastIndex(where: evidence.exact.contains), first < last
        else { return false }
        let phrase = sequence[first...last]
        return evidence.tokens.indices.contains { evidence.tokens[$0...].starts(with: phrase) }
    }

    /// A stronger match for the same part of a task can displace an
    /// automatic check. Keep alternatives available for manual review.
    func preferSpecificEvidence(in matches: inout [RelatedPassage], direct: Set<URL>) {
        guard terms.count >= 3 || pairs.count >= 2 else { return }
        let candidates = matches.indices.filter {
            matches[$0].supportsTask && matches[$0].score >= 9 && matches[$0].reason != .ambiguous
                && matches[$0].isBodyEvidence
        }
        let strongest = candidates.sorted { matches[$0].score > matches[$1].score }.prefix(96)
        var support = [Int: Support]()
        for i in strongest {
            if Task.isCancelled { return }
            let body = Self.labelText(matches[i].quote)
            let tokens = Self.tokens(body)
            let exact = terms.intersection(PassageQuery.Words(body).terms)
            var shared = exact
            let field = PassageTopic.Field(body)
            // Include case and number inflections only as tie-breakers
            // for candidates that already passed the task gate.
            for word in terms where word.count >= 5 && !shared.contains(word) {
                if field.roots.contains(word) || field.roots.contains(String(word.dropLast()))
                    || field.terms.contains(where: {
                        $0.count >= 5 && word.hasPrefix($0) && word.count <= $0.count + 2
                            || word.count >= 7 && $0.count <= word.count + 2 && $0.hasPrefix(word.dropLast())
                    })
                {
                    shared.insert(word)
                }
            }
            if !pairs.isEmpty { shared.formUnion(pairs.intersection(field.pairs)) }
            // Include short mixed identifiers that the main word filter
            // deliberately ignores for general text.
            shared.formUnion(
                sequence.filter { word in
                    word.count < 4 && Self.codePrefix(word) != nil && tokens.contains(word)
                })

            if !shared.isEmpty {
                support[i] = Support(
                    terms: shared, exact: exact, phrases: phraseSupport(tokens), tokens: tokens,
                    matchesOpening: matchesOpening(tokens))
            }
        }
        for (i, evidence) in support {
            if support.count == 1, nameOnly(evidence, in: matches[i]) {
                matches[i].supportsTask = false
                continue
            }
            let (shared, weaker) = (evidence.terms, evidence.phrases)
            if support.contains(where: { j, candidate in
                guard i != j else { return false }
                let (other, stronger) = (candidate.terms, candidate.phrases)
                // Short equipment or version codes can identify otherwise
                // identical instructions. Only demote a different number
                // when another candidate explicitly carries the requested code.
                if other.subtracting(shared).contains(where: { token in
                    guard let prefix = Self.codePrefix(token) else { return false }
                    return evidence.tokens.contains { Self.codePrefix($0) == prefix }
                }) {
                    return true
                }
                // A direct link identifies the file. Still compare its
                // paragraphs with one another, including short labels.
                if matches[i].url != matches[j].url {
                    let addsQuantity =
                        matches[i].quote.contains(where: \.isNumber)
                        && !matches[j].quote.contains(where: \.isNumber)
                    return !addsQuantity && weaker.isSubset(of: stronger) && !direct.contains(matches[i].url)
                        && shared.count >= 2 && shared.isStrictSubset(of: other)
                }
                if shared.count == 1, let title = matches[i].heading,
                    !terms.isDisjoint(with: PassageQuery.Words(title).terms)
                {
                    return false
                }
                if shared.count <= 2 && weaker.isEmpty && identifiers.isEmpty && pairs.isEmpty
                    && other.count > 2 * shared.count && stronger.count >= 2 && shared.subtracting(other).count <= 1
                {
                    return true
                }
                if shared.isStrictSubset(of: other) { return true }
                // One competing qualifier does not outweigh several
                // independent matches to the same subject.
                if shared.count >= 2 && shared.subtracting(other).count == 1
                    && other.count > shared.count && !shared.isDisjoint(with: other)
                    && other.subtracting(shared).reduce(0, { $0 + $1.count }) > 2
                        * (shared.subtracting(other).first?.count ?? 0)
                {
                    return true
                }
                if shared == other {
                    guard weaker.isSubset(of: stronger) else { return false }
                    if evidence.exact.isStrictSubset(of: candidate.exact) { return true }
                    // One additional adjacent pair can preserve a short
                    // preposition that the term filter intentionally skips.
                    let additional = stronger.subtracting(weaker)
                    if additional.count == 1, let end = additional.first, shared.count >= 3, weaker.count >= 2 {
                        return sequence[end].count < 4 || sequence[end - 1].count < 4
                    }
                    return additional.count >= 2
                }
                if shared.count >= 5, shared.count == other.count, shared.subtracting(other).count == 1,
                    evidence.tokens.first == candidate.tokens.first, candidate.matchesOpening,
                    !evidence.matchesOpening
                {
                    return true
                }
                // Parallel instructions may each preserve a different
                // verb. Require both more distinct terms and more of the
                // actual word order, with substantial shared context.
                return shared.count >= 4 && other.count > shared.count
                    && shared.subtracting(other).count == 1 && stronger.count > weaker.count
            }) {
                matches[i].supportsTask = false
            }
        }
    }

    // Compound subjects can be preserved literally while an action
    // changes its prefix or grammatical ending. Require both signals.
    func hasCompoundEvidence(_ text: String) -> Bool {
        let words = PassageQuery.Words(text).terms
        let anchors = distinctive.intersection(words).filter { $0.count >= 9 }
        guard !anchors.isEmpty else { return false }
        return distinctive.subtracting(anchors).contains { word in
            guard word.count >= 6, word.allSatisfy(\.isLetter) else { return false }
            let stem = word.dropLast(2)
            return words.subtracting(anchors).contains {
                $0.count >= word.count && $0.count <= word.count + 3 && $0.contains(stem)
            }
        }
    }

    func supports(_ item: RelatedPassage, linked: Bool) -> Bool {
        let body = Self.labelText(item.quote)
        let keys = Self.keys(PassageFacts.extract(body))
        if !identifiers.isEmpty, !keys.isEmpty { return !keys.isDisjoint(with: identifiers) }
        let words = PassageQuery.Words(body).terms
        if linked && item.soleLinkedBody { return true }
        // A procedure aimed more specifically at another task stays in
        // the list. Only a clear match should become a sharing suggestion.
        let shared = terms.intersection(words)
        if !linked,
            alternatives.contains(where: {
                $0.intersection(words).count > shared.count && !$0.subtracting(terms).isDisjoint(with: words)
            })
        {
            return false
        }
        if !pairs.isEmpty, PassageTopic.Field(body).pairs.intersection(pairs).count >= 2 { return true }
        let heading = PassageQuery.Words(item.heading ?? "").terms
        let evidence = words.union(heading)
        let overlap = terms.intersection(evidence)
        // An explicit link can name a document with several independent
        // answers. A heading or repeated checklist prefix cannot choose
        // between its paragraphs. Require support in the text itself.
        guard !shared.isEmpty else { return false }
        if linked {
            return !distinctive.isDisjoint(with: evidence) || distinctive.isEmpty && shared.count >= 2
        }
        guard !distinctive.isDisjoint(with: words) else { return false }
        return overlap.count >= 2 || !identifiers.isDisjoint(with: evidence) || hasCompoundEvidence(body)
    }
}
