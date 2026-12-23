import Foundation
import NaturalLanguage

/// Local evidence for finding a paragraph, never text to add to a prompt.
/// Treat a heading as an independent field. It can connect two descriptions
/// of the same subject, or expose a shared instruction in a different setting.
struct PassageTopic {
    struct Field {
        let terms: Set<String>
        let roots: Set<String>
        let pairs: Set<String>
        let stems: Set<String>
        let beginnings: Set<String>

        init(_ text: String) {
            var words = Set<String>()
            var pairs = Set<String>()
            for token in text.prefix(1024).lowercased().split(whereSeparator: { !$0.isLetter }) {
                if token.count >= 4, token.count <= 90 { words.insert(String(token)) }
                // Independent of the word segmenter's choice at compound boundaries.
                // Keep pairs containing a Han character, and Hangul word starts.
                if token.utf8.count > token.count {
                    var previous: Unicode.Scalar?
                    for scalar in token.unicodeScalars {
                        if let previous,
                            Self.han(previous) || Self.han(scalar)
                                || (previous == token.unicodeScalars.first && Self.hangul(previous))
                        {
                            pairs.insert(String(previous) + String(scalar))
                        }
                        previous = scalar
                    }
                }
            }
            terms = words
            beginnings = Set(words.lazy.filter { $0.count >= 5 }.map { String($0.prefix(5)) })
            stems = Set(words.lazy.filter { $0.count >= 6 }.map { String($0.dropLast()) })
            self.pairs = pairs
            // Permit short inflectional changes without treating every word
            // starting with the same few letters as the same concept.
            roots = Set(
                words.flatMap { word in
                    (0...min(2, word.count - 4)).map { String(word.dropLast($0)) }
                })
        }

        private static func han(_ scalar: Unicode.Scalar) -> Bool {
            (0x3400...0x9FFF).contains(scalar.value)
        }

        private static func hangul(_ scalar: Unicode.Scalar) -> Bool {
            (0xAC00...0xD7A3).contains(scalar.value)
        }

        // A compound in the body can carry a subject named by the source
        // heading. Require a second, independent match in the reverse direction.
        func compoundBridge(to body: Field, focus: Field, page: Field?) -> Bool {
            guard let page, !beginnings.isDisjoint(with: body.beginnings) else { return false }
            return page.terms.contains { word in
                word.count >= 5
                    && focus.beginnings.contains { $0.prefix(4) == word.prefix(4) && !beginnings.contains($0) }
            }
        }

        func overlaps(_ other: Field) -> Bool {
            !stems.isDisjoint(with: other.stems) || !pairs.isDisjoint(with: other.pairs)
                || terms.contains { $0.count >= 5 && other.roots.contains($0) }
                || other.terms.contains { $0.count >= 5 && roots.contains($0) }
        }
    }

    struct Evidence {
        let corroborated: Bool
        let supporting: Bool
        let differentScope: Bool
        let secondary: Bool
    }

    private let selection: String
    private let heading: String
    private let focus: Field
    private let title: Field
    private let scoped: Bool

    init(text: String, heading: String) {
        selection = String(text.prefix(1024))
        self.heading = String(heading.prefix(240))
        focus = Field(text)
        title = Field(heading)
        scoped = title.overlaps(focus)
    }

