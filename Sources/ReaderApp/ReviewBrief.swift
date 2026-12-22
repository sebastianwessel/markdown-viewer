import Foundation
import ReaderRendering

func reviewBriefString(_ key: String) -> String {
    localized(key, table: "ReviewBrief")
}

/// A short reading order for this comparison. The renderer owns the actual diff.
/// Each excerpt points into the untouched Markdown, even for repeated passages.
struct ReviewBrief: Sendable, Equatable {
    enum Priority: Int, Sendable, CaseIterable {
        case high, normal, low

        var title: String {
            switch self {
            case .high: reviewBriefString("Check first")
            case .normal: reviewBriefString("Review")
            case .low: reviewBriefString("Formatting")
            }
        }
    }

    struct Item: Sendable, Equatable {
        let section: String
        let priority: Priority
        let title: String
        let rationale: String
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
        // Stable priority buckets preserve source order and keep the full
        // reading list linear even when a file has hundreds of short edits.
        var entries = [[Item]](repeating: [], count: Priority.allCases.count)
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
            entries[change.priority.rawValue].append(
                Item(
                    section: section.name, priority: change.priority,
                    title: reviewBriefString(change.title), rationale: reviewBriefString(change.reason),
                    before: a?.text, current: b?.text, beforeRange: a?.range, currentRange: b?.range,
                    transition: change.transition,
                    setting: change.transition == nil ? nil : left?.assignment.map { String($0.key) }))
        }
        items = entries.flatMap { $0 }
    }

    private struct Change {
        let priority: Priority
        let title: String
        let reason: String
        var before: String.Index? = nil
        var current: String.Index? = nil
        var transition: String? = nil
    }

    private static func classify(_ left: Passage?, _ right: Passage?, heading: Bool, common: Int) -> Change {
        if heading, left == nil {
            return Change(
                priority: .normal, title: "Section added", reason: "Check how the new section fits the document.",
                current: right?.bodyStart)
        }
        if heading, right == nil {
            return Change(
                priority: .high, title: "Section removed", reason: "Check whether readers still need this section.",
                before: left?.bodyStart)
        }
        let old = left?.sample(at: common) ?? ""
        let new = right?.sample(at: common) ?? ""
        if let left, let right, old.endIndex == left.text.endIndex, new.endIndex == right.text.endIndex,
            old.startIndex == left.text.startIndex, new.startIndex == right.text.startIndex
        {
            if let a = left.assignment, let b = right.assignment, a.key == b.key, a.value != b.value {
                let concise = [a.value, b.value].allSatisfy { !$0.isEmpty && $0.count <= 40 }
                return Change(
                    priority: .high, title: "Value changed",
                    reason: "Verify the value and its unit or default setting.",
                    transition: concise ? "\(a.value) → \(b.value)" : nil
                )
            }
            if left.plain == right.plain {
                return Change(
                    priority: .low, title: "Spacing or emphasis", reason: "Check the rendered layout and line breaks.")
            }
        }
        // Compare tokens on both sides. A paragraph containing an unchanged
        // number or link alone is not evidence that the value or target changed.
        for rule in rules {
            let a = old.matches(of: rule.pattern)
            let b = new.matches(of: rule.pattern)
            let common = zip(a, b).prefix { $0.0.output == $0.1.output }.count
            if common < a.count || common < b.count {
                // Only pair values when the surrounding sentence is identical.
                // An inserted step or differently named limit can shift token positions.
                var transition: String?
                if rule.title == "Value changed", a.count == b.count,
                    old[..<a[common].range.lowerBound] == new[..<b[common].range.lowerBound],
                    old[a[common].range.upperBound...] == new[b[common].range.upperBound...],
                    a[common].output.count <= 40, b[common].output.count <= 40
                {
                    transition = "\(a[common].output) → \(b[common].output)"
                }
                return Change(
                    priority: .high, title: rule.title, reason: rule.reason,
                    before: a.indices.contains(common) ? a[common].range.lowerBound : nil,
                    current: b.indices.contains(common) ? b[common].range.lowerBound : nil,
                    transition: transition)
            }
        }
        if left == nil {
            return Change(priority: .normal, title: "Text added", reason: "Check the new guidance in context.")
        }
        if right == nil {
            return Change(priority: .normal, title: "Text removed", reason: "Check what readers will no longer see.")
        }
        return Change(
            priority: .normal, title: "Wording changed", reason: "Compare how each version describes this point.")
    }

    private static let rules: [(pattern: Regex<Substring>, title: String, reason: String)] = [
        (
            #/(?i)\b(?:must|shall|should|may|can|cannot|required|optional|prohibited|never|not|only|muss|müssen|darf|dürfen|soll|sollte|nicht|nie|nur|erforderlich|verboten)\b/#,
            "Requirement wording", "Check what readers must, may or must not do."
        ),
        (
            #/(?i)\]\(\s*<?[^\s)>]+|\]:\h*<?[^\s>]+|https?://[^\s)>]+/#,
            "Link target", "Check the destination, even if the label looks the same."
        ),
        (
            #/(?i)\b(?:true|false|enabled|disabled|v?\d+(?:[.,]\d+)*(?:\h?(?:[kmgt]?i?b|ms|s|m|h|days?|hours?|minutes?|seconds?|tage[n]?|stunden|minuten|sekunden))?)\b%?/#,
            "Value changed", "Verify the value and its unit or default setting."
        ),
    ]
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
