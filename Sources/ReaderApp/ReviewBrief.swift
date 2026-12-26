import Foundation
import ReaderRendering

func reviewBriefString(_ key: String) -> String {
    localized(key, table: "ReviewBrief")
}

/// Local Git excerpts in source order. Only a model can interpret the changes.
/// Each excerpt points into the untouched Markdown, even for repeated passages.
struct ReviewBrief: Sendable, Equatable {
    struct Item: Sendable, Equatable {
        let section: String
        let title: String
        let before: String?
        let current: String?
        let beforeRange: NSRange?
        let currentRange: NSRange?
        var transition: String?

        /// A pair of values has no meaning in isolation. Keep the actual key
        /// or sentence around the change without guessing its language or units.
        var changeTitle: String {
            guard let transition else { return title }
            if let key = setting { return key + " · " + transition }
            let old = transition.components(separatedBy: " → ")[0]
            if let before, !old.isEmpty, let range = before.range(of: old),
                !before[range.upperBound...].contains(old),
                before.trimmingCharacters(in: .whitespacesAndNewlines) != old
            {
                let text = before.replacingCharacters(in: range, with: transition)
                if let styled = try? AttributedString(
                    markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                {
                    return String(styled.characters)
                }
                return text
            }
            return section + " · " + title + " · " + transition
        }
        var setting: String?
    }

    let items: [Item]
    let totalCount: Int
    var omittedCount: Int { totalCount - items.count }

    init(before: String, current: String, path: String, oldPath: String? = nil) {
        let edits = SnapshotEdit.markdown(before: before, current: current)
        totalCount = edits.count
        guard !edits.isEmpty else {
            items = []
            return
        }
        var previous = Sections(before, path: oldPath ?? path)
        var updated = Sections(current, path: path)
        let old = before as NSString
        let new = current as NSString
        var entries = [Item]()
        for edit in edits {
            if Task.isCancelled { break }
            let left = Passage(old, edit.before)
            let right = Passage(new, edit.current)
            guard left != nil || right != nil else { continue }
            var section =
                right.map { updated.section(at: $0.start) }
                ?? previous.section(at: left?.start ?? edit.before.location)
            var common = 0
            for (a, b) in zip(left?.text ?? "", right?.text ?? "") {
                if a != b { break }
                common += 1
            }
            let change = Self.classify(left, right, heading: section.isHeading, common: common)
            let a = left?.excerpt(focus: change.before, common: common)
            let b = right?.excerpt(focus: change.current, common: common)
            if let b, left != nil { section = updated.section(at: b.range.location) }
            entries.append(
                Item(
                    section: section.name, title: reviewBriefString(change.title),
                    before: a?.text, current: b?.text, beforeRange: a?.range, currentRange: b?.range,
                    transition: change.transition,
                    setting: change.transition == nil ? nil : left?.assignment.map { String($0.key) }))
        }
        items = entries
    }

    private struct Change {
        let title: String
        var before: String.Index? = nil
        var current: String.Index? = nil
        var transition: String? = nil
    }

    private static func classify(_ left: Passage?, _ right: Passage?, heading: Bool, common: Int) -> Change {
        guard let left else {
            return Change(title: heading ? "Section added" : "Text added", current: heading ? right?.bodyStart : nil)
        }
        guard let right else {
            return Change(title: heading ? "Section removed" : "Text removed", before: heading ? left.bodyStart : nil)
        }
        let old = left.sample(at: common)
        let new = right.sample(at: common)
        let complete =
            old.startIndex == left.text.startIndex && old.endIndex == left.text.endIndex
            && new.startIndex == right.text.startIndex && new.endIndex == right.text.endIndex
        if complete {
            if let a = left.assignment, let b = right.assignment, a.key == b.key, a.value != b.value {
                let concise = [a.value, b.value].allSatisfy { !$0.isEmpty && $0.count <= 40 }
                return Change(title: "Value changed", transition: concise ? "\(a.value) → \(b.value)" : nil)
            }
            if left.plain == right.plain { return Change(title: "Spacing or emphasis") }
        }
        // Never infer urgency, requirements or intent from vocabulary. Keep
        // the complete wording visible when any other part of a value changed.
        let link = #/(?i)\]\(\s*<?[^\s)>]+|\]:\h*<?[^\s>]+|https?://[^\s)>]+/#
        if old.matches(of: link).map(\.output) != new.matches(of: link).map(\.output) {
            return Change(title: "Link target")
        }
        if complete {
            let number = #/[+−-]?\b\d+(?:[.,]\d+)*\b[%٪]?/#
            let a = old.matches(of: number)
            let b = new.matches(of: number)
            if a.count == b.count,
                let (from, to) = zip(a, b).first(where: { $0.0.output != $0.1.output }),
                old[..<from.range.lowerBound] == new[..<to.range.lowerBound],
                old[from.range.upperBound...] == new[to.range.upperBound...],
                from.output.count <= 40, to.output.count <= 40
            {
                return Change(title: "Value changed", transition: "\(from.output) → \(to.output)")
            }
        }
        return Change(title: "Text changed")
    }
}

private struct Passage {
    let text: String
    let start: Int

