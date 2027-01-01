import Foundation
import NaturalLanguage
import ReaderRendering
import Synchronization

/// Local ranking evidence. None of the context assembled here goes into an Assistant prompt.
struct PassageQuery {
    /// Only a small prefix of each admitted page gets this storage. Different
    /// selections can share the immutable words, never the subject or score.
    final class Prepared: Sendable {
        private let text: String
        private let cache = Mutex<(Words, PassageTopic.Field?)?>(nil)

        init(_ text: String) { self.text = text }

        func features() -> (Words, PassageTopic.Field?) {
            cache.withLock { cached in
                if let cached { return cached }
                let result = (Words(text), text.hasPrefix("#") ? nil : PassageTopic.Field(text))
                // A cancelled language tokenizer may return a partial set.
                if !Task.isCancelled { cached = result }
                return result
            }
        }
    }

    struct Words {
        let terms: Set<String>
        let phrases: Set<String>

        init(_ text: String) {
            let lower = text.lowercased()
            var tokens = lower.split {
                !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "%" && $0 != "-"
            }.filter { $0.count >= 4 && $0.count <= 90 || $0.contains("%") }.map(String.init)
            // Whitespace alone doesn't delimit words in Japanese or Chinese.
            if lower.unicodeScalars.contains(where: {
                (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
            }) {
                let tokenizer = NLTokenizer(unit: .word)
                tokenizer.string = lower
                tokenizer.enumerateTokens(in: lower.startIndex..<lower.endIndex) { range, _ in
                    if lower[range].count > 1 { tokens.append(String(lower[range])) }
                    return !Task.isCancelled
                }
            }
            terms = Set(tokens)
            phrases = Set(tokens.indices.dropFirst(2).map { tokens[($0 - 2)...$0].joined(separator: " ") })
        }
    }

    struct Rank {
        var score: Int
        let supportsTopic: Bool
        let incidental: Bool
        let matchesFocus: Bool
        var secondary = false
        var terms = Set<String>()
    }

    /// Keep code-shaped names literal. The ordinary word index deliberately
    /// folds case and cannot distinguish two keys that differ by one letter.
    struct Identifiers {
        private var names = Set<String>()

