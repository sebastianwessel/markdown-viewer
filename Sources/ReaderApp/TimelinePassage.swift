import Foundation

/// Follows one Markdown paragraph backwards through adjacent snapshots. Every
/// reported range belongs to its own revision, in UTF-16 source coordinates.
struct TimelinePassage: Sendable {
    struct Match: Sendable {
        let index: Int
        let before: NSRange?
        let after: NSRange
    }

    let matches: [Match]
    let partial: Bool

    static func track(_ revisions: [(before: String, after: String)], selection: NSRange) -> TimelinePassage {
        var found: [Match] = []
        func result(partial: Bool) -> Self { Self(matches: found.reversed(), partial: partial) }

        guard let latest = revisions.last else { return result(partial: false) }
        guard var current = Snapshot(latest.after), var target = current.block(at: selection) else {
            return result(partial: true)
        }
        var budget = 32 * 1024 * 1024
        for index in revisions.indices.reversed() {
            let pair = revisions[index]
            budget -= pair.before.utf8.count + pair.after.utf8.count
            guard !Task.isCancelled, budget >= 0, pair.after.utf8.elementsEqual(current.source.utf8),
                let previous = Snapshot(pair.before)
            else { return result(partial: true) }

            let text = current.blocks[target].text
            guard current.positions[text] == target else { return result(partial: true) }
            let prior: Int
            if let exact = previous.positions[text] {
                guard exact >= 0 else { return result(partial: true) }
                prior = exact
            } else {
                // Bracket the change by the closest surviving unique neighbors.
                // Never carry an offset across an insertion or a missing revision.
                let left = current.anchor(in: previous, from: target, step: -1)
                let right = current.anchor(in: previous, from: target, step: 1)
                guard left.old < right.old else { return result(partial: true) }
                let old = (left.old + 1)..<right.old
                let new = (left.new + 1)..<right.new
                if old.isEmpty {
                    found.append(Match(index: index, before: nil, after: current.blocks[target].range))
                    return result(partial: false)
                }
                guard let candidate = previous.closest(to: text, in: old),
                    current.positions[previous.blocks[candidate].text] == nil,
                    current.closest(to: previous.blocks[candidate].text, in: new) == target
                else { return result(partial: true) }
                prior = candidate
            }
            if !previous.blocks[prior].text.utf8.elementsEqual(text.utf8) {
                found.append(
                    Match(index: index, before: previous.blocks[prior].range, after: current.blocks[target].range))
            }
            current = previous
            target = prior
        }
        return result(partial: false)
    }

    private struct Snapshot {
        let source: String
        var blocks: [(text: String, range: NSRange)] = []
        // A negative index marks repeated text. Choosing the first occurrence
        // could silently switch to another section of the document.
        var positions: [String: Int] = [:]

        init?(_ source: String) {
            guard source.utf8.count <= 2 * 1024 * 1024 else { return nil }
            self.source = source
            let raw = source as NSString
            var start = 0
            var end = 0
            var contents = 0
            var prose: NSRange?
            var fence: String?
            while start < raw.length {
                guard blocks.count < 20_000, !Task.isCancelled else { return nil }
                raw.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: start, length: 0))
                let range = NSRange(start..<contents)
                start = end
                let line = raw.substring(with: range).trimmingCharacters(in: .whitespaces)
                let delimiter = line.hasPrefix("```") || line.hasPrefix("~~~")
                let separate =
                    fence != nil || delimiter || line.isEmpty
                    || line.firstMatch(of: #/^(?:#{1,6}(?:\s|$)|>|\||(?:[-+*]|[0-9]{1,9}[.)])\s)/#) != nil
                if separate {
                    if let prose { append(prose, raw) }
                    prose = nil
                    if !line.isEmpty { append(range, raw) }
                } else {
                    prose = NSRange((prose?.location ?? range.location)..<contents)
                }
                if delimiter, let first = line.first {
                    if let opening = fence {
                        if line.hasPrefix(opening), line.allSatisfy({ $0 == first }) { fence = nil }
                    } else {
                        fence = String(line.prefix(while: { $0 == first }))
                    }
                }
            }
            if let prose { append(prose, raw) }
        }

        private mutating func append(_ range: NSRange, _ raw: NSString) {
            let text = raw.substring(with: range)
            positions[text] = positions[text] == nil ? blocks.count : -1
            blocks.append((text, range))
        }

        func block(at selection: NSRange) -> Int? {
            guard selection.location >= 0, selection.location <= source.utf16.count, selection.length > 0,
                selection.length <= source.utf16.count - selection.location,
                (source as NSString).rangeOfComposedCharacterSequences(for: selection) == selection,
                let range = Range(selection, in: source),
                let first = source[range].firstIndex(where: { !$0.isWhitespace }),
                let last = source[range].lastIndex(where: { !$0.isWhitespace })
            else { return nil }
            let selected = NSRange(first...last, in: source)
            return blocks.firstIndex { NSIntersectionRange(selected, $0.range) == selected }
        }

        func anchor(in previous: Snapshot, from target: Int, step: Int) -> (old: Int, new: Int) {
            var index = target + step
            while blocks.indices.contains(index) {
                let text = blocks[index].text
                if positions[text] == index, let old = previous.positions[text], old >= 0 {
                    return (old, index)
                }
                index += step
            }
            return step < 0 ? (-1, -1) : (previous.blocks.count, blocks.count)
        }

        /// A rewrite needs a clear match in both directions. Use character
        /// trigrams so scripts without word separators work too.
        func closest(to text: String, in region: Range<Int>) -> Int? {
            guard region.count <= 64, let key = Self.trigrams(text), !key.isEmpty else { return nil }
            var best = 0.0
            var runnerUp = 0.0
            var winner: Int?
            for index in region {
                guard !Task.isCancelled, let other = Self.trigrams(blocks[index].text) else { return nil }
                let score = Double(2 * key.intersection(other).count) / Double(key.count + other.count)
                if score > best {
                    runnerUp = best
                    best = score
                    winner = index
                } else {
                    runnerUp = max(score, runnerUp)
                }
            }
            guard let winner, positions[blocks[winner].text] == winner, best >= 0.45, best - runnerUp >= 0.12 else {
                return nil
            }
            return winner
        }

        private static func trigrams(_ text: String) -> Set<UInt64>? {
            guard text.utf8.count <= 32_768 else { return nil }
            var result: Set<UInt64> = []
            var sequence: UInt64 = 0
            var count = 0
            // Three Unicode scalars fit in 63 bits. Retain the last three
            // without allocating a new substring at every character.
            for scalar in text.lowercased().unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
                sequence = (sequence << 21 | UInt64(scalar.value)) & (UInt64.max >> 1)
                count += 1
                if count >= 3 { result.insert(sequence) }
            }
            return result
        }
    }
}