    init?(_ source: NSString, _ range: NSRange) {
        guard range.length > 0 else { return nil }
        let raw = source.substring(with: range)
        let body = raw.drop(while: \.isWhitespace)
        guard !body.isEmpty else { return nil }
        start = range.location + body.startIndex.utf16Offset(in: raw)
        text = String(body)
    }

    var bodyStart: String.Index? {
        guard let next = text.firstIndex(where: \.isNewline) else { return nil }
        return text[next...].firstIndex(where: { !$0.isWhitespace })
    }

    // Large generated documents can collapse to one edit. Bound pattern matching
    // around the first difference; indices stay relative to this passage.
    func sample(at common: Int) -> Substring {
        let start = text.index(text.startIndex, offsetBy: max(0, common - 512))
        return text[start...].prefix(2048)
    }

    var plain: String {
        text.replacing("**", with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Only match a complete, bounded assignment. A prose label followed by
    /// a colon is too ambiguous without a quoted scalar on the right.
    var assignment: (key: Substring, value: Substring)? {
        guard text.contains("=") || text.contains(":"),
            let match = text.wholeMatch(
                of:
                    #/(?:\{\h*|(?:let|var|const|export)\h+)?([A-Za-z_][\w.-]*|"[\w.-]+"|'[\w.-]+')\h*([=:])\h*("[^"\r\n]*"|'[^'\r\n]*'|[\w./-]+)\h*[,;}]?\h*\R?/#
            )
        else { return nil }
        let (_, key, separator, literal) = match.output
        let quoted = literal.first == "\"" || literal.first == "'"
        guard separator == "=" || quoted else { return nil }
        return (key, quoted ? literal.dropFirst().dropLast() : literal)
    }

    func excerpt(focus: String.Index?, common: Int) -> (text: String, range: NSRange) {
        // A shared URL prefix can exceed the entire card width. Keep the
        // actual difference in view even if the matched token starts earlier.
        var cursor = max(focus ?? text.startIndex, text.index(text.startIndex, offsetBy: common))
        // A replacement may start at a blank line or at the very end of one side.
        while cursor > text.startIndex, cursor == text.endIndex || text[cursor].isWhitespace {
            text.formIndex(before: &cursor)
        }
        let first = text[..<cursor].lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        let last = text[cursor...].firstIndex(where: \.isNewline) ?? text.endIndex
        let line = text[first..<last]
        let stripped = line.trimmingPrefix(#/^\h*(?:#{1,6}\h+|[-*+]\h+)?/#)
        let content = stripped.isEmpty ? line : stripped
        let lower = max(content.startIndex, text.index(cursor, offsetBy: -52, limitedBy: first) ?? first)
        let slice = text[lower..<last].prefix(148)
        let range = NSRange(slice.startIndex..<slice.endIndex, in: text)
        let value = (lower > content.startIndex ? "…" : "") + slice + (slice.endIndex < last ? "…" : "")
        return (String(value), NSRange(location: start + range.location, length: range.length))
    }
}

/// Walk headings once, in source order. Skip fenced examples and YAML comments.
private struct Sections {
    private let headings: [(offset: Int, name: String)]
    private var index = 0

    init(_ text: String, path: String) {
        let file = (path as NSString).lastPathComponent
        var result = [(-1, file)]
        let metadataLines = ReaderDocumentProperties(markdown: text)?.sourceLineCount ?? 0
        var fence: (marker: Character, length: Int)?
        var lineNumber = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .byLines) { value, range, _, _ in
            lineNumber += 1
            guard lineNumber > metadataLines, let value, !value.hasPrefix("    ") else { return }
            let line = value.drop(while: { $0 == " " })
            guard let first = line.first, first == "#" || first == "`" || first == "~" else { return }
            let count = line.prefix(while: { $0 == first }).count
            let body = line.dropFirst(count)
            if let active = fence {
                if active.marker == first, count >= active.length, body.allSatisfy(\.isWhitespace) { fence = nil }
            } else if first != "#" {
                if count >= 3 { fence = (first, count) }
            } else if count <= 6, body.first?.isWhitespace == true {
                let name = body.drop(while: \.isWhitespace).prefix(80)
                if !name.isEmpty {
                    result.append(
                        (
                            range.lowerBound.utf16Offset(in: text) + value.prefix(while: { $0 == " " }).count,
                            String(name)
                        ))
                }
            }
        }
        headings = result
    }

    mutating func section(at offset: Int) -> (name: String, isHeading: Bool) {
        while index + 1 < headings.count && headings[index + 1].offset <= offset { index += 1 }
        return (headings[index].name, headings[index].offset == offset)
    }
}
