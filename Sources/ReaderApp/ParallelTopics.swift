#if !APP_STORE
    import Foundation
    import NaturalLanguage

    /// Vocabulary only suggests a question. Even a perfect match cannot establish
    /// whether the excerpts apply to the same audience, environment or version.
    enum ParallelTopics {
        private struct Passage {
            let quote: ParallelFinding.Quote
            let words: Set<String>
            let index: Int
        }

        private struct Pair: Hashable {
            let left: String
            let right: String
        }

        static func candidates(
            _ views: [ParallelView], changed: Set<String>, excluding findings: [ParallelFinding],
            partial: inout Bool
        ) throws -> [ParallelFinding] {
            let tokenizer = NLTokenizer(unit: .word)
            // A checked link, table or rule accounts for just its own lines
            // in that revision. Other instructions on the page still matter.
            var covered = [Int: [String: Set<Int>]]()
            for finding in findings {
                for (index, observation) in finding.observations.enumerated() {
                    for quote in observation.sources {
                        covered[index, default: [:]][quote.path, default: []].insert(quote.line)
                    }
                }
            }
            func prose(_ index: Int, path: String) throws -> [ParallelFinding.Quote] {
                guard let text = views[index].texts[path] else { return [] }
                return try ParallelProse(text).quotes(path: path)
            }
            func passages(_ side: Int) throws -> [Passage] {
                var output: [Passage] = []
                for path in changed.sorted()
                where views[0].blobs[path] != views[side].blobs[path] {
                    try Task.checkCancellation()
                    // Compare prose with prose. Moving a sentence out of an
                    // example makes it a new instruction even if the text is unchanged.
                    let before = try prose(0, path: path)
                    let after = try prose(side, path: path)
                    // On equal evidence prefer the wording a reader will actually see.
                    // Keep deleted wording for relationships lost by a change.
                    for (index, lines, other) in [(side, after, before), (0, before, after)] {
                        let unchanged = Set(other.map(\.text))
                        let excluded = covered[index]?[path] ?? []
                        for quote in lines {
                            let text = quote.text
                            guard !excluded.contains(quote.line), !unchanged.contains(text), text.count >= 10,
                                !text.trimmingCharacters(in: .whitespaces).hasPrefix("#")
                            else { continue }
                            try Task.checkCancellation()
                            guard output.count < 768 else {
                                partial = true
                                return output
                            }
                            guard text.utf8.count <= 2048 else {
                                partial = true
                                continue
                            }
                            tokenizer.string = text
                            var words = Set<String>()
                            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                                let word = text[range].lowercased()
                                if word.count >= 3 && word.contains(where: \.isLetter) { words.insert(word) }
                                return words.count < 80
                            }
                            guard words.count >= 3 else { continue }
                            output.append(Passage(quote: quote, words: words, index: index))
                        }
                    }
                }
                return output
            }
            let left = try passages(1)
            guard !left.isEmpty else { return [] }
            let right = try passages(2)
            var index: [String: [Int]] = [:]
            for (i, passage) in right.enumerated() {
                for word in passage.words { index[word, default: []].append(i) }
            }
            var best: [Pair: (Int, ParallelFinding)] = [:]
            for a in left {
                try Task.checkCancellation()
                var counts: [Int: Int] = [:]
                for word in a.words {
                    guard let hits = index[word], hits.count <= 6 else { continue }
                    for i in hits { counts[i, default: 0] += 1 }
                }
                for i in counts.keys.sorted() {
                    let b = right[i]
                    let score = counts[i] ?? 0
                    let key = Pair(left: a.quote.path, right: b.quote.path)
                    guard key.left != key.right, a.index != 0 || b.index != 0,
                        a.quote.text != b.quote.text, score >= 3, score > (best[key]?.0 ?? 0),
                        a.words.intersection(b.words).contains(where: { $0.count >= 6 })
                    else { continue }
                    guard best.count < 128 || best[key] != nil else {
                        partial = true
                        continue
                    }
                    var states = [ParallelFinding.Observation](repeating: .init(test: .absent), count: 4)
                    for passage in [a, b] {
                        states[passage.index] = .init(test: .related, sources: [passage.quote])
                        if passage.index != 0,
                            views[3].blobs[passage.quote.path] == views[passage.index].blobs[passage.quote.path]
                        {
                            states[3] = .init(test: .related, sources: states[3].sources + [passage.quote])
                        }
                    }
                    best[key] = (
                        score,
                        ParallelFinding(
                            id: "related:" + key.left + "\n" + key.right,
                            topic: "related", subject: key.left + " · " + key.right, observations: states)
                    )
                }
            }
            return best.values.map(\.1)
        }
    }
#endif
