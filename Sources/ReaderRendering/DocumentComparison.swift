import AppKit

public struct ReaderChange {
    public enum Kind: Sendable { case added, removed, modified }
    public let kind: Kind
    public let title: String
    public let range: NSRange
    /// One-based line in the current Markdown, or the previous Markdown for removals.
    public let sourceLine: Int?
}

/// One edit with a range in each intact snapshot. The range on the side
/// without content is an insertion-point anchor, not a fabricated paragraph.
package struct SnapshotEdit: Sendable {
    package let before: NSRange
    package let current: NSRange
    let kind: ReaderChange.Kind
    let title: String
    package let sourceLine: Int?

    package static func markdown(before: String, current: String) -> [SnapshotEdit] {
        DocumentComparison.rawEdits(current: current, baseline: before)
    }

    func change(isCurrent: Bool, projection: SnapshotProjection?) -> ReaderChange {
        let range = isCurrent ? current : before
        return ReaderChange(
            kind: kind, title: title, range: projection?.lines(for: range) ?? range,
            sourceLine: sourceLine)
    }
}

struct ComparisonBlock {
    struct Prose: Equatable {
        let heading: Int?
        let listDepth: Int
        let quoteDepth: Int
        let ordered: Bool
    }
    let start: Int
    let prose: Prose?
    let first: Int?
    var last: Int?
}

/// Keep the current attributed text intact, inserting only old passages and
/// source explanations. Their intervals are excluded from source selections.
@MainActor
final class DocumentComparison {
    let original: NSAttributedString
    let output = NSMutableAttributedString()
    private(set) var changes: [ReaderChange] = []
    private(set) var codeBlocks: [Int: ReaderCodeBlock] = [:]
    private(set) var deletedTables: [NSRange] = []
    private var insertions: [NSRange] = []
    private var cursor = 0

    private struct Block {
        let range: NSRange
        let sourceLine: Int?
        let codeSourceLine: Int?
        let prose: ComparisonBlock.Prose?
        let code: ReaderCodeBlock?
        let key: Key
        struct Key: Hashable {
            let text: String
            let raw: String
            let links: [String]
        }
    }

    private static func blocks(_ document: MarkdownDocument, _ starts: [ComparisonBlock]) -> [Block] {
        let lines = MarkdownSourceLines(document.source).rows
        var entries = starts
        if (entries.first?.start ?? document.text.length) > 0 {
            entries.insert(ComparisonBlock(start: 0, prose: nil, first: nil, last: nil), at: 0)
        }
        return entries.enumerated().map { index, entry in
            let end = index + 1 < entries.count ? entries[index + 1].start : document.text.length
            let range = NSRange(location: entry.start, length: end - entry.start)
            let text = document.text.mutableString.substring(with: range)
            var raw = ""
            if let first = entry.first, let last = entry.last, first > 0, last >= first, last <= lines.count {
                raw = lines[(first - 1)..<last].joined(separator: "\n")
            }
            var links: [String] = []
            document.text.enumerateAttribute(.link, in: range) { value, _, _ in
                if let url = value as? URL { links.append(url.absoluteString) }
            }
            let code = document.codeBlocks[entry.start]
            // Foundation includes the opening fence in the source span, but
            // only the code body in the rendered lines. Indented code has no fence.
            var codeSourceLine = entry.first
            if code != nil, let first = entry.first, let last = entry.last {
                let lines = text.utf8.count(where: { $0 == 10 })
                if last - first + 1 > lines { codeSourceLine = first + 1 }
            }
            return Block(
                range: range, sourceLine: entry.first, codeSourceLine: codeSourceLine, prose: entry.prose,
                code: code, key: .init(text: text, raw: raw, links: links))
        }
    }

    /// Structural edits can contain a long unchanged prefix. Point to the
    /// first changed line so switching views stays near the selected edit.
    private static func sourceLine(_ before: ArraySlice<Block>, _ after: ArraySlice<Block>) -> Int? {
        guard let current = after.first else { return before.first?.sourceLine }
        guard let previous = before.first else { return current.sourceLine }
        let code =
            previous.code != nil && current.code != nil && previous.key.text != current.key.text
            && previous.code?.language == current.code?.language
        let old = code ? previous.key.text : previous.key.raw
        let new = code ? current.key.text : current.key.raw
        guard old != new, new.contains("\n"),
            let line = code ? current.codeSourceLine : current.sourceLine
        else {
            return current.sourceLine
        }
        let earlier = old.split(separator: "\n", omittingEmptySubsequences: false)
        let later = new.split(separator: "\n", omittingEmptySubsequences: false)
        let common = zip(earlier, later).prefix { $0 == $1 }.count
        return line + min(common, later.count - 1)
    }

