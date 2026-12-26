#if !APP_STORE
    import CryptoKit
    import Foundation

    struct MergeConflict: Identifiable, Sendable {
        let id: String
        let path: String
        let original: String
        let proposed: String
        let team: String
        // A deletion has no corresponding source line on that side.
        let originalLine: Int
        let line: Int
        let teamLine: Int

        /// Merge a single disjoint wording edit on each side. Require a word
        /// boundary in between. Overlapping changes never get a default answer.
        var suggested: String? {
            let base = Data(original.utf8)
            func edit(_ text: String) -> (range: Range<Int>, bytes: Data) {
                let other = Data(text.utf8)
                var start = 0
                var end = 0
                let common = min(base.count, other.count)
                while start < common && base[start] == other[start] { start += 1 }
                while end < common - start && base[base.count - end - 1] == other[other.count - end - 1] { end += 1 }
                return (start..<(base.count - end), other[start..<(other.count - end)])
            }
            guard !original.isEmpty, !proposed.isEmpty, !team.isEmpty else { return nil }
            let edits = [edit(proposed), edit(team)].sorted { $0.range.lowerBound < $1.range.lowerBound }
            let left = edits[0]
            let right = edits[1]
            guard left.range.upperBound < right.range.lowerBound,
                base[left.range.upperBound..<right.range.lowerBound].contains(where: { [9, 10, 32].contains($0) })
            else { return nil }
            var result = base
            result.replaceSubrange(right.range, with: right.bytes)
            result.replaceSubrange(left.range, with: left.bytes)
            return String(data: result, encoding: .utf8)
        }
    }

    /// Keep Git's clean spans as raw bytes. Strings are used for the disputed
    /// words alone, never to split, normalize or serialize the rest of the file.
    struct MergeTemplate: Sendable {
        let conflicts: [MergeConflict]
        private let spans: [Data]

        static func hasMarker(_ bytes: Data) -> Bool {
            bytes.split(separator: 10).contains { line in
                line.starts(with: "<<<<<<<".utf8) || line.starts(with: ">>>>>>>".utf8)
                    || line.starts(with: "|||||||".utf8) || line.elementsEqual("=======".utf8)
                    || line.elementsEqual("=======\r".utf8)
            }
        }

        init?(
            path: String, original: Data, proposed: Data, team: Data, marked: Data,
            base: String, head: String, target: String
        ) throws {
            guard ![original, proposed, team].contains(where: Self.hasMarker) else { return nil }
            let labels = ["<<<<<<< " + head, "||||||| " + base, "=======", ">>>>>>> " + target]
            var blocks = [Data]()
            var spans = [Data]()
            var decisions = [MergeConflict]()
            var start = marked.startIndex
            var scanned = 0
            for line in marked.split(separator: 10, omittingEmptySubsequences: false) {
                guard line.count >= 7, let first = line.first, [60, 62, 124, 61].contains(first),
                    line.prefix(7).allSatisfy({ $0 == first })
                else { continue }
                let body = line.last == 13 ? line.dropLast() : line
                if first == 61 && body.count != 7 { continue }
                guard body.elementsEqual(labels[blocks.count].utf8), line.endIndex < marked.endIndex else { return nil }
                blocks.append(marked[start..<line.startIndex])
                start = line.endIndex + 1
                if blocks.count != 4 { continue }
                try Task.checkCancellation()
                // Bound exact searches even for a generated page with thousands
                // of tiny independent conflicts.
                scanned += original.count + proposed.count + team.count
                guard scanned <= 64 * 1024 * 1024,
                    let a = Self.locate(blocks[1], in: proposed, crlf: line.last == 13),
                    let o = Self.locate(blocks[2], in: original, crlf: line.last == 13),
                    let b = Self.locate(blocks[3], in: team, crlf: line.last == 13)
                else { return nil }
                let signature = [path, o.text, a.text, b.text].joined(separator: "\0")
                let id = SHA256.hash(data: Data(signature.utf8)).map { String(format: "%02x", $0) }.joined()
                spans.append(blocks[0])
                decisions.append(
                    .init(
                        id: id, path: path, original: o.text, proposed: a.text, team: b.text,
                        originalLine: o.line, line: a.line, teamLine: b.line))
                blocks.removeAll(keepingCapacity: true)
            }
            guard blocks.isEmpty, !decisions.isEmpty, Set(decisions.map(\.id)).count == decisions.count else {
                return nil
            }
            spans.append(marked[start...])
            self.spans = spans
            self.conflicts = decisions
        }

        /// Git inserts a newline before each marker even for a final line
        /// without a terminator. Match complete lines against the actual blob
        /// and restore only the original bytes. Refuse ambiguous source jumps.
        private static func locate(_ bytes: Data, in source: Data, crlf: Bool) -> (text: String, line: Int)? {
            if bytes.isEmpty { return ("", 0) }
            var padded = source
            if source.last != 10 {
                if crlf { padded.append(13) }
                padded.append(10)
            }
            var position = padded.startIndex
            var found: Range<Int>?
            while let match = padded.range(of: bytes, in: position..<padded.endIndex) {
                if match.lowerBound == padded.startIndex || padded[match.lowerBound - 1] == 10 {
                    guard found == nil, match.lowerBound < source.endIndex else { return nil }
                    found = match
                }
                position = match.lowerBound + 1
            }
            guard let found,
                let text = String(
                    data: source[found.lowerBound..<min(source.endIndex, found.upperBound)], encoding: .utf8)
            else { return nil }
            let line = source[..<found.lowerBound].reduce(1) { $1 == 10 ? $0 + 1 : $0 }
            return (text, line)
        }

        func resolve(_ choices: [String: String], correction: Data?) throws -> Data {
            var result = Data()
            for (index, conflict) in conflicts.enumerated() {
                try Task.checkCancellation()
                let prefix = spans[index]
                guard let choice = choices[conflict.id], choice.utf8.count <= 512 * 1024,
                    !choice.utf8.contains(0),
                    choice.isEmpty || choice.utf8.last == 10
                        || (index == conflicts.count - 1 && spans.last?.isEmpty == true)
                else { throw ParallelComparison.Failure.unsupported }
                result.append(prefix)
                result.append(contentsOf: choice.utf8)
                guard result.count <= 512 * 1024 else { throw ParallelComparison.Failure.budget }
            }
            result.append(spans[conflicts.count])
            guard !Self.hasMarker(result), result.count <= 512 * 1024 else {
                throw ParallelComparison.Failure.unsupported
            }
            guard let correction else { return result }
            // Companion repairs change wording on other lines. A matching
            // prefix, a duplicate elsewhere or a moved line cannot prove the
            // approved passage survived. Deletions have no surviving anchor.
            for conflict in conflicts {
                try Task.checkCancellation()
                guard let choice = choices[conflict.id], !choice.isEmpty else { throw ParallelComparison.Failure.stale }
                var lineBytes = Data(choice.utf8)
                // locate simulates Git’s final newline, but returns the actual
                // source bytes. Check those bytes, including any terminator.
                if lineBytes.last != 10 { lineBytes.append(10) }
                guard let before = Self.locate(lineBytes, in: result, crlf: false),
                    let after = Self.locate(lineBytes, in: correction, crlf: false),
                    before.line == after.line, before.text.utf8.elementsEqual(choice.utf8),
                    after.text.utf8.elementsEqual(choice.utf8)
                else { throw ParallelComparison.Failure.stale }
            }
            return correction
        }
    }
#endif
