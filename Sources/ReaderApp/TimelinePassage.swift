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
        let trace = walk(revisions, selections: [selection], limit: .max)[0]
        return Self(matches: trace.matches.reversed(), partial: trace.partial)
    }

    /// The Assistant only needs to know which citations have a second reliable
    /// version. Parse each revision once and stop following a range after that.
    static func traceable(_ revisions: [(before: String, after: String)], selections: Set<NSRange>) -> Set<NSRange> {
        guard !selections.isEmpty, revisions.count > 1 else { return [] }
        let traces = walk(revisions, selections: Array(selections), limit: 2)
        return Set(traces.compactMap { $0.matches.count > 1 ? $0.selection : nil })
    }

    private static func walk(
        _ revisions: [(before: String, after: String)], selections: [NSRange], limit: Int
    ) -> [Trace] {
        var traces = selections.map { Trace(selection: $0) }
        guard let latest = revisions.last else { return traces }
        guard var current = Snapshot(latest.after) else {
            for index in traces.indices { traces[index].partial = true }
            return traces
        }
        for index in traces.indices {
            traces[index].target = current.block(at: traces[index].selection)
            traces[index].partial = traces[index].target == nil
        }
        var budget = 32 * 1024 * 1024
        for index in revisions.indices.reversed() {
            guard traces.contains(where: { $0.target != nil }) else { break }
            let pair = revisions[index]
            budget -= pair.before.utf8.count + pair.after.utf8.count
            guard !Task.isCancelled, budget >= 0, pair.after.utf8.elementsEqual(current.source.utf8),
                let previous = Snapshot(pair.before)
            else {
                for slot in traces.indices where traces[slot].target != nil { traces[slot].partial = true }
                break
            }
            for slot in traces.indices where traces[slot].target != nil {
                traces[slot].step(at: index, from: current, to: previous)
                if traces[slot].matches.count >= limit { traces[slot].target = nil }
            }
            current = previous
        }
        return traces
    }

    /// Each passage stops independently on an insertion or an ambiguous match.
    /// The two parsed snapshots are shared only for the duration of this step.
    private struct Trace {
        let selection: NSRange
        var target: Int?
        var matches: [Match] = []
        var partial = false

        mutating func step(at index: Int, from current: Snapshot, to previous: Snapshot) {
            guard let target else { return }
            self.target = nil
            let text = current.blocks[target].text
            guard current.positions[text] == target else {
                partial = true
                return
            }
            let prior: Int
            if let exact = previous.positions[text] {
                guard exact >= 0 else {
                    partial = true
                    return
                }
                prior = exact
            } else {
                // Bracket the change by the closest surviving unique neighbors.
                // Never carry an offset across an insertion or a missing revision.
                let left = current.anchor(in: previous, from: target, step: -1)
                let right = current.anchor(in: previous, from: target, step: 1)
                guard left.old < right.old else {
                    partial = true
                    return
                }
                let old = (left.old + 1)..<right.old
                let new = (left.new + 1)..<right.new
                if old.isEmpty {
                    matches.append(Match(index: index, before: nil, after: current.blocks[target].range))
                    return
                }
                guard let candidate = previous.closest(to: text, in: old),
                    current.positions[previous.blocks[candidate].text] == nil,
                    current.closest(to: previous.blocks[candidate].text, in: new) == target
                else {
                    partial = true
                    return
                }
                prior = candidate
            }
            if !previous.blocks[prior].text.utf8.elementsEqual(text.utf8) {
                matches.append(
                    Match(index: index, before: previous.blocks[prior].range, after: current.blocks[target].range))
            }
            self.target = prior
        }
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
            let blockPrefix = #/^(?:#{1,6}(?:\s|$)|>|\||(?:[-+*]|[0-9]{1,9}[.)])\s)/#
            while start < raw.length {
                guard blocks.count < 20_000, !Task.isCancelled else { return nil }
                raw.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: start, length: 0))
                let range = NSRange(start..<contents)
                start = end
                let line = raw.substring(with: range).trimmingCharacters(in: .whitespaces)
                let delimiter = line.hasPrefix("```") || line.hasPrefix("~~~")
                let separate =
                    fence != nil || delimiter || line.isEmpty
                    || line.firstMatch(of: blockPrefix) != nil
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
