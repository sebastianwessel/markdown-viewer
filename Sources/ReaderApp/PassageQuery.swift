import Foundation
import NaturalLanguage
import ReaderRendering

/// Local ranking evidence. None of the context assembled here goes into an Assistant prompt.
struct PassageQuery {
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
        let numericOverlapOnly: Bool
        let matchesFocus: Bool
    }

    private let focus: Words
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

    init(source: String, subject: String?, range: NSRange?, outline: ReaderDraftOutline, evidence: [String]) {
        let selection = subject ?? source
        partial = subject != nil && selection.utf8.count > 8192
        let phrase = partial ? String(decoding: selection.utf8.prefix(8192), as: UTF8.self) : selection
        let words = Words(phrase)
        let quotes = evidence.prefix(12).filter { !$0.isEmpty && source.contains($0) }.map { String($0.prefix(300)) }
        cited = Words(quotes.joined(separator: " ")).terms.intersection(words.terms)
        literals =
            subject == nil
            ? []
            : phrase.split(whereSeparator: \.isNewline).prefix(24).compactMap {
                let value = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return value.count >= 3 && value.contains(where: \.isLetter) ? value : nil
            }
        let raw = source as NSString
        var localFocus = words
        var context = phrase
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
        focus = localFocus
        line = subject == nil ? words : Words(context)
        graph = PassageGraph(subject: phrase, context: title + "\n" + context, section: nearby)
        section = Words(nearby)
        numeric = subject != nil && phrase.contains(where: \.isNumber)
        identifiersOnly = !words.terms.isEmpty && words.terms.allSatisfy { $0.contains("_") }
        let query = String((quotes.isEmpty ? title + " " + context : quotes.joined(separator: "\n")).prefix(600))
        embeddings =
            !identifiersOnly && !words.terms.isEmpty && query.filter(\.isLetter).count >= 16
            ? PassageEmbeddings(query: query) : nil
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

    func rank(_ text: String, linked: Bool, edge: PassageGraph.Edge?) -> Rank {
        let words = Words(text)
        let shared = words.terms.intersection(focus.terms)
        let common = words.terms.intersection(line.terms).filter { $0.contains(where: \.isLetter) }
        let identifier =
            edge?.identifier == true || shared.contains { $0.contains("_") && $0.contains(where: \.isLetter) }
        let literal = literals.contains {
            text.localizedCaseInsensitiveContains($0) && (linked || focus.terms.count > 1 || $0.count > 8)
        }
        let phrases = words.phrases.intersection(line.phrases)
        let adjacent =
            !identifiersOnly && !words.phrases.isDisjoint(with: section.phrases)
            && words.terms.intersection(section.terms).filter { $0.contains(where: \.isLetter) }.count >= 3
        let additional = !words.terms.isDisjoint(with: relatedTerms)
        let anchor = common.contains { $0.contains("-") || $0.contains("_") }
        let supportsTopic = additional || adjacent || anchor
        // A shared measurement can swamp sentence similarity. Require some independent
        // overlap outside the measurement, or an exact setting, before suggesting it.
        let measurement = numeric && shared.contains { $0.contains("%") }
        let unsupported =
            measurement && !linked && !anchor && !identifier
            && !line.terms.isSubset(of: focus.terms) && common.isSubset(of: focus.terms)
        var score = 0
        if !unsupported
            && (literal || identifier || common.count >= 3 || (linked && !shared.isEmpty)
                || shared.intersection(cited).count >= 2)
        {
            score =
                (literal ? 9 : 0) + (identifier ? 18 : 0) + min(12, common.count * 2)
                + min(5, shared.count * 2) + (measurement ? 16 : 0)
                + min(9, phrases.count * 3) + min(48, shared.intersection(cited).count * 6)
        }
        if adjacent && !unsupported { score = max(score, 18) }
        if score > 0, let edge { score += edge.weight }
        return Rank(
            score: score, supportsTopic: supportsTopic, numericOverlapOnly: unsupported,
            matchesFocus: !shared.isEmpty)
    }
}
