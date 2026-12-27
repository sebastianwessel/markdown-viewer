import Foundation
import ReaderRendering

extension MarkdownWritingInput {
    /// Validate menus and slash suggestions without building a replacement or numbering notes.
    func canInsertExtra(_ format: MarkdownWritingTextView.Format, replacingCommand: Bool) -> Bool {
        guard let selected = Range(selection, in: source),
            String.Index(selected.lowerBound, within: source) != nil,
            String.Index(selected.upperBound, within: source) != nil, alertContext?.quoted == false
        else { return false }
        let line = lines
        let prefix = ns.substring(with: NSRange(line.location..<selection.location))
        guard !Self.insideCode(prefix), !Self.escaped(prefix) else { return false }
        if ns.range(of: "](", range: line).location != NSNotFound,
            enclosingObject(.link) != nil || enclosingObject(.image) != nil
        {
            return false
        }
        switch format {
        case .footnote:
            // The definition will be appended at the end of the document.
            guard !insideFence(MarkdownFence.opening, in: NSRange(0..<ns.length)) else { return false }
            return replacingCommand || selection.length == 0 || validEnd(at: trimmed(selection).upperBound)
        case .details:
            guard !replacingCommand, selection.length > 0 else { return true }
            return validEnd(at: selection.upperBound)
                && ns.range(
                    of: #"</?(?:details|summary)\b"#, options: [.regularExpression, .caseInsensitive], range: selection
                ).location == NSNotFound
        case .divider: return true
        default: return false
        }
    }

    private func validEnd(at index: Int) -> Bool {
        let row = ns.lineRange(for: NSRange(location: index, length: 0))
        let prefix = ns.substring(with: NSRange(row.location..<index))
        return !Self.insideCode(prefix) && !Self.escaped(prefix)
    }

    func extraEdit(_ format: MarkdownWritingTextView.Format, replacingCommand: Bool) -> Edit? {
        guard canInsertExtra(format, replacingCommand: replacingCommand) else { return nil }
        let line = lines
        switch format {
        case .footnote:
            let range = replacingCommand ? selection : NSRange(location: trimmed(selection).upperBound, length: 0)
            return footnote(at: range)
        case .details:
            let body = replacingCommand ? "" : ns.substring(with: selection)
            let title = writingString("detailsSummary")
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            return blockEdit(
                at: selection, opening: "<details>" + newline + "<summary>", focus: title,
                closing: "</summary>" + newline + newline + body + newline + newline + "</details>")
        case .divider:
            let range =
                replacingCommand || selection.length == 0
                ? selection : NSRange(location: line.upperBound, length: 0)
            return blockEdit(at: range, opening: "***", focus: "", closing: "")
        default: return nil
        }
    }

    /// Keep a blank line on each side so adjacent Markdown paragraphs stay outside an inserted block.
    func blockGaps(around range: NSRange) -> (before: String, after: String) {
        let before = ns.substring(to: range.location)
        let after = ns.substring(from: range.upperBound)
        let gap = newline + newline
        return (
            before.isEmpty || before.hasSuffix(gap) ? "" : before.hasSuffix(newline) ? newline : gap,
            after.isEmpty || after.hasPrefix(gap) ? "" : after.hasPrefix(newline) ? newline : gap
        )
    }

    private func blockEdit(at range: NSRange, opening: String, focus: String, closing: String) -> Edit {
        let (left, right) = blockGaps(around: range)
        let start = left + opening
        if closing.isEmpty {
            let gap = newline + newline
            // Leave an insertion point below the rule, before any following paragraph.
            return Edit(
                range: range, text: start + (range.upperBound == ns.length ? gap : right),
                selection: NSRange(location: range.location + start.utf16.count + gap.utf16.count, length: 0))
        }
        return Edit(
            range: range, text: start + focus + closing + right,
            selection: NSRange(location: range.location + start.utf16.count, length: focus.utf16.count))
    }

    private static let noteLabel = try! NSRegularExpression(pattern: #"\[\^([0-9]+)\]"#)

    private func footnote(at range: NSRange) -> Edit {
        let terminated = source.last?.isNewline == true

        // Reserve even unresolved references so adding a definition cannot silently attach to one.
        var used = Set<Int>()
        let raw = ns
        Self.noteLabel.enumerateMatches(in: source, range: NSRange(0..<raw.length)) { match, _, _ in
            if let match, let number = Int(raw.substring(with: match.range(at: 1))) { used.insert(number) }
        }
        var number = 1
        while used.contains(number) { number += 1 }
        let marker = "[^\(number)]"
        let suffix = ns.substring(from: range.upperBound)
        let gap = suffix.hasSuffix(newline + newline) ? "" : suffix.hasSuffix(newline) ? newline : newline + newline
        // One replacement lets AppKit undo the reference and its definition together.
        let start = marker + suffix + gap + marker + ": "
        let placeholder = writingString("footnoteText")
        return Edit(
            range: NSRange(range.location..<ns.length), text: start + placeholder + (terminated ? newline : ""),
            selection: NSRange(location: range.location + start.utf16.count, length: placeholder.utf16.count))
    }
}