    // A close lexical match can be about a different object. For competing
    // documents, look for subject evidence beyond a repeated action. Apply
    // this only to a bounded shortlist and leave weaker matches accessible.
    func rerank(_ matches: inout [RelatedPassage], task: Bool = false) throws {
        guard focus.terms.count >= 4 || focus.pairs.count >= 2 else { return }
        let choices = matches.indices.filter {
            let item = matches[$0]
            return item.score >= 8 && item.reason != .ambiguous && item.isBodyEvidence
        }.sorted { matches[$0].score > matches[$1].score }.prefix(24)
        guard Set(choices.map { matches[$0].url }).count > 1,
            let language = NLLanguageRecognizer.dominantLanguage(for: selection)
        else { return }
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        let available = NLTagger.availableTagSchemes(for: .word, language: language)
        func subjects(_ text: String) -> [String] {
            guard !text.isEmpty else { return [] }
            guard available.contains(.lexicalClass) else { return Field(text).pairs.sorted() }
            tagger.string = text
            let range = text.startIndex..<text.endIndex
            tagger.setLanguage(language, range: range)
            var found = [String]()
            tagger.enumerateTags(
                in: range, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]
            ) { tag, span in
                if tag == .noun || tag == .adjective {
                    let token = tagger.tag(at: span.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
                    found.append((token ?? String(text[span])).lowercased())
                }
                return !Task.isCancelled
            }
            return found
        }
        let words = subjects(selection)
        let pin = Set(words)
        let context = Set(subjects(heading))
        let keys = PassageFacts.extract(selection).filter { $0.first?.isLetter == true }
        var support = [Int: Int]()
        var headingSupport = false
        for index in choices {
            try Task.checkCancellation()
            let item = matches[index]
            let text = Set(subjects(item.quote))
            let section = Set(subjects(String((item.heading ?? "").prefix(240))))
            let fromPin = pin.intersection(text)
            let fromTitle = context.subtracting(pin).intersection(text)
            let inSection = section.intersection(pin.union(context))
            let technical = keys.contains { item.quote.contains($0) }
            let primary = available.contains(.lexicalClass) && words.first.map(text.contains) == true
            // A title that independently identifies a subject is stronger
            // than a string of incidental nouns in a longer paragraph.
            let body = min(4, fromPin.count) + (primary ? 1 : 0)
            let compound = title.compoundBridge(to: Field(item.quote), focus: focus, page: Field(item.heading ?? ""))
            let titles = min(2, fromTitle.count + inSection.count + (compound ? 1 : 0))
            headingSupport = headingSupport || titles > 0
            support[index] = body + 4 * titles + (technical ? 6 : 0)
        }
        // When no document repeats the topic literally, look for agreement
        // on two independent heading words using installed language assets.
        // This only breaks ties between already supported results.
        if !headingSupport, title.beginnings.count >= 2, support.values.filter({ $0 >= 2 }).count >= 2,
            let model = NLEmbedding.wordEmbedding(for: language)
        {
            let topic = title.terms.filter { $0.count >= 5 && model.contains($0) }.sorted().prefix(6)
            for index in choices.prefix(8) where (support[index] ?? 0) >= 2 && topic.count >= 2 {
                try Task.checkCancellation()
                let item = matches[index]
                let text = (item.heading ?? "") + " " + item.quote
                var terms = Field(text).terms.filter { $0.count >= 5 && model.contains($0) }.sorted().prefix(24)
                var agreements = 0
                for word in topic {
                    guard
                        let best = terms.map({ ($0, model.distance(between: word, and: $0)) })
                            .min(by: { $0.1 < $1.1 }), best.1 < 1
                    else { continue }
                    terms.removeAll { $0 == best.0 }
                    agreements += 1
                    if agreements == 2 {
                        support[index, default: 0] += 5
                        break
                    }
                }
            }
        }
        guard let best = support.values.max(), best >= 2 else { return }
        for (index, count) in support {
            if count * 3 <= best * 2, matches[index].reason == .possible || matches[index].reason == .semantic {
                // A multi-part question can name separate actions. Matching
                // several words directly in the body can outweigh a title.
                if task, matches[index].reason == .possible {
                    let body = Field(matches[index].quote)
                    if focus.terms.intersection(body.terms).count >= 3
                        || focus.pairs.intersection(body.pairs).count >= 4
                    {
                        continue
                    }
                }
                matches[index].score = 6
            }
        }
    }

    func compare(_ text: String, under heading: Field?, prepared: Field? = nil) -> Evidence {
        let body = prepared ?? Field(text)
        let titleInBody = title.overlaps(body)
        let bridge = titleInBody || heading?.overlaps(focus) == true || heading?.overlaps(title) == true
        // Reciprocal title-to-body evidence allows verbs and their derived
        // nouns to differ in form. A common prefix alone never qualifies.
        let reciprocal = title.compoundBridge(to: body, focus: focus, page: heading)
        let shared = focus.terms.intersection(body.roots).union(body.terms.intersection(focus.roots))
        let exact = focus.terms.intersection(body.terms)
        let distinctive = shared.contains { $0.count >= 7 }
        let stems = focus.stems.intersection(body.stems)
        let pairs = focus.pairs.intersection(body.pairs).count
        let independent = shared.count >= 2 && distinctive && !exact.isEmpty
        // In a short phrase both words matter. Matching a single word
        // and the broad section topic is insufficient.
        let corroborated =
            pairs >= 2 || independent || reciprocal
            || (bridge && (pairs > 0 || focus.terms.count > 2 && (!shared.isEmpty || !stems.isEmpty)))
        // Scope words repeated in the pin and its heading but missing from
        // both fields of the result can indicate an overloaded term. Keep
        // the passage available for inspection rather than checking it.
        let differentScope =
            scoped && !bridge && heading?.terms.isEmpty == false && heading?.overlaps(title) != true
            && title.terms.isDisjoint(with: body.terms) && heading?.terms.isDisjoint(with: focus.terms) == true
            && exact.count >= 2 && focus.terms.count - exact.count >= 2
        return Evidence(
            corroborated: corroborated, supporting: shared.count >= 2 && distinctive || corroborated,
            differentScope: differentScope,
            secondary: exact.contains { $0.count >= 8 } || exact.count >= 2 && !stems.isEmpty
                || (heading.map { section in
                    !body.terms.isDisjoint(with: section.terms)
                        && section.terms.contains { word in
                            focus.terms.contains { $0.count >= 5 && word.count > $0.count && word.hasSuffix($0) }
                        }
                } ?? false))
    }
}