    // Keep adjacent replacements independent when their structures and
    // content agree. A token in a paragraph must not match one in a fence.
    private static func blockEdits(_ old: [Block], _ new: [Block]) -> [(Range<Int>, Range<Int>)] {
        var groups: [(Range<Int>, Range<Int>)] = []
        for (lhs, rhs) in edits(old.map(\.key), new.map(\.key)) {
            if lhs.count > 1, lhs.count == rhs.count,
                zip(lhs, rhs).allSatisfy({ i, j in
                    let left = old[i]
                    let right = new[j]
                    if let a = left.code, let b = right.code { return a.language == b.language }
                    guard left.prose != nil, left.prose == right.prose else { return false }
                    let words = Set(left.key.text.split(whereSeparator: \.isWhitespace))
                    return right.key.text.split(whereSeparator: \.isWhitespace).contains(where: words.contains)
                })
            {
                for (i, j) in zip(lhs, rhs) { groups.append((i..<(i + 1), j..<(j + 1))) }
            } else if lhs.count == 1, rhs.count > 1, let j = proseMatch(old[lhs.lowerBound], in: new[rhs]) {
                if j > rhs.lowerBound { groups.append((lhs.lowerBound..<lhs.lowerBound, rhs.lowerBound..<j)) }
                groups.append((lhs, j..<(j + 1)))
                if j + 1 < rhs.upperBound { groups.append((lhs.upperBound..<lhs.upperBound, (j + 1)..<rhs.upperBound)) }
            } else if rhs.count == 1, lhs.count > 1, let i = proseMatch(new[rhs.lowerBound], in: old[lhs]) {
                if i > lhs.lowerBound { groups.append((lhs.lowerBound..<i, rhs.lowerBound..<rhs.lowerBound)) }
                groups.append((i..<(i + 1), rhs))
                if i + 1 < lhs.upperBound { groups.append(((i + 1)..<lhs.upperBound, rhs.upperBound..<rhs.upperBound)) }
            } else {
                groups.append((lhs, rhs))
            }
        }
        return groups
    }

    // Only split a many-to-one hunk when a single paragraph of the same
    // structure shares most of its vocabulary. Repeated matches stay grouped.
    private static func proseMatch(_ block: Block, in candidates: ArraySlice<Block>) -> Int? {
        guard let prose = block.prose, candidates.count <= 100 else { return nil }
        func words(_ block: Block) -> Set<Substring> {
            Set(block.key.text.lowercased().split { !$0.isLetter && !$0.isNumber })
        }
        let original = words(block)
        var match: Int?
        for index in candidates.indices where candidates[index].prose == prose {
            let other = words(candidates[index])
            let common = original.intersection(other)
            guard common.count >= 2, common.count * 2 > max(original.count, other.count),
                common.contains(where: { $0.count >= 4 })
            else { continue }
            guard match == nil else { return nil }
            match = index
        }
        return match
    }

