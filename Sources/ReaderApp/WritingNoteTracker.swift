import Foundation
import ReaderRendering

/// Draft-only coordinates. Never modify a saved anchor or reinterpret a
/// rendered selection as an offset in the Markdown.
struct WritingNoteTracker {
    enum State { case current, changed, unplaced, document }

    struct Entry {
        let note: ReviewNote
        var range: NSRange?
        var state: State
    }

    private(set) var entries: [Entry]
    private let baseline: [Entry]
    private let original: String
    private var text: String
    private var checkpoints: [(size: Int, digest: String, entries: [Entry])] = []

    // Foundation can construct a Range with an endpoint inside an emoji.
    // The editor must only select complete user-perceived characters.
    private static func selection(_ span: NSRange, in text: String) -> Range<String.Index>? {
        guard let range = Range(span, in: text),
            String.Index(range.lowerBound, within: text) != nil,
            String.Index(range.upperBound, within: text) != nil
        else { return nil }
        return range
    }

    func changedText(for entry: Entry) -> String? {
        guard entry.state == .changed, let span = entry.range, let range = Self.selection(span, in: text) else {
            return nil
        }
        return String(text[range])
    }

    /// Source is the exact file as read. The editor removes the BOM and
    /// normalizes line breaks, including breaks inside a multiline selection.
    init(notes: [ReviewNote], source: String) {
        guard !notes.isEmpty else {
            text = ""
            original = ""
            entries = []
            baseline = []
            return
        }
        let digest = PassageAnchor.fingerprint(source)
        let bom = source.utf8.starts(with: [0xef, 0xbb, 0xbf]) ? 1 : 0
        let normalized = MarkdownDraft.normalized(String(source.dropFirst(bom)))
        let lineBreaks = source.utf8.contains(13)
        let length = source.utf16.count
        let initial = notes.map { note -> Entry in
            let missing = Entry(note: note, range: nil, state: .unplaced)
            if let info = note.source, info.side != "current" { return missing }
            if note.isDocument { return Entry(note: note, range: nil, state: .document) }
            guard let info = note.source, info.digest == digest, let raw = info.range,
                raw.location >= bom, raw.location <= length, raw.length > 0, raw.length <= length - raw.location,
                let selection = Self.selection(raw, in: source)
            else { return missing }
            var range = NSRange(location: raw.location - bom, length: raw.length)
            if lineBreaks {
                let prefix = source[..<selection.lowerBound].dropFirst(bom)
                range.location = MarkdownDraft.normalized(String(prefix)).utf16.count
                range.length = MarkdownDraft.normalized(String(source[selection])).utf16.count
            }
            return Entry(note: note, range: range, state: .current)
        }
        original = normalized
        text = normalized
        baseline = initial
        entries = initial
    }

    /// Keep locations established by actual keystrokes when a different
    /// comment changes. The final draft alone can contain repeated lines.
    mutating func refresh(notes: [ReviewNote], source: String, current: String) {
        let previous = Dictionary(uniqueKeysWithValues: entries.map { ($0.note.id, $0) })
        var next = Self(notes: notes, source: source)
        next.update(current)
        for index in next.entries.indices {
            let note = next.entries[index].note
            guard let prior = previous[note.id], prior.note.source == note.source,
                prior.note.anchor == note.anchor, prior.note.isDocument == note.isDocument
            else { continue }
            next.entries[index].range = prior.range
            next.entries[index].state = prior.state
        }
        self = next
    }

