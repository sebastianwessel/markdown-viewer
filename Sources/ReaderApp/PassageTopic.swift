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
            roots = Set(words.flatMap(Self.shortForms))
        }

        fileprivate static func shortForms(_ word: String) -> [String] {
            let length = word.count
            guard length >= 4 else { return [] }
            return (0...min(2, length - 4)).map { String(word.dropLast($0)) }
        }

        /// Preserve word order only for shortlisted passages. A bag of
        /// inflected terms can hide an exact phrase from the original question.
        fileprivate static func phrases(_ text: String) -> Set<String> {
            let words = text.prefix(1024).lowercased().split { !$0.isLetter }
                .filter { $0.count >= 4 && $0.count <= 90 }
            return Set(zip(words, words.dropFirst()).map { String($0) + " " + String($1) })
        }

        static func han(_ scalar: Unicode.Scalar) -> Bool {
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
    private let identifiers: PassageQuery.Identifiers

    init(text: String, heading: String, identifiers: PassageQuery.Identifiers = .init("")) {
        self.identifiers = identifiers
        selection = String(text.prefix(1024))
        self.heading = String(heading.prefix(240))
        focus = Field(text)
        title = Field(heading)
        scoped = title.overlaps(focus)
    }

    // A close lexical match can be about a different object. For competing
    // documents, look for subject evidence beyond a repeated action. Apply
    // this only to a bounded shortlist and leave weaker matches accessible.
    func rerank(
        _ matches: inout [RelatedPassage], task: Bool, useLanguageModels: Bool,
        embeddingProvider: LocalEmbeddingProvider = .apple
    ) throws {
        guard focus.terms.count >= 4 || focus.pairs.count >= 2 else { return }
        let choices = matches.indices.filter {
            let item = matches[$0]
            return item.score >= 8 && item.reason != .ambiguous && item.isBodyEvidence
        }.sorted { matches[$0].score > matches[$1].score }.prefix(24)
        guard Set(choices.map { matches[$0].url }).count > 1 else { return }
        let language = useLanguageModels ? NLLanguageRecognizer.dominantLanguage(for: selection) : nil
        let tagger = language.flatMap { language -> NLTagger? in
            guard NLTagger.availableTagSchemes(for: .word, language: language).contains(.lexicalClass) else {
                return nil
            }
            return NLTagger(tagSchemes: [.lexicalClass, .lemma])
        }
        var coordinated = false
        func taggedSubjects(_ text: String, isSelection: Bool = false) -> [String] {
            guard !text.isEmpty, let tagger, let language else { return [] }
            tagger.string = text
            let range = text.startIndex..<text.endIndex
            tagger.setLanguage(language, range: range)
            var found = [String]()
            tagger.enumerateTags(
                in: range, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]
            ) { tag, span in
                if isSelection, tag == .conjunction, !found.isEmpty { coordinated = true }
                if tag == .noun || tag == .adjective {
                    let token = tagger.tag(at: span.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
                    found.append((token ?? String(text[span])).lowercased())
                }
                return !Task.isCancelled
            }
            return found
        }
        // A machine without the language assets can still compare literal
        // words and character pairs. Use the same evidence for all fields,
        // without assigning grammatical importance to an arbitrary token.
        let words = taggedSubjects(selection, isSelection: true)
        func subjects(_ text: String, _ field: Field) -> Set<String> {
            words.isEmpty ? field.terms.union(field.pairs) : Set(taggedSubjects(text))
        }
        let pin = words.isEmpty ? focus.terms.union(focus.pairs) : Set(words)
        let literalForms = words.isEmpty ? focus.terms.map { (word: $0, forms: Field.shortForms($0)) } : []
        let literalPhrases = words.isEmpty ? Field.phrases(selection) : []
        let context = subjects(heading, title)
        let keys = Set(PassageFacts.extract(selection).filter { $0.first?.isLetter == true })
        var support = [Int: Int]()
        var literalEvidence = [Int: Set<String>]()
        var headingSupport = false
        var corroborated = Set<Int>()
        var bodySubjects = [Int: Set<String>]()
        for index in choices {
            try Task.checkCancellation()
            let item = matches[index]
            let bodyField = Field(item.quote)
            let heading = String((item.heading ?? "").prefix(240))
            let headingField = Field(heading)
            let text = subjects(item.quote, bodyField)
            let section = subjects(heading, headingField)
            // Count each query term once. A short inflection in either
            // direction must match a whole word on the other side.
            let fromPin: Int
            if words.isEmpty {
                let matched = literalForms.filter { term in
                    bodyField.roots.contains(term.word) || term.forms.contains(where: bodyField.terms.contains)
                }
                // Adjacent character pairs help rank unsegmented text.
                // Overlapping pairs aren't independent words and cannot
                // establish that another passage answers a second question.
                var coverage = Set(matched.map(\.word))
                if matched.count >= 2, !literalPhrases.isEmpty {
                    let phrases = literalPhrases.intersection(Field.phrases(item.quote))
                    if !phrases.isEmpty {
                        // The same subject can take different actions. Treat
                        // alternate endings as evidence only beside a shared
                        // phrase, never as independent ranking points.
                        coverage.formUnion(phrases)
                        coverage.formUnion(
                            focus.terms.filter {
                                $0.count >= 6 && bodyField.stems.contains(String($0.dropLast()))
                            })
                    }
                }
                literalEvidence[index] = coverage
                fromPin = matched.count + focus.pairs.intersection(bodyField.pairs).count
            } else {
                fromPin = pin.intersection(text).count
            }
            let fromTitle = context.subtracting(pin).intersection(text)
            // The question may omit its qualifier because it is already in
            // the title. Count it only when the passage body also names it.
            let subjects = pin.intersection(text).union(fromTitle)
            bodySubjects[index] = subjects
            let inSection = section.intersection(pin.union(context))
            let technical =
                identifiers.definesField(in: item.quote)
                || (!keys.isEmpty && !keys.isDisjoint(with: PassageFacts.extract(item.quote)))
            let primary = words.first.map(text.contains) == true
            // A title that independently identifies a subject is stronger
            // than a string of incidental nouns in a longer paragraph.
            let body = min(4, fromPin) + (primary ? 1 : 0)
            let compound = title.compoundBridge(to: bodyField, focus: focus, page: headingField)
            let titles = min(2, fromTitle.count + inSection.count + (compound ? 1 : 0))
            // The body and the subject of the page can jointly support
            // an inflected or paraphrased question. A heading alone cannot.
            // Without tags, inflected words can support a match even
            // when the exact subject sets miss them.
            let inflected = words.isEmpty && fromPin > 1 && !fromTitle.isEmpty
            if titles > 0, subjects.union(inSection).count > 1 || inflected,
                fromPin > 0 || (fromTitle.count > 1 && !focus.terms.isDisjoint(with: bodyField.terms))
            {
                corroborated.insert(index)
            }
            headingSupport = headingSupport || titles > 0
            support[index] = body + 4 * titles + (technical ? 6 : 0)
        }
        // When no document repeats the topic literally, look for agreement
        // on two independent heading words using installed language assets.
        // This only breaks ties between already supported results.
        if !headingSupport, title.beginnings.count >= 2, support.values.filter({ $0 >= 2 }).count >= 2,
            let language, let model = embeddingProvider.wordDistances(language)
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
                        let best = terms.map({ ($0, model.distance(word, $0)) })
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
        let strongest = choices.first.map { matches[$0].score }
        for (index, count) in support {
            if !task, count == best, corroborated.contains(index) {
                matches[index].topicCorroborated = true
            }
            if count * 3 <= best * 2, matches[index].reason == .possible || matches[index].reason == .semantic {
                // Without grammatical tags, preserve a second part of the
                // question when a stronger passage leaves a term or phrase uncovered.
                if var uncovered = literalEvidence[index], uncovered.count >= 2 {
                    for (other, terms) in literalEvidence where (support[other] ?? 0) > count {
                        uncovered.subtract(terms)
                    }
                    if !uncovered.isEmpty { continue }
                }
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
                // Keep a demoted subject available for inspection without
                // letting the wider pass pick it up again by word count.
                // Multi-part questions and checklists have independent answers.
                // A stronger heading does not settle a disagreement between
                // two passages covering the same subject.
                // Do not discard an equally strong lexical match just because
                // the other passage repeats more of the question's nouns.
                let parallel = bodySubjects.contains { other, subjects in
                    guard !subjects.isEmpty, (support[other] ?? 0) > count,
                        let shared = bodySubjects[index]
                    else { return false }
                    return subjects == shared
                        || (!headingSupport && shared.count > 1
                            && shared.isSubset(of: subjects) && matches[index].score == strongest)
                }
                if !task, !coordinated, !parallel, !words.isEmpty || headingSupport {
                    matches[index].scopeEvidence = .manual
                }
                matches[index].score = 6
            }
        }
    }

    /// A pair of cross-field matches can support a question even when
    /// neither compound appears verbatim in the other paragraph.
    func hasReciprocalEvidence(in passage: RelatedPassage) -> Bool {
        guard let heading = passage.heading else { return false }
        return title.compoundBridge(to: Field(passage.quote), focus: focus, page: Field(heading))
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