    static func snapshotEdits(
        current: MarkdownDocument, blocks: [ComparisonBlock],
        baseline: MarkdownDocument, previous: [ComparisonBlock]
    ) -> [SnapshotEdit] {
        let old = Self.blocks(baseline, previous)
        let new = Self.blocks(current, blocks)
        func range(_ indexes: Range<Int>, in blocks: [Block], length: Int) -> NSRange {
            let start = indexes.lowerBound < blocks.count ? blocks[indexes.lowerBound].range.location : length
            let end = indexes.isEmpty ? start : blocks[indexes.upperBound - 1].range.upperBound
            return NSRange(start..<end)
        }
        return blockEdits(old, new).flatMap { lhs, rhs -> [SnapshotEdit] in
            let before = range(lhs, in: old, length: baseline.text.length)
            let after = range(rhs, in: new, length: current.text.length)
            // Compare the rendered lines, which exclude fences and container
            // prefixes. Rebase both ranges, including empty insertion anchors.
            if lhs.count == 1, rhs.count == 1,
                let left = old[lhs].first, let right = new[rhs].first,
                let a = left.code, let b = right.code, a.language == b.language,
                left.key.text != right.key.text
            {
                return rawEdits(current: right.key.text, baseline: left.key.text).map { edit in
                    let block = edit.kind == .removed ? left : right
                    let sourceLine = block.codeSourceLine.flatMap { start in
                        edit.sourceLine.map { start + $0 - 1 }
                    }
                    return SnapshotEdit(
                        before: NSRange(
                            location: before.location + edit.before.location, length: edit.before.length),
                        current: NSRange(
                            location: after.location + edit.current.location, length: edit.current.length),
                        kind: edit.kind, title: edit.title, sourceLine: sourceLine)
                }
            }
            let title = rhs.isEmpty ? old[lhs].map(\.key.text).joined() : new[rhs].map(\.key.text).joined()
            return [
                SnapshotEdit(
                    before: before, current: after,
                    kind: lhs.isEmpty ? .added : rhs.isEmpty ? .removed : .modified,
                    title: excerpt(title), sourceLine: sourceLine(old[lhs], new[rhs]))
            ]
        }
    }

    /// Exact UTF-16 line ranges, including line endings: preserve empty lines,
    /// CRLF, and the difference between a final newline and none.
    nonisolated static func rawEdits(current: String, baseline: String) -> [SnapshotEdit] {
        func lines(_ source: NSString) -> [NSRange] {
            var result: [NSRange] = []
            var cursor = 0
            while cursor < source.length {
                let line = source.lineRange(for: NSRange(location: cursor, length: 0))
                result.append(line)
                cursor = line.upperBound
            }
            return result
        }
        let old = baseline as NSString
        let new = current as NSString
        let a = lines(old)
        let b = lines(new)
        func span(_ indexes: Range<Int>, _ lines: [NSRange], _ length: Int) -> NSRange {
            let start = indexes.lowerBound < lines.count ? lines[indexes.lowerBound].location : length
            return NSRange(start..<(indexes.isEmpty ? start : lines[indexes.upperBound - 1].upperBound))
        }
        return edits(
            a.map { Array(old.substring(with: $0).utf16) },
            b.map { Array(new.substring(with: $0).utf16) }
        ).map { lhs, rhs in
            let before = span(lhs, a, old.length)
            let after = span(rhs, b, new.length)
            let title = rhs.isEmpty ? old.substring(with: before) : new.substring(with: after)
            return SnapshotEdit(
                before: before, current: after,
                kind: lhs.isEmpty ? .added : rhs.isEmpty ? .removed : .modified, title: excerpt(title),
                sourceLine: (rhs.isEmpty ? lhs : rhs).lowerBound + 1)
        }
    }

