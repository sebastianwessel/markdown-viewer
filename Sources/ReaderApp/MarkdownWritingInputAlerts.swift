import Foundation
import ReaderRendering

extension MarkdownWritingInput {
    struct AlertContext {
        let extent: NSRange
        let quoted: Bool
        let kind: GitHubAlert?
    }

    private static let quotePrefix = try! NSRegularExpression(pattern: #"^ {0,3}>[ \t]?"#)
    private static let quotedFence = try! NSRegularExpression(
        pattern: #"(?m)^ {0,3}>[ \t]? {0,3}"# + MarkdownFence.pattern)
    private static let unsafeLine = try! NSRegularExpression(
        pattern: #"(?m)^ {0,3}(?:\t|>|~{3,}|\x60{3,}| {4})"#)

    private func prefix(in line: NSRange) -> NSRange? {
        Self.quotePrefix.firstMatch(in: source, range: line)?.range
    }

    var insideQuotedFence: Bool {
        insideFence(Self.quotedFence, in: NSRange(0..<lines.location))
    }

    var insideFrontMatter: Bool {
        let selected = lines
        if let header = ReaderDocumentProperties(markdown: source) {
            var end = 0
            for _ in 0..<header.sourceLineCount {
                end = ns.lineRange(for: NSRange(location: end, length: 0)).upperBound
                if end > selected.location { return true }
            }
        }
        return false
    }

    /// Find a single explicit quote block. Never infer ownership of unmarked
    /// continuation lines or consume adjacent prose, code or front matter.
    func resolveAlertContext() -> AlertContext? {
        let selected = lines
        guard !insideFence, !insideFrontMatter else { return nil }
        var extent = ns.lineRange(for: NSRange(location: selected.location, length: 0))
        guard prefix(in: extent) != nil else {
            guard Self.unsafeLine.firstMatch(in: source, range: selected) == nil else { return nil }
            return AlertContext(extent: selected, quoted: false, kind: nil)
        }
        while extent.location > 0 {
            let previous = ns.lineRange(for: NSRange(location: extent.location - 1, length: 0))
            guard prefix(in: previous) != nil else { break }
            extent = NSUnionRange(previous, extent)
        }
        guard !insideFence(Self.quotedFence, in: NSRange(extent.location..<selected.location)),
            Self.quotedFence.firstMatch(in: source, range: selected) == nil
        else { return nil }
        while extent.upperBound < ns.length {
            let next = ns.lineRange(for: NSRange(location: extent.upperBound, length: 0))
            guard prefix(in: next) != nil else { break }
            extent = NSUnionRange(extent, next)
        }
        let block = Self(source: source, selection: extent).lines
        guard selected.upperBound <= block.upperBound, let lead = prefix(in: block) else { return nil }
        let first = ns.lineRange(for: NSRange(location: block.location, length: 0))
        let marker = ns.substring(with: NSRange(lead.upperBound..<first.upperBound))
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kind = GitHubAlert.allCases.first { marker == "[!\($0.rawValue)]" }
        return AlertContext(extent: block, quoted: true, kind: kind)
    }

    func alertEdit(_ format: MarkdownWritingTextView.Format, replacingCommand: Bool) -> Edit? {
        guard let context = alertContext else { return nil }
        let extent = context.extent
        let first = ns.lineRange(for: NSRange(location: extent.location, length: 0))
        let body = context.kind == nil ? extent.location : min(first.upperBound, extent.upperBound)
        // A quote next door would absorb the marker. Markdown also treats
        // prose directly after a quote as a lazy continuation of its body.
        let precedingQuote =
            extent.location > 0
            && prefix(in: ns.lineRange(for: NSRange(location: extent.location - 1, length: 0))) != nil
        let next = ns.lineRange(for: extent).upperBound
        let needsGap =
            !context.quoted && next < ns.length
            && !ns.substring(with: ns.lineRange(for: NSRange(location: next, length: 0))).allSatisfy(\.isWhitespace)
        var edits: [(NSRange, String)] = []
        func insert(_ text: String, at index: Int) { edits.append((NSRange(location: index, length: 0), text)) }
        switch format {
        case .alert(let kind):
            let marker = "> [!\(kind.rawValue.uppercased())]"
            if let original = context.kind {
                if original != kind || body == extent.upperBound {
                    let head = Self(source: source, selection: first).lines
                    edits.append((head, marker + (body == extent.upperBound ? newline + "> " : "")))
                }
            } else {
                insert((precedingQuote ? newline : "") + marker + newline, at: extent.location)
            }
        case .alertQuote, .alertPlain:
            guard context.kind != nil else { return nil }
            edits.append((NSRange(extent.location..<body), ""))
        default: return nil
        }
        if !context.quoted || format == .alertPlain {
            var cursor = body
            repeat {
                let row = ns.lineRange(for: NSRange(location: cursor, length: 0))
                if context.quoted {
                    if let prefix = prefix(in: row), cursor < extent.upperBound { edits.append((prefix, "")) }
                } else {
                    insert("> ", at: cursor)
                }
                cursor = row.upperBound
            } while cursor < extent.upperBound
        }
        if replacingCommand {
            guard selection.location >= body, selection.upperBound <= extent.upperBound else { return nil }
            edits.append((selection, ""))
        }
        // Keep the command one undoable edit. Translate both ends of a
        // partial selection through the exact marker changes, in UTF-16.
        guard let firstEdit = edits.first, let lastEdit = edits.last else { return nil }
        let range = NSRange(firstEdit.0.location..<(needsGap ? extent.upperBound : lastEdit.0.upperBound))
        let result = NSMutableString()
        var start = selection.location
        var end = replacingCommand ? start : selection.upperBound
        var offset = range.location
        for (span, value) in edits {
            guard span.location >= offset else { return nil }
            result.append(ns.substring(with: NSRange(offset..<span.location)))
            result.append(value)
            offset = span.upperBound
            let change = value.utf16.count - span.length
            if span.location <= selection.location {
                start += change + max(0, span.upperBound - selection.location)
            }
            if span.location < selection.upperBound {
                end += change + max(0, span.upperBound - selection.upperBound)
            }
        }
        if needsGap {
            result.append(ns.substring(with: NSRange(offset..<extent.upperBound)))
            result.append(newline)
        }
        let selected = NSRange(
            location: start, length: selection.length == 0 || replacingCommand ? 0 : max(0, end - start))
        return Edit(range: range, text: result as String, selection: selected)
    }

    func continueQuote(_ line: String, relative: Int) -> Edit? {
        guard let prefix = prefix(in: lines), relative >= prefix.length, !insideFence, !insideFrontMatter else {
            return nil
        }
        let rest = (line as NSString).substring(from: prefix.length)
        if rest.allSatisfy(\.isWhitespace) {
            // A blank line ends Markdown's lazy block quote continuation.
            return Edit(
                range: lines, text: newline,
                selection: NSRange(location: lines.location + newline.utf16.count, length: 0))
        }
        let text = newline + (line as NSString).substring(to: prefix.length)
        return Edit(
            range: selection, text: text,
            selection: NSRange(location: selection.location + text.utf16.count, length: 0))
    }
}