    /// The edited range is in the new text, as reported by NSTextStorage.
    /// Without it, identical insertions or deletions can have several equally
    /// valid locations. A note must not silently jump to a surviving copy.
    mutating func update(_ next: String, editedRange: NSRange? = nil) {
        defer { text = next }
        guard !entries.isEmpty else { return }
        let size = next.utf8.count
        if text.utf8.count == size, text.utf8.elementsEqual(next.utf8) { return }
        if original.utf8.count == size, original.utf8.elementsEqual(next.utf8) {
            entries = baseline
            checkpoints.removeAll()
            return
        }
        if checkpoints.contains(where: { $0.size == size }) {
            let digest = PassageAnchor.fingerprint(next)
            if let saved = checkpoints.lastIndex(where: { $0.digest == digest }) {
                entries = checkpoints[saved].entries
                // Discard the abandoned edit branch. Two different deletions
                // of identical lines can produce exactly the same bytes.
                checkpoints.removeSubrange(saved...)
                return
            }
        }
        let change = Change(from: text, to: next, editedRange: editedRange)
        // Undo of a footnote can restore a slash command and remove a distant
        // definition at once. Preserve the pre-command positions for that case.
        var remember = change.insertedFootnote
        let previous = entries
        for index in entries.indices {
            guard let range = entries[index].range else { continue }
            let mapped = change.map(range, from: text, to: next)
            entries[index].range = mapped.range
            if mapped.state == .current { continue }
            remember = true
            entries[index].state = mapped.state
            if let span = mapped.range, let current = Self.selection(span, in: next),
                let saved = baseline[index].range, let start = Self.selection(saved, in: original),
                next[current].utf8.elementsEqual(original[start].utf8)
            {
                entries[index].state = .current
            }
        }
        // Undoing a deletion cannot be inferred from offsets. Remember only
        // small snapshots of placements, never a copy of each draft.
        if remember {
            if checkpoints.count == 16 { checkpoints.removeFirst() }
            checkpoints.append((text.utf8.count, PassageAnchor.fingerprint(text), previous))
        }
    }

    private struct Change {
        let old: NSRange
        let new: NSRange
        let ambiguous: Bool
        private(set) var insertedFootnote = false

        init(from before: String, to after: String, editedRange: NSRange?) {
            let a = before as NSString
            let b = after as NSString
            let delta = b.length - a.length
            if let edit = editedRange, edit.location >= 0, edit.location <= min(a.length, b.length),
                edit.length >= max(0, delta), edit.length <= b.length - edit.location
            {
                let replaced = NSRange(location: edit.location, length: edit.length - delta)
                if edit.upperBound == b.length, let insertion = Self.footnote(from: a, old: replaced, to: b, new: edit)
                {
                    // The appended definition is beyond every existing note. Track
                    // just the reference at the caret or in place of a slash command.
                    old = insertion.trigger
                    new = insertion.reference
                    insertedFootnote = true
                } else {
                    old = replaced
                    new = edit
                }
                ambiguous = false
                return
            }
            let limit = min(a.length, b.length)
            var left = 0
            var right = 0
            while left < limit && a.character(at: left) == b.character(at: left) { left += 1 }
            while right < limit && a.character(at: a.length - right - 1) == b.character(at: b.length - right - 1) {
                right += 1
            }
            // Take the union of possible edit sites in a run of repeated text.
            ambiguous = left + right > limit && delta != 0
            let start = min(left, limit - right)
            let suffix = min(right, limit - left)
            old = NSRange(start..<(a.length - suffix))
            new = NSRange(start..<(b.length - suffix))
        }