    private nonisolated static func excerpt(_ text: String) -> String {
        String(
            text.replacingOccurrences(of: "\u{fffc}", with: "")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80))
    }

    /// Additional emphasis inside small replacements; the change ribbon still
    /// represents the entire structural edit. Avoid forcing word-level
    /// matches on large unrelated blocks or media attachments.
    static func replacementDetails(before: String, current: String, isCurrent: Bool) -> [NSRange] {
        guard before != current, before.utf16.count + current.utf16.count <= 3200,
            !before.contains("\u{fffc}"), !current.contains("\u{fffc}")
        else { return [] }
        // A newly inserted line has no counterpart. Give only the paired
        // lines word emphasis so the rest retain their ordinary row tint.
        let earlier = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let later = current.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        return zip(earlier, later).flatMap { left, right -> [NSRange] in
            let offset = isCurrent ? right.startIndex.utf16Offset(in: current) : left.startIndex.utf16Offset(in: before)
            return changedWords(before: String(left), current: String(right), isCurrent: isCurrent).map {
                NSRange(location: $0.location + offset, length: $0.length)
            }
        }
    }

    private static func changedWords(before: String, current: String, isCurrent: Bool) -> [NSRange] {
        guard before != current, !before.isEmpty, !current.isEmpty else { return [] }
        let a = tokens(before)
        let b = tokens(current)
        guard a.count + b.count < 1500,
            Set(a).intersection(b).contains(where: { $0.contains(where: { $0.isLetter || $0.isNumber }) })
        else { return [] }
        let selected = isCurrent ? b : a
        let offsets = selected.reduce(into: [0]) { $0.append($0.last! + $1.utf16.count) }
        return edits(a, b).compactMap { old, new in
            let range = isCurrent ? new : old
            guard !range.isEmpty, selected[range].contains(where: { !$0.allSatisfy(\.isWhitespace) }) else {
                return nil
            }
            return NSRange(offsets[range.lowerBound]..<offsets[range.upperBound])
        }
    }

    private static func tokens(_ text: String) -> [String] {
        text.matches(of: #/[\p{L}\p{M}\p{N}_]+|\s+|\X/#).map { String($0.output) }
    }

    init(current: MarkdownDocument, blocks: [ComparisonBlock], baseline: MarkdownDocument, previous: [ComparisonBlock])
    {
        original = NSAttributedString(attributedString: current.text)
        let old = Self.blocks(baseline, previous)
        let new = Self.blocks(current, blocks)
        for (lhs, rhs) in Self.blockEdits(old, new) {
            let start = rhs.lowerBound < new.count ? new[rhs.lowerBound].range.location : original.length
            render(old[lhs], new[rhs], start: start, baseline: baseline)
        }
        advance(to: original.length)
        for (offset, code) in current.codeBlocks {
            codeBlocks[displayRange(NSRange(location: offset, length: 1)).location] = code
        }
    }

    private func render(_ before: ArraySlice<Block>, _ after: ArraySlice<Block>, start: Int, baseline: MarkdownDocument)
    {
        advance(to: start)
        let a = before.map(\.key.text).joined()
        let b = after.map(\.key.text).joined()
        record(old: a, new: b, sourceLine: Self.sourceLine(before, after)) {
            if before.count == 1, after.count == 1, let left = before.first, let right = after.first {
                if left.key.links != right.key.links {
                    sourcePair(left.key.links.joined(separator: "\n"), right.key.links.joined(separator: "\n"))
                    if a == b { return }
                } else if a == b {
                    if left.code != nil, right.code != nil {
                        // Keep the highlighted panel once. Show only the actual changed
                        // source lines, preserving fence style, attributes and prefixes.
                        let old = left.key.raw
                        let new = right.key.raw
                        for edit in Self.rawEdits(current: new, baseline: old) {
                            sourcePair(
                                (old as NSString).substring(with: edit.before),
                                (new as NSString).substring(with: edit.current))
                        }
                        return
                    }
                    sourcePair(left.key.raw, right.key.raw)
                    if !a.contains("\u{fffc}") { return }
                } else if let prose = left.prose, prose == right.prose, !a.contains("\u{fffc}"),
                    !b.contains("\u{fffc}"),
                    inline(left, right, baseline)
                {
                    return
                }
            }
            for block in before { remove(block.range, from: baseline) }
            if let end = after.last?.range.upperBound { advance(to: end, added: true) }
        }
    }

    // Match equal blocks first. Bound the quadratic case for unrelated inputs.
    private nonisolated static func edits<T: Hashable>(_ old: [T], _ new: [T]) -> [(Range<Int>, Range<Int>)] {
        var i = 0
        var j = 0
        var a = old.count
        var b = new.count
        while i < a && j < b && old[i] == new[j] {
            i += 1
            j += 1
        }
        while i < a && j < b && old[a - 1] == new[b - 1] {
            a -= 1
            b -= 1
        }
        if i == a && j == b { return [] }
        guard a - i + b - j < 3000 else { return [(i..<a, j..<b)] }
        var removed = IndexSet()
        var added = IndexSet()
        for change in new[j..<b].difference(from: old[i..<a]) {
            switch change {
            case .remove(let offset, _, _): removed.insert(i + offset)
            case .insert(let offset, _, _): added.insert(j + offset)
            }
        }
        var result: [(Range<Int>, Range<Int>)] = []
        while i < a || j < b {
            let x = i
            let y = j
            while removed.contains(i) { i += 1 }
            while added.contains(j) { j += 1 }
            if i != x || j != y { result.append((x..<i, y..<j)) }
            i += 1
            j += 1
        }
        return result
    }

    private func inline(_ left: Block, _ right: Block, _ baseline: MarkdownDocument) -> Bool {
        let a = Self.tokens(left.key.text)
        let b = Self.tokens(right.key.text)
        guard a.count + b.count < 3000, !Set(a).intersection(b).allSatisfy({ $0.allSatisfy(\.isWhitespace) }) else {
            return false
        }
        let x = a.reduce(into: [left.range.location]) { $0.append($0.last! + $1.utf16.count) }
        let y = b.reduce(into: [right.range.location]) { $0.append($0.last! + $1.utf16.count) }
        for (old, new) in Self.edits(a, b) {
            advance(to: y[new.lowerBound])
            if !old.isEmpty {
                remove(NSRange(x[old.lowerBound]..<x[old.upperBound]), from: baseline)
                if !new.isEmpty {
                    insert(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 16)]))
                }
            }
            advance(to: y[new.upperBound], added: true)
        }
        return true
    }

    private func record(old: String, new: String, sourceLine: Int?, render: () -> Void) {
        let start = output.length
        render()
        guard output.length > start else { return }
        let excerpt = (new.isEmpty ? old : new).replacingOccurrences(of: "\u{fffc}", with: "")
        let title =
            (excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? output.mutableString.substring(from: start) : excerpt)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        changes.append(
            ReaderChange(
                kind: old.isEmpty ? .added : new.isEmpty ? .removed : .modified,
                title: String(title.prefix(80)), range: NSRange(start..<output.length),
                sourceLine: sourceLine))
    }

    private func sourcePair(_ old: String?, _ new: String?) {
        for (value, removed) in [(old, true), (new, false)] {
            guard let value, !value.isEmpty else { continue }
            let start = output.length
            insert(
                NSAttributedString(
                    string: value + (value.hasSuffix("\n") ? "" : "\n"),
                    attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                        .foregroundColor: NSColor.labelColor,
                    ]))
            mark(start, removed: removed)
        }
    }

    private func mark(_ start: Int, removed: Bool) {
        ReaderChangeMark.apply(
            removed ? .removed : .added, to: output, range: NSRange(start..<output.length), inline: true)
    }

    private func insert(_ text: NSAttributedString) {
        insertions.append(NSRange(location: output.length, length: text.length))
        output.append(text)
    }

    private func remove(_ range: NSRange, from baseline: MarkdownDocument) {
        let start = output.length
        insert(baseline.text.attributedSubstring(from: range))
        output.removeAttribute(.link, range: NSRange(start..<output.length))
        if baseline.text.attribute(ReaderTextStyle.tableRow, at: range.location, effectiveRange: nil) != nil,
            let table = baseline.tableRanges.first(where: { $0.location == range.location })
        {
            deletedTables.append(NSRange(location: start + table.location - range.location, length: table.length))
        }
        rebaseCode(range, start: start, codes: baseline.codeBlocks)
        mark(start, removed: true)
    }

    private func advance(to end: Int, added: Bool = false) {
        guard end > cursor else { return }
        let start = output.length
        let range = NSRange(cursor..<end)
        output.append(original.attributedSubstring(from: range))
        rebaseCode(range, start: start, codes: [:])
        if added { mark(start, removed: false) }
        cursor = end
    }

    private func rebaseCode(_ range: NSRange, start: Int, codes: [Int: ReaderCodeBlock]) {
        output.enumerateAttribute(ReaderTextStyle.codeBlock, in: NSRange(location: start, length: range.length)) {
            id, span, _ in
            guard let offset = id as? Int else { return }
            let key = start + offset - range.location
            output.addAttribute(ReaderTextStyle.codeBlock, value: key, range: span)
            if let code = codes[offset] { codeBlocks[key] = code }
        }
    }

    func displayRange(_ range: NSRange) -> NSRange {
        var result = range
        for span in insertions {
            if span.location <= result.location {
                result.location += span.length
            } else if span.location < result.upperBound {
                result.length += span.length
            } else {
                break
            }
        }
        return result
    }

    func originalRange(_ range: NSRange) -> NSRange? {
        guard range.length > 0, range.location >= 0, range.location <= output.length - range.length else { return nil }
        var offset = range.location
        for span in insertions {
            if span.location >= range.upperBound { break }
            guard span.upperBound <= range.location else { return nil }
            offset -= span.length
        }
        return NSRange(location: offset, length: range.length)
    }
}