        init(_ text: String, includePlainWords: Bool = false) {
            for match in text.matches(of: #/[\p{L}\p{M}\p{N}_]+(?:[.-][\p{L}\p{M}\p{N}_]+)*/#) {
                let name = match.0
                guard name.contains(where: \.isLetter),
                    includePlainWords || name.contains(where: { !$0.isLetter }) || name.contains(#/\p{Ll}\p{Lu}/#)
                else { continue }
                names.insert(String(name))
            }
        }

        var isEmpty: Bool { names.isEmpty }

        func contains(_ key: String) -> Bool { names.contains(key) }

        static func fieldName(in text: String) -> String? {
            guard text.contains(":") || text.contains("="),
                let field = text.prefixMatch(of: #/\s*(`?)([\p{L}\p{M}\p{N}_.-]+)\1\s*[:=](?![=>:])\s*\S/#)
            else { return nil }
            return String(field.2)
        }

        func definesField(in text: String) -> Bool {
            !isEmpty && Self.fieldName(in: text).map(contains) == true
        }
    }

    let identifiers: Identifiers
    let topic: PassageTopic?
    private let focus: Words
    private let termPair: String?
    private let line: Words
    private let section: Words
    private let cited: Set<String>
    private let literals: [String]
    private let numeric: Bool
    private let identifiersOnly: Bool
    let partial: Bool
    let embeddings: PassageEmbeddings?
    var graph: PassageGraph
    private var relatedTerms = Set<String>()

    init(
        source: String, subject: String?, range: NSRange?, outline: ReaderDraftOutline, evidence: [String],
        isolateTask: Bool = false, matchFields: Bool = false, useLanguageModels: Bool = true,
        embeddingProvider: LocalEmbeddingProvider = .apple
    ) {
        let selection = subject ?? source
        partial = subject != nil && selection.utf8.count > 8192
        let phrase = partial ? String(decoding: selection.utf8.prefix(8192), as: UTF8.self) : selection
        let words = Words(phrase)
        let keys = Identifiers(matchFields && subject != nil && !partial ? phrase : "")
        identifiers = keys
        let quotes = evidence.filter { !$0.isEmpty && source.contains($0) }.map { String($0.prefix(300)) }
        cited = Words(quotes.joined(separator: " ")).terms.intersection(words.terms)
        literals =
            subject == nil || keys.contains(phrase)
            ? []
            : phrase.split(whereSeparator: \.isNewline).prefix(24).compactMap {
                let value = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return value.count >= 3 && value.contains(where: \.isLetter) ? value : nil
            }
        let raw = source as NSString
        var localFocus = words
        var context = phrase
        var anchorInLine: NSRange?
        var nearby = ""
        var title = ""
        if let subject, !subject.isEmpty, !partial {
            // Recover a range only if it is unambiguous. Repeated selections have their own section.
            let span = range ?? Self.uniqueRange(of: subject, in: source)
            // The caller supplies the current source range for a selection or a single draft edit.
            // In the latter case the subject also contains the deleted text for lexical lookup.
            if let span, span.length > 0, Range(span, in: source) != nil {
                let containing = raw.lineRange(for: span)
                context = raw.substring(with: containing)
                anchorInLine = NSRange(location: span.location - containing.location, length: span.length)
                // Keep a selected fragment of an emphasized rule in context.
                // This expansion is local and never changes the quote or its source range.
                if subject.contains(where: \.isNumber), context.utf8.count <= 8192 {
                    let start = span.location - containing.location
                    for match in context.matches(of: #/\*\*([^*\n]+)\*\*/#) {
                        let inner = NSRange(match.1.startIndex..<match.1.endIndex, in: context)
                        if inner.location <= start && NSMaxRange(inner) >= start + span.length {
                            localFocus = Words(String(match.1))
                            break
                        }
                    }
                }
                if let id = outline.headingID(at: span.location), let heading = outline.range(for: id) {
                    title = raw.substring(with: heading)
                    let end =
                        outline.headings.lazy.compactMap { outline.range(for: $0.id)?.location }
                        .first { $0 > span.location } ?? raw.length
                    let start = min(containing.location, max(heading.location, containing.location - 2048))
                    let stop = min(end, NSMaxRange(containing) + 4096)
                    nearby = raw.substring(with: NSRange(start..<containing.location)) + "\n"
                    if stop > NSMaxRange(containing) {
                        nearby += raw.substring(with: NSRange(NSMaxRange(containing)..<stop))
                    }
                }
            }
        }
        if isolateTask { nearby = "" }
        focus = localFocus
        // A selected instruction can reduce to just two distinctive words after
        // quantities and short words are removed. A definition often preserves
        // that phrase verbatim even if it gives the unit in different wording.
        // Require an actual contiguous pair in both passages, never a loose bag
        // of words or a number shared by two unrelated instructions.
        if subject != nil, !partial, words.terms.count == 2, words.terms.allSatisfy({ $0.allSatisfy(\.isLetter) }) {
            let lower = phrase.lowercased()
            let pair = words.terms.sorted()
            termPair = [pair.joined(separator: " "), pair.reversed().joined(separator: " ")]
                .first { lower.contains($0) }
        } else {
            termPair = nil
        }
        line = subject == nil ? words : Words(context)
        graph = PassageGraph(
            subject: phrase, context: title + "\n" + context, section: nearby, useLanguageModels: useLanguageModels)
        section = Words(nearby)
        numeric = subject != nil && phrase.contains(where: \.isNumber)
        identifiersOnly = !words.terms.isEmpty && words.terms.allSatisfy { $0.contains("_") }
        topic =
            subject != nil && !partial && !identifiersOnly && !phrase.isEmpty
            ? PassageTopic(text: phrase, heading: title, identifiers: identifiers) : nil
        let query = Self.embeddingText(heading: title, context: context, anchor: anchorInLine, quotes: quotes)
        embeddings =
            useLanguageModels && !identifiersOnly && !words.terms.isEmpty && query.filter(\.isLetter).count >= 16
            ? PassageEmbeddings(query: query, provider: embeddingProvider) : nil
    }

    /// Keep a long heading or an unrelated opening sentence from using up
    /// the semantic input. This local choice never changes the shared excerpt.
    private static func embeddingText(heading: String, context: String, anchor: NSRange?, quotes: [String]) -> String {
        let limit = 600
        if !quotes.isEmpty { return String(quotes.joined(separator: "\n").prefix(limit)) }
        let title = heading + " "
        let line = String((title + context).prefix(limit))
        guard let anchor, title.utf16.count + NSMaxRange(anchor) > line.utf16.count,
            let range = Range(anchor, in: context)
        else { return line }
        let focus = context[range]
        let selected = (title + focus).prefix(limit + 1)
        return selected.count <= limit ? String(selected) : String(focus.prefix(limit))
    }

    private static func uniqueRange(of text: String, in source: String) -> NSRange? {
        guard let match = source.range(of: text, options: .literal),
            source[match.upperBound...].range(of: text, options: .literal) == nil
        else { return nil }
        return NSRange(match, in: source)
    }

    /// A directly connected instruction can supply alternative terminology. It cannot
    /// admit another file on its own or change which paths we read.
    mutating func corroborate(_ text: String) {
        let words = Words(text)
        guard words.terms.intersection(line.terms).count >= 2 else { return }
        relatedTerms.formUnion(words.terms.subtracting(line.terms).filter { $0.count >= 5 })
    }

    func rank(
        _ text: String, linked: Bool, edge: PassageGraph.Edge?, heading: PassageTopic.Field?,
        prepared: Prepared? = nil
    ) -> Rank {
        let features = prepared?.features()
        let words = features?.0 ?? Words(text)
        let shared = words.terms.intersection(focus.terms)
        let common = words.terms.intersection(line.terms).filter { $0.contains(where: \.isLetter) }
        let identifier =
            edge?.identifier == true || identifiers.definesField(in: text)
            || shared.contains { $0.contains("_") && $0.contains(where: \.isLetter) }
        let literal = literals.contains {
            text.localizedCaseInsensitiveContains($0) && (linked || focus.terms.count > 1 || $0.count > 8)
        }
        let exactPair = shared.count == 2 && termPair.map { text.lowercased().contains($0) } == true
        let phrases = words.phrases.intersection(line.phrases)
        let adjacent =
            !identifiersOnly && !words.phrases.isDisjoint(with: section.phrases)
            && words.terms.intersection(section.terms).filter { $0.contains(where: \.isLetter) }.count >= 3
        let additional = !words.terms.isDisjoint(with: relatedTerms)
        let anchor = common.contains { $0.contains("-") || $0.contains("_") }
        let contextual = text.hasPrefix("#") ? nil : topic?.compare(text, under: heading, prepared: features?.1)
        let supportsTopic = additional || adjacent || anchor || contextual?.supporting == true
        // A shared measurement can swamp sentence similarity. Require some independent
        // overlap outside the measurement, or an exact setting, before suggesting it.
        let measurement = numeric && shared.contains { $0.contains("%") }
        let unsupported =
            measurement && !linked && !anchor && !identifier
            && !line.terms.isSubset(of: focus.terms) && common.isSubset(of: focus.terms)
        var score = 0
        if !unsupported
            && (literal || identifier || exactPair || common.count >= 3 || (linked && !shared.isEmpty)
                || shared.intersection(cited).count >= 2)
        {
            score =
                (literal ? 9 : 0) + (identifier ? 18 : 0) + min(12, common.count * 2)
                + min(5, shared.count * 2) + (measurement ? 16 : 0)
                + min(9, phrases.count * 3) + min(48, shared.intersection(cited).count * 6)
        }
        if exactPair && !unsupported { score += 14 }
        if adjacent && !unsupported { score = max(score, 18) }
        if !unsupported, !measurement, contextual?.corroborated == true {
            score = max(10, score)
        }
        if score > 0, let edge { score += edge.weight }
        let differentScope =
            contextual?.differentScope == true && !literal && !identifier && !exactPair && !anchor && edge == nil
            && !adjacent && !additional
        if differentScope && score > 0 { score = linked ? 1 : 5 }
        return Rank(
            score: score, supportsTopic: supportsTopic, incidental: unsupported || differentScope,
            matchesFocus: !shared.isEmpty || contextual?.supporting == true, secondary: contextual?.secondary == true,
            terms: words.terms)
    }
}