        private static let reference = try! NSRegularExpression(pattern: #"^\[\^[0-9]+\]"#)

        private static func footnote(from a: NSString, old: NSRange, to b: NSString, new: NSRange)
            -> (trigger: NSRange, reference: NSRange)?
        {
            guard old.length > 0, new.length >= 4, b.character(at: new.location) == 91,
                let marker = reference.firstMatch(in: b as String, range: new)?.range
            else { return nil }
            let label = b.substring(with: marker)
            let definition = b.range(of: "\n\n" + label + ": ", options: [.literal, .backwards], range: new)
            guard definition.location != NSNotFound, definition.location >= marker.upperBound else { return nil }
            let tail = a.substring(with: old)
            let unchanged = b.substring(with: NSRange(marker.upperBound..<(definition.location + 2)))
            // Text immediately after the caret may also begin with letters.
            // Infer the replaced command from the exact surviving suffix.
            let gap = tail.hasSuffix("\n\n") ? "" : tail.hasSuffix("\n") ? "\n" : "\n\n"
            let length = old.length + gap.utf16.count - unchanged.utf16.count
            guard length >= 0, length <= old.length,
                let command = Range(NSRange(location: 0, length: length), in: tail),
                length == 0 || (tail.hasPrefix("/") && tail[command].dropFirst().allSatisfy(\.isLetter)),
                unchanged.utf8.elementsEqual((String(tail[command.upperBound...]) + gap).utf8)
            else { return nil }
            return (NSRange(location: old.location, length: length), marker)
        }

        func map(_ range: NSRange, from before: String, to after: String) -> (range: NSRange?, state: State) {
            let delta = new.length - old.length
            let span: NSRange
            if old.upperBound <= range.location {
                span = NSRange(location: range.location + delta, length: range.length)
            } else if old.location >= range.upperBound {
                span = range
            } else if ambiguous {
                // A shared first character can make a prefix insertion look
                // ambiguous even when only one complete selection survives.
                guard delta > 0 else { return (nil, .unplaced) }
                let area = NSRange(location: range.location, length: range.length + delta)
                let candidates = (after as NSString).substring(with: area) as NSString
                guard let match = candidates.uniqueRange(of: (before as NSString).substring(with: range)) else {
                    return (nil, .unplaced)
                }
                span = NSRange(location: range.location + match.location, length: range.length)
            } else if old.location <= range.location, old.upperBound >= range.upperBound {
                // A formatting command may replace an entire selection with
                // the same Markdown wrapped in emphasis, a link or a heading.
                let selected = (before as NSString).substring(with: old)
                let replacement = (after as NSString).substring(with: new) as NSString
                if let kept = replacement.uniqueRange(of: selected),
                    Self.wraps(replacement, around: kept)
                {
                    span = NSRange(location: range.location + kept.location, length: range.length)
                } else if let inner = (selected as NSString).uniqueRange(of: replacement as String),
                    old.location + inner.location <= range.location,
                    range.upperBound <= old.location + inner.upperBound
                {
                    span = NSRange(location: range.location - inner.location, length: range.length)
                } else {
                    return (old == range && new.length > 0 && selection(new, in: after) != nil ? new : nil, .changed)
                }
            } else {
                let start = old.location < range.location ? new.upperBound : range.location
                let end = old.upperBound > range.upperBound ? new.location : range.upperBound + delta
                let updated = NSRange(start..<end)
                return (selection(updated, in: after) == nil ? nil : updated, .changed)
            }
            if selection(span, in: after) == nil {
                let combined = (after as NSString).rangeOfComposedCharacterSequences(for: span)
                return (selection(combined, in: after) == nil ? nil : combined, .changed)
            }
            guard let was = selection(range, in: before), let now = selection(span, in: after),
                before[was].utf8.elementsEqual(after[now].utf8)
            else { return (nil, .unplaced) }
            return (span, .current)
        }

        private static func wraps(_ replacement: NSString, around range: NSRange) -> Bool {
            let prefix = replacement.substring(to: range.location)
            let suffix = replacement.substring(from: range.upperBound)
            if prefix == "[", suffix.hasPrefix("]("), suffix.hasSuffix(")") { return true }
            if suffix.isEmpty {
                return ["# ", "## ", "### ", "#### ", "##### ", "###### ", "> ", "- ", "- [ ] ", "1. "]
                    .contains(prefix)
            }
            if ["<kbd>", "<ins>", "<sup>", "<sub>"].contains(prefix) {
                return suffix == "</" + prefix.dropFirst()
            }
            if prefix.drop(while: { $0 == "\n" }).hasPrefix("<details>\n<summary>"),
                prefix.hasSuffix("</summary>\n\n"), suffix.hasPrefix("\n\n</details>"),
                suffix.dropFirst("\n\n</details>".count).allSatisfy({ $0 == "\n" })
            {
                return true
            }
            return prefix == suffix && ["*", "**", "_", "__", "~~", "`", "$"].contains(prefix)
                || prefix.hasPrefix("```") && prefix.hasSuffix("\n") && suffix == "\n" + prefix.dropLast()
        }
    }
}
