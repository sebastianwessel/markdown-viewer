import Foundation
import ReaderRendering

/// Sibling checklist items can refer to unrelated procedures even under
/// the same heading. Keep broad matches browseable, but require evidence
/// for the selected task before suggesting a passage for disclosure.
struct PassageTaskFocus {
    let lines: Set<Int>
    private let terms: Set<String>
    private let distinctive: Set<String>
    private let alternatives: [String: [Set<String>]]
    private let sequence: [String]
    private let identifiers: Set<String>
    private let assetCodes: Set<String>
    private let hyphenatedDurations: [String: String]
    private let pairs: Set<String>
    private let isQuestion: Bool
    private let joinedTerms: Set<String>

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
        // The enclosing checkbox can locate the selected task. Its other
        // sentences must not add evidence to a partial selection.
        let local = NSRange(location: range.location - pin.range.location, length: range.length)
        guard local.location >= 0, let selected = Range(local, in: pin.text) else { return nil }
        let visible = Self.labelText(range.length < text.utf16.count ? String(pin.text[selected]) : text)
        let words = PassageQuery.Words(visible).terms.filter { $0.contains(where: \.isLetter) }
        isQuestion = visible.last.map { "?？؟".contains($0) } == true
        terms = words
        sequence = Self.tokens(visible)
        identifiers = Self.keys(visible == text ? pin.facts : PassageFacts.extract(visible))
        assetCodes = Self.assetCodes(in: visible)
        hyphenatedDurations = words.reduce(into: [:]) { values, term in
            if term.first?.isNumber == true, term.contains("-") {
                values[term] = PassageFacts.durationQualifier(term)
            }
        }
        pairs = PassageTopic.Field(visible).pairs
        var subject = words
        var competitors = [String: [Set<String>]]()
        for line in page.lines where line.number != pin.number {
            guard let peer = line.text.firstMatch(of: marker).map({ String($0.2) }) ?? question(line.text)
            else { continue }
            let other = PassageQuery.Words(Self.labelText(peer)).terms
            subject.subtract(other)
            // A stronger competing task must share a word absent from the
            // selection. Index those words once, including distant siblings.
            if !other.isDisjoint(with: words) {
                for term in other.subtracting(words) {
                    competitors[term, default: []].append(other)
                }
            }
        }
        distinctive = subject
        alternatives = competitors
        // Some writing systems join two subject words into one compound.
        // Generate lookups once for the bounded selection, never per document.
        var joined = Set<String>()
        // Keep original positions. Deleting short words first could join
        // unrelated nouns across a clause. Require the exact head word.
        for i in sequence.indices where subject.contains(sequence[i]) && sequence[i].count >= 5 {
            for j in sequence[..<i].indices.suffix(3) {
                let noun = sequence[j]
                guard noun.count >= 5, noun != sequence[i], noun.allSatisfy(\.isLetter) else { continue }
                if i == j + 1 { joined.insert(sequence[i] + noun) }
                joined.insert(sequence[i] + noun.dropLast())
            }
        }
        joinedTerms = joined
    }

    private func hasCloserTask(for words: Set<String>, than count: Int) -> Bool {
        guard words.count > count else { return false }
        return words.contains { term in
            alternatives[term]?.contains { $0.count > count && $0.intersection(words).count > count } == true
        }
    }

    func containsJoinedTerms(_ words: Set<String>) -> Bool {
        if !joinedTerms.isDisjoint(with: words) { return true }
        if !assetCodes.isDisjoint(with: words) { return true }
        guard !terms.isDisjoint(with: words) else { return false }
        return joinsSubject(in: words, shared: terms.intersection(words), covered: [])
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

    // Keep hyphenated codes intact. A short prefix and its numeric suffix
    // are not independent words, even next to unspaced text.
    private static func assetCodes(in text: String) -> Set<String> {
        guard text.contains("-") else { return [] }
        return Set(
            text.split { !$0.isASCII || (!$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-") }
                .filter { $0.wholeMatch(of: #/[A-Z]+-[0-9]+/#) != nil }
                .map { $0.lowercased() })
    }

    private static func codePrefix(_ word: String) -> Substring? {
        let prefix = word.prefix(while: \.isLetter)
        let digits = word.dropFirst(prefix.count)
        guard !prefix.isEmpty, !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        return prefix
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "_" }
            .map(String.init)
    }

    private func consecutivePairs(_ tokens: [String]) -> Set<String> {
        Set(zip(tokens, tokens.dropFirst()).map { $0 + " " + $1 })
    }

    // Include short words and quantities when comparing parallel
    // instructions. Bag-of-words equality cannot distinguish A before B
    // from B before A. Use only consecutive pairs actually in the pin.
    private func phraseSupport(_ pairs: Set<String>) -> Set<Int> {
        guard sequence.count >= 2 else { return [] }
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
        let subjectLength: Int
        let context: Set<String>
        let longestPhrase: Int
        let measures: Set<String>
        let spansClauses: Bool
        let extendsPhrase: Bool
        let inflectedPhraseEnds: [Int]
    }

    /// If one answer repeats both requested actions, it can outscore a
    /// separate instruction that shares a more specific condition with
    /// another answer. Preserve those complementary instructions together.
    private func sharedCondition(_ evidence: Support, _ other: Support) -> Int {
        guard !evidence.terms.isSubset(of: other.terms), !other.terms.isSubset(of: evidence.terms)
        else { return 0 }
        let prefix = zip(evidence.tokens, other.tokens).prefix { $0 == $1 }
        guard !prefix.isEmpty else { return 0 }
        let words = Set(prefix.map { $0.0 })
        guard !distinctive.isDisjoint(with: words) else { return 0 }
        let roots = words.filter { $0.count >= 5 }.map { String($0.dropLast()) }
        let common = evidence.terms.intersection(other.terms)
        return common.intersection(words.union(roots)).count >= 2 ? prefix.count : 0
    }

    /// Keep a second measurement when the qualifying subject is present
    /// in both passages. An additional compound in the leading passage
    /// can signal a different audience, so compare adjacent terms too.
    private func parallelRule(_ evidence: Support, _ other: Support) -> Bool {
        guard evidence.exact.count >= 2, !evidence.measures.isEmpty, !other.measures.isEmpty else { return false }
        let common = evidence.exact.intersection(other.exact)
        // A shared checklist subject plus independent support from
        // this question can connect rules even if duration units differ.
        if !common.isSubset(of: distinctive), !common.isDisjoint(with: distinctive),
            evidence.terms.count >= 3,
            evidence.measures.contains(where: { PassageFacts.durationSymbol($0) != nil }),
            other.measures.contains(where: { PassageFacts.durationSymbol($0) != nil })
        {
            return true
        }
        guard !evidence.measures.isDisjoint(with: other.measures) else { return false }
        // The first two words of a longer subject may identify a
        // different product. Respect an additional qualifying term
        // if another source matches it exactly.
        if evidence.inflectedPhraseEnds.contains(where: { end in
            end + 1 == sequence.count || !other.exact.contains(sequence[end + 1])
                || evidence.terms.contains(sequence[end + 1])
        }) {
            return true
        }
        if !assetCodes.isDisjoint(with: evidence.exact) { return true }
        if evidence.phrases.intersection(other.phrases).contains(where: { end in
            let a = sequence[end - 1]
            let b = sequence[end]
            return terms.contains(a) && terms.contains(b)
                && (distinctive.contains(a) || distinctive.contains(b))
                && !evidence.exact.subtracting([a, b]).isEmpty
        }) {
            return true
        }
        let missing = other.terms.subtracting(evidence.terms)
        // Do not disregard a complete qualifier that appears only in
        // the competing source, even if it has grammatical variants.
        let adjacent = zip(sequence, sequence.dropFirst())
        return evidence.exact == other.exact
            && !adjacent.contains { missing.contains($0) && missing.contains($1) }
    }

    /// Keep adjacent terms together across a change of ending. Require
    /// an exact anchor on one side and another, independent term.
    private func inflectedPhraseEnds(_ phrases: Set<String>, shared: Set<String>, exact: Set<String>) -> [Int] {
        guard !shared.isSubset(of: exact) else { return [] }
        return sequence.indices.dropFirst().filter { end in
            let (left, right) = (sequence[end - 1], sequence[end])
            guard shared.contains(left), shared.contains(right),
                !exact.subtracting([left, right]).isEmpty
            else { return false }
            if exact.contains(left), !exact.contains(right), terms.contains(right) {
                return phrases.contains(left + " " + right.dropLast())
            }
            if exact.contains(right), !exact.contains(left), terms.contains(left) {
                return phrases.contains(left.dropLast() + " " + right)
            }
            return false
        }
    }

    // A separate requested noun can complete an earlier compound in an
    // answer. Preserve it even if the full-text index ignored its length.
    private func extendsPhrase(_ tokens: [String], phrases: Set<Int>) -> Bool {
        guard let tail = sequence.last, !terms.contains(tail), tail.count >= 3 else { return false }
        return phrases.contains { index in
            let a = sequence[index - 1]
            let b = sequence[index]
            guard terms.contains(a), terms.contains(b), distinctive.contains(a) || distinctive.contains(b),
                tail != a, tail != b
            else { return false }
            return tokens.indices.contains { tokens[$0...].starts(with: [a, b, tail]) }
        }
    }

    private func spansClauses(_ field: PassageTopic.Field) -> Bool {
        guard !pairs.isEmpty, sequence.count > 1 else { return false }
        // Unspaced questions can repeat the subject across sentences while
        // asking for different actions. Look for independent matching pairs
        // in each of two clauses, not just the shared object name.
        var supported = false
        for clause in sequence {
            let overlap = PassageTopic.Field(clause).pairs.intersection(field.pairs)
            if overlap.count >= 2 {
                if supported { return true }
                supported = true
            }
        }
        return false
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
            let words = PassageQuery.Words(body).terms
            let exact = terms.intersection(words)
            var shared = exact
            let field = PassageTopic.Field(body)
            // Include case and number inflections only as tie-breakers
            // for candidates that already passed the task gate.
            for word in terms where word.count >= 5 && !shared.contains(word) {
                if field.roots.contains(word) || field.roots.contains(String(word.dropLast()))
                    || (word.count >= 8 && field.roots.contains(String(word.dropLast(2))))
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
                let adjacent = consecutivePairs(tokens)
                let phrases = phraseSupport(adjacent)
                support[i] = Support(
                    terms: shared, exact: exact, phrases: phrases, tokens: tokens,
                    matchesOpening: matchesOpening(tokens), subjectLength: openingSubjectLength(body),
                    context: words.subtracting(terms), longestPhrase: longestRun(in: field.pairs),
                    measures: PassageFacts.measurementLabels(body), spansClauses: spansClauses(field),
                    extendsPhrase: extendsPhrase(tokens, phrases: phrases),
                    inflectedPhraseEnds: inflectedPhraseEnds(adjacent, shared: shared, exact: exact))
            }
        }
        // An answer already dominated by a more specific one should not
        // displace independent supporting text or vote for another topic.
        let leading = support.filter { _, item in
            !support.values.contains { item.terms.isStrictSubset(of: $0.terms) }
        }
        var seen = Set<String>()
        var repeated = Set<String>()
        for item in leading.values {
            repeated.formUnion(seen.intersection(item.terms))
            seen.formUnion(item.terms)
        }
        let mixedScriptTerms = Set(sequence.filter { $0.allSatisfy(\.isASCII) && $0.contains(where: \.isLetter) })
        for (i, evidence) in support {
            if support.count == 1, nameOnly(evidence, in: matches[i]) {
                matches[i].supportsTask = false
                matches[i].scopeEvidence = .manual
                continue
            }
            let (shared, weaker) = (evidence.terms, evidence.phrases)
            lazy var conditionLength = leading.values.lazy.map { sharedCondition(evidence, $0) }.max() ?? 0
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
                    if evidence.extendsPhrase { return false }
                    if evidence.spansClauses, evidence.longestPhrase == candidate.longestPhrase { return false }
                    // A shared opening in unspaced text can identify the
                    // same subject even if only one answer repeats the verb.
                    if evidence.subjectLength > 0, evidence.subjectLength == candidate.subjectLength {
                        return false
                    }
                    // Two sources can state different limits for the same
                    // subject, even when only one repeats a term in the question.
                    if evidence.longestPhrase > 1, evidence.longestPhrase == candidate.longestPhrase,
                        matches[i].quote.contains(where: \.isNumber),
                        matches[j].quote.contains(where: \.isNumber),
                        evidence.context.intersection(candidate.context).count >= 2
                    {
                        return false
                    }
                    let addsQuantity =
                        matches[i].quote.contains(where: \.isNumber)
                        && !matches[j].quote.contains(where: \.isNumber)
                    guard !addsQuantity, !direct.contains(matches[i].url), shared.count >= 2,
                        shared.isStrictSubset(of: other)
                    else { return false }
                    if conditionLength > 0,
                        zip(evidence.tokens, candidate.tokens).prefix(while: { $0 == $1 }).count < conditionLength
                    {
                        return false
                    }
                    // Distinct product names can support a shared subject
                    // in script where word segmentation varies.
                    if !pairs.isEmpty, !shared.isDisjoint(with: pairs),
                        evidence.exact.intersection(candidate.exact).intersection(mixedScriptTerms).count >= 2
                    {
                        return false
                    }
                    // An unsegmented subject can be shortened. A matching
                    // opening plus two further shared words in the sources
                    // can distinguish a second step from an unrelated rule.
                    if evidence.subjectLength > 0, candidate.subjectLength > 0,
                        leading[j] == nil || evidence.context.intersection(candidate.context).count >= 2
                    {
                        return false
                    }
                    // A qualified phrase and another exact term support a
                    // second instruction. Keep safeguards for a more specific
                    // phrase or a qualifier corroborated across sources.
                    if evidence.exact.count >= 3, other.subtracting(shared).isDisjoint(with: repeated),
                        weaker.contains(where: {
                            let pair = [sequence[$0 - 1], sequence[$0]]
                            return pair.allSatisfy(terms.contains) && pair.contains(where: distinctive.contains)
                        }),
                        !stronger.subtracting(weaker).contains(where: {
                            terms.contains(sequence[$0 - 1]) && terms.contains(sequence[$0])
                        })
                    {
                        return false
                    }
                    if parallelRule(evidence, candidate) {
                        return false
                    }
                    if weaker.isSubset(of: stronger) { return true }
                    // Parallel instructions may start identically then name
                    // different purposes. Prefer the one explicitly requested.
                    let common = zip(evidence.tokens, candidate.tokens).prefix { $0 == $1 }
                    return common.filter { shared.contains($0.0) }.count >= 2
                        && candidate.tokens.dropFirst(common.count).first.map(terms.contains) == true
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
                matches[i].scopeEvidence = .manual
            }
        }
    }

    // Compare contiguous character pairs without assuming whitespace
    // separates words. A different modifier can change the subject.
    private func longestRun(in matched: Set<String>) -> Int {
        guard !pairs.isEmpty else { return 0 }
        var best = 0
        for word in sequence {
            var run = 0
            for (a, b) in zip(word, word.dropFirst()) {
                run = matched.contains(String(a) + String(b)) ? run + 1 : 0
                best = max(best, run)
            }
        }
        return best
    }

    private func openingSubjectLength(_ text: String) -> Int {
        guard !pairs.isEmpty, let opening = sequence.first else { return 0 }
        let prefix = String(zip(opening, text.lowercased()).prefix { $0 == $1 }.map { $0.0 })
        // The particle following a subject can change with its grammatical role.
        let scalars = prefix.unicodeScalars
        guard let last = scalars.lastIndex(where: PassageTopic.Field.han) else { return 0 }
        let subject = String(scalars[...last])
        return PassageTopic.Field(subject).pairs.count >= 2 ? subject.count : 0
    }

    // Two short words can qualify a longer noun. Recover a literal
    // compound only when another indexed word supports the same request.
    private func shortCompound(in body: String, shared: Set<String>) -> Bool {
        guard shared.count >= 2 else { return false }
        let tokens = Self.tokens(body)
        for end in sequence.indices.dropFirst(2) where shared.contains(sequence[end]) {
            let phrase = sequence[(end - 2)...end]
            guard phrase.dropLast().allSatisfy({ $0.count >= 3 && !terms.contains($0) }),
                !shared.subtracting(phrase).isEmpty,
                tokens.indices.contains(where: { tokens[$0...].starts(with: phrase) })
            else { continue }
            return true
        }
        return false
    }

    /// Weak results can complete a question without repeating it verbatim.
    /// Use only the original strong evidence as context, never chain from
    /// one weak result to another or promote a rejected competing rule.
    func assessComplements(in matches: inout [RelatedPassage], origin: URL) {
        guard !distinctive.isEmpty, identifiers.isEmpty else { return }
        let anchors = matches.filter {
            $0.url != origin && $0.score >= 10 && $0.supportsTask && $0.isBodyEvidence
                && !$0.isRetired && $0.reason != .ambiguous
        }
        let covered = Set(anchors.flatMap { terms.intersection(PassageQuery.Words($0.quote).terms) })
        let anchorTokens = Set(anchors.flatMap { Self.tokens($0.quote) })
        let titles = Set(anchors.compactMap(\.heading)).map(PassageTopic.Field.init)
        let opening = anchors.map { openingSubjectLength($0.quote) }.max() ?? 0
        let codes = Set(sequence.filter { Self.codePrefix($0) != nil })
        let focus = PassageTopic.Field(sequence.joined(separator: " "))
        var unanchored = [(index: Int, exact: Set<String>, variants: Set<String>)]()
        for i in matches.indices {
            if Task.isCancelled { return }
            let item = matches[i]
            guard item.url != origin, item.reason == .possible, item.isBodyEvidence,
                item.scopeEvidence != .manual, item.score > 0, !item.supportsTask || item.score < 10
            else { continue }
            matches[i].scopeEvidence = .manual
            let body = Self.labelText(item.quote)
            let words = PassageQuery.Words(body).terms
            let shared = terms.intersection(words)
            if !codes.isEmpty, !codes.isSubset(of: Self.tokens(body)) { continue }
            if !assetCodes.isEmpty {
                let other = Self.assetCodes(in: body)
                if !other.isEmpty {
                    if !assetCodes.isDisjoint(with: other), shared.count >= 2,
                        !hasCloserTask(for: words, than: shared.count)
                    {
                        matches[i].scopeEvidence = .complementary
                    }
                    continue
                }
            }
            if !hasCloserTask(for: words, than: shared.count),
                words.intersection(joinedTerms).contains(where: { token in
                    covered.intersection(distinctive).contains(where: { token.hasPrefix($0) })
                })
            {
                matches[i].scopeEvidence = .complementary
                continue
            }
            if pairs.isEmpty, !anchors.isEmpty,
                joinsSubject(in: words, shared: shared, covered: covered)
                    || (shortCompound(in: body, shared: shared) && !hasCloserTask(for: words, than: shared.count))
                    || (!shared.isEmpty
                        && completesPhrase(
                            in: body, shared: shared, covered: covered, anchorTokens: anchorTokens))
            {
                matches[i].scopeEvidence = .complementary
                continue
            }
            guard !distinctive.isDisjoint(with: shared),
                !hasCloserTask(for: words, than: shared.count)
            else { continue }
            if !pairs.isEmpty {
                if item.supportsTask
                    && (!shared.isSubset(of: covered) || (opening > 0 && openingSubjectLength(body) == opening))
                {
                    matches[i].scopeEvidence = .standard
                }
                continue
            }
            if item.supportsTask, !shared.isSubset(of: covered) {
                matches[i].scopeEvidence = .standard
                continue
            }
            let field = PassageTopic.Field(body)
            let independent = field.terms.subtracting(shared)
            let variants = distinctive.subtracting(shared).subtracting(covered).filter { word in
                guard word.count >= 6, word.allSatisfy(\.isLetter) else { return false }
                return independent.contains { token in
                    (token.hasSuffix(word) && token.count >= word.count + 4)
                        || token.dropLast() == word
                        || (word.hasPrefix(token) && word.count <= token.count + 2)
                }
            }
            // A heading that names the same subject can supply the noun
            // for a verb in the question. Require it in the new body too.
            let stems = independent.filter {
                $0.count >= 6 && focus.beginnings.contains(String($0.prefix(5)))
            }.map { String($0.dropLast()) }
            let bridge = titles.contains { title in
                !title.terms.isDisjoint(with: shared) && !title.stems.isDisjoint(with: stems)
            }
            if !anchors.isEmpty, !variants.isEmpty || bridge {
                matches[i].scopeEvidence = .complementary
            } else if anchors.isEmpty, !variants.isEmpty {
                unanchored.append((i, shared, variants))
            }
        }
        // Without a strong source, a word ending alone is insufficient.
        // Require independent passages that reinforce the same word and
        // contribute distinct parts of the question.
        // Repeated wording across many files is one test, not a pairwise
        // comparison between all copies. Only visit compatible variants.
        struct Pattern: Hashable {
            let exact: Set<String>
            let variants: Set<String>
        }
        let groups = Dictionary(grouping: unanchored) { Pattern(exact: $0.exact, variants: $0.variants) }
        var byVariant = [String: Set<Pattern>]()
        for pattern in groups.keys {
            for token in pattern.variants { byVariant[token, default: []].insert(pattern) }
        }
        var confirmed = Set<Pattern>()
        for left in groups.keys {
            if Task.isCancelled { return }
            for token in left.exact {
                guard let candidates = byVariant[token] else { continue }
                for right in candidates
                where !right.exact.isSubset(of: left.exact)
                    && !left.variants.isSubset(of: right.exact)
                {
                    confirmed.insert(left)
                    confirmed.insert(right)
                }
            }
        }
        for (pattern, items) in groups where confirmed.contains(pattern) {
            for item in items { matches[item.index].scopeEvidence = .complementary }
        }
    }

    // A compound word can contain both halves of a subject named
    // separately in the question. Require both complete roots and an
    // independent match to avoid sharing by an accidental substring.
    private func joinsSubject(in words: Set<String>, shared: Set<String>, covered: Set<String>) -> Bool {
        for token in words where token.count >= 8 && !shared.contains(token) {
            for prefix in terms where prefix.count >= 4 && token.hasPrefix(prefix) {
                let tail = String(token.dropFirst(prefix.count))
                guard tail.count >= 4 else { continue }
                let suffix = terms.contains(tail) ? tail : String(tail.dropLast())
                guard suffix != prefix, terms.contains(suffix),
                    !distinctive.isDisjoint(with: [prefix, suffix]) || !distinctive.isDisjoint(with: shared)
                else { continue }
                let independent = terms.subtracting([prefix, suffix]).subtracting(covered)
                if !shared.isDisjoint(with: independent) { return true }
                if independent.contains(where: { word in
                    word.count >= 6 && words.contains(String(word.dropLast()))
                }) {
                    return true
                }
                if words.contains(where: { word in
                    word != token && word.count >= 5 && independent.contains(String(word.dropLast()))
                }) {
                    return true
                }
            }
        }
        return false
    }

    // A second clause can repeat the subject from the first with different
    // endings. Keep short qualifiers in the phrase, e.g. a three-letter noun,
    // but do not promote an object name without another matching word.
    private func completesPhrase(in body: String, shared: Set<String>, covered: Set<String>, anchorTokens: Set<String>)
        -> Bool
    {
        let tokens = Self.tokens(body)
        let present = Set(tokens)
        // Preserve short qualifiers discarded by the full-text index.
        // Match an entire phrase and an independent term, not its name alone.
        if shared.count >= 2, !shared.isSubset(of: covered),
            phraseSupport(consecutivePairs(tokens)).contains(where: { index in
                let phrase = [sequence[index - 1], sequence[index]]
                return phrase.allSatisfy { $0.count >= 3 }
                    && phrase.contains { $0.count == 3 && !anchorTokens.contains($0) }
                    && phrase.contains(where: terms.contains) && !shared.subtracting(phrase).isEmpty
            })
        {
            return true
        }
        let variants = terms.subtracting(present).filter { word in
            word.count >= 5 && present.contains(String(word.dropLast()))
        }
        // Inflection may add an ending to both words in a subject.
        // Also require new exact evidence, independent of that phrase.
        if !shared.isSubset(of: covered) {
            let expanded = tokens.map { token -> String in
                let base = String(token.dropLast())
                return token.count >= 5 && terms.contains(base) ? base : token
            }
            if phraseSupport(consecutivePairs(expanded)).contains(where: { i in
                [sequence[i - 1], sequence[i]].allSatisfy { terms.contains($0) && !present.contains($0) }
            }) {
                return true
            }
        }
        let supported = shared.union(variants)
        guard !variants.isEmpty,
            !shared.isDisjoint(with: covered) || !shared.isDisjoint(with: distinctive),
            !hasCloserTask(for: present, than: supported.count)
        else { return false }
        let normalized = tokens.map { token in
            sequence.first { variants.contains($0) && $0.dropLast() == token } ?? token
        }
        return phraseSupport(consecutivePairs(normalized)).contains { i in
            let pair = [sequence[i - 1], sequence[i]]
            // The broad term index omits short words, even when they
            // distinguish two otherwise identical objects in a phrase.
            let newEvidence = !supported.isSubset(of: covered) || !Set(pair).isSubset(of: terms)
            return newEvidence && pair.allSatisfy { $0.count >= 3 } && !variants.isDisjoint(with: pair)
                && !supported.subtracting(pair).isEmpty
        }
    }

    // Compound subjects can be preserved literally while an action
    // changes its prefix or grammatical ending. Require both signals.
    func hasCompoundEvidence(_ words: Set<String>) -> Bool {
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
        if !linked, !assetCodes.isEmpty {
            let other = Self.assetCodes(in: body)
            if !other.isEmpty, assetCodes.isDisjoint(with: other) { return false }
        }
        let keys = Self.keys(PassageFacts.extract(body))
        if !identifiers.isEmpty, !keys.isEmpty { return !keys.isDisjoint(with: identifiers) }
        let words = PassageQuery.Words(body).terms
        if linked && item.soleLinkedBody { return true }
        // A procedure aimed more specifically at another task stays in
        // the list. Only a clear match should become a sharing suggestion.
        var shared = terms.intersection(words)
        // Compare sibling tasks using the same evidence for grammatical
        // variants. A different verb ending must not transfer a rule to
        // another task just because its nouns coincide.
        // A measured qualifier can join two forms of a request only
        // alongside an independent subject and inflected action.
        if !linked, !shared.isEmpty, !hyphenatedDurations.isEmpty,
            PassageFacts.mentionsAny(Set(hyphenatedDurations.filter { !shared.contains($0.key) }.values), in: body)
        {
            let roots = PassageTopic.Field(body).roots
            let forms = distinctive.subtracting(shared).intersection(roots)
            if !forms.isEmpty, !hasCloserTask(for: words, than: shared.count + forms.count) { return true }
        }
        if !linked, shared.count >= 2, !alternatives.isEmpty {
            let roots = PassageTopic.Field(body).roots
            for term in distinctive.subtracting(shared)
            where term.count >= 8 && roots.contains(String(term.dropLast(2))) {
                shared.insert(term)
            }
        }
        if !linked, hasCloserTask(for: words, than: shared.count) {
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
        guard !distinctive.isDisjoint(with: shared) else { return false }
        return overlap.count >= 2 || !identifiers.isDisjoint(with: evidence) || hasCompoundEvidence(words)
    }
}
