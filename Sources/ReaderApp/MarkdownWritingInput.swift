import Foundation
import ReaderRendering

/// All offsets are UTF-16, matching NSTextView and the saved source selections.
final class MarkdownWritingInput {
    struct Edit {
        let range: NSRange
        let text: String
        let selection: NSRange
        var pairedOpening: String?
    }

    let source: String
    let selection: NSRange
    let ns: NSString
    // One immutable selection snapshot serves every alert and insertion
    // command. Resolving a quote can require scanning all preceding fences.
    private(set) lazy var alertContext = resolveAlertContext()

    init(source: String, selection: NSRange) {
        self.source = source
        self.selection = selection
        ns = source as NSString
    }

    // Double-click and drag selections often include surrounding spaces.
    // Keep them outside emphasis and object markers so the result still parses.
    func trimmed(_ range: NSRange) -> NSRange {
        guard range.length > 0 else { return range }
        let content = CharacterSet.whitespacesAndNewlines.inverted
        let first = ns.rangeOfCharacter(from: content, range: range)
        guard first.location != NSNotFound else { return range }
        return NSUnionRange(first, ns.rangeOfCharacter(from: content, options: .backwards, range: range))
    }

    var lines: NSRange {
        var start = 0
        var end = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &end, for: selection)
        return NSRange(location: start, length: end - start)
    }

    var newline: String {
        let range = ns.lineRange(for: selection)
        let end = NSMaxRange(lines)
        if NSMaxRange(range) > end {
            return ns.substring(with: NSRange(location: end, length: NSMaxRange(range) - end))
        }
        let start = range.location
        if start >= 2, ns.character(at: start - 2) == 13, ns.character(at: start - 1) == 10 { return "\r\n" }
        if start > 0, ns.character(at: start - 1) == 13 { return "\r" }
        return "\n"
    }

    func format(_ format: MarkdownWritingTextView.Format, replacingCommand: Bool = false) -> Edit {
        let body = replacingCommand ? "" : ns.substring(with: selection)
        switch format {
        case .bold: return wrapped(body, with: "**")
        case .italic: return wrapped(body, with: "*")
        case .strike: return wrapped(body, with: "~~")
        case .code: return wrapped(body, with: "`")
        case .formula: return wrapped(body, with: "$")
        case .inlineTag(let name):
            return tagged(body, name: name)
        case .footnote, .details, .divider:
            return extraEdit(format, replacingCommand: replacingCommand)
                ?? Edit(range: NSRange(location: selection.location, length: 0), text: "", selection: selection)
        case .alert, .alertQuote, .alertPlain:
            return alertEdit(format, replacingCommand: replacingCommand)
                ?? Edit(range: NSRange(location: selection.location, length: 0), text: "", selection: selection)
        case .quote where alertContext?.kind != nil:
            return alertEdit(.alertQuote, replacingCommand: replacingCommand)
                ?? Edit(range: NSRange(location: selection.location, length: 0), text: "", selection: selection)
        case .codeBlock:
            let range = lines
            let content = replacingCommand ? "" : ns.substring(with: range)
            let longest = content.split(omittingEmptySubsequences: true) { $0 != "`" }.map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: max(3, longest + 1))
            let prefix = fence + newline
            let suffix = newline + fence
            let width = prefix.utf16.count
            if !replacingCommand, range.location >= width, NSMaxRange(range) + width <= ns.length {
                let outer = NSRange(location: range.location - width, length: range.length + width * 2)
                if ns.substring(with: outer) == prefix + content + suffix {
                    return Edit(
                        range: outer, text: content, selection: NSRange(location: outer.location, length: range.length))
                }
            }
            if replacingCommand {
                let leading = selection.location == range.location ? "" : newline
                let trailing = NSMaxRange(selection) == NSMaxRange(range) ? "" : newline
                let caret = selection.location + (leading + prefix).utf16.count
                return Edit(
                    range: selection, text: leading + prefix + suffix + trailing,
                    selection: NSRange(location: caret, length: 0))
            }
            let inner = NSRange(location: range.location + prefix.utf16.count, length: content.utf16.count)
            return Edit(range: range, text: prefix + content + suffix, selection: inner)
        case .heading, .bullet, .task, .quote, .numbered:
            return prefixed(format, replacingCommand: replacingCommand)
        }
    }

    private func tagged(_ body: String, name: String) -> Edit {
        let start = "<" + name + ">"
        let end = "</" + name + ">"
        let wrapped = start + body + end
        let outer = NSRange(location: selection.location - start.utf16.count, length: wrapped.utf16.count)
        if body.utf16.count == selection.length, selection.location >= start.utf16.count,
            outer.upperBound <= ns.length, ns.substring(with: outer) == wrapped
        {
            return Edit(
                range: outer, text: body, selection: NSRange(location: outer.location, length: body.utf16.count))
        }
        if body.hasPrefix(start), body.hasSuffix(end) {
            let inner = String(body.dropFirst(start.count).dropLast(end.count))
            return Edit(
                range: selection, text: inner,
                selection: NSRange(location: selection.location, length: inner.utf16.count))
        }
        return Edit(
            range: selection, text: wrapped,
            selection: NSRange(location: selection.location + start.utf16.count, length: body.utf16.count))
    }

    private func wrapped(_ body: String, with marker: String) -> Edit {
        let content = trimmed(selection)
        if content != selection {
            return Self(source: source, selection: content).wrapped(ns.substring(with: content), with: marker)
        }
        let width = marker.utf16.count
        let start = selection.location
        let end = NSMaxRange(selection)
        let outer = NSRange(location: start - width, length: selection.length + 2 * width)
        func unwrapped(_ range: NSRange, _ content: String) -> Edit {
            Edit(range: range, text: content, selection: NSRange(location: range.location, length: content.utf16.count))
        }
        if body.utf16.count >= 2 * width,
            (body as NSString).substring(with: NSRange(location: 0, length: width)) == marker,
            (body as NSString).substring(with: NSRange(location: body.utf16.count - width, length: width)) == marker,
            marker != "*" || !body.hasPrefix("**") || body.hasPrefix("***")
        {
            let content = (body as NSString).substring(
                with: NSRange(location: width, length: body.utf16.count - 2 * width))
            return unwrapped(selection, content)
        }
        if body.utf16.count == selection.length, start >= width, end + width <= ns.length,
            ns.substring(with: outer) == marker + body + marker,
            marker != "*" || start < 2 || ns.character(at: start - 2) != 42
                || (start >= 3 && ns.character(at: start - 3) == 42)
        {
            return unwrapped(outer, body)
        }
        return surround(body, with: marker, closing: marker)
    }

    private func surround(_ body: String, with opening: String, closing: String) -> Edit {
        Edit(
            range: selection, text: opening + body + closing,
            selection: NSRange(location: selection.location + opening.utf16.count, length: body.utf16.count),
            pairedOpening: opening)
    }

    static let pairs = ["[": "]", "(": ")", "{": "}", "`": "`", "*": "*", "_": "_", "~": "~"]

    func completion(for key: String, beforeClosingMarker: Bool) -> Edit? {
        guard let closing = Self.pairs[key] else { return nil }
        let line = lines
        var prefix = ns.substring(with: NSRange(line.location..<selection.location))
        let doubled = selection.length == 0 && (key == "*" || key == "_" || key == "~")
        if doubled {
            // Leave a single asterisk available for a list. A third marker
            // starts a rule or fence, never another inline pair.
            guard prefix.hasSuffix(key) else { return nil }
            prefix.removeLast()
            if let previous = prefix.last, !previous.isWhitespace, !"([{>“‘".contains(previous) { return nil }
        }
        if !beforeClosingMarker, selection.length == 0, selection.location < line.upperBound {
            let next = ns.character(at: selection.location)
            guard let scalar = UnicodeScalar(next),
                scalar.properties.isWhitespace || ")]}.,;:!?".unicodeScalars.contains(scalar)
            else { return nil }
        }
        guard !prefix.hasSuffix("`"), !Self.escaped(prefix), !Self.insideCode(prefix), !insideFence
        else { return nil }
        if doubled {
            return Edit(
                range: selection, text: key + closing + closing,
                selection: NSRange(location: selection.location + 1, length: 0), pairedOpening: key + key)
        }
        return surround(ns.substring(with: selection), with: key, closing: closing)
    }

    static func escaped(_ prefix: some StringProtocol) -> Bool {
        !prefix.reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2)
    }

    // A code span closes only on a matching run of backticks. Outside code,
    // backslashes can escape a backtick. Inside it, backslashes are literal.
    static func insideCode(_ prefix: some StringProtocol) -> Bool {
        var rest = prefix[...]
        var delimiter = 0
        while let tick = rest.firstIndex(of: "`") {
            if delimiter == 0, escaped(rest[..<tick]) {
                rest = rest[rest.index(after: tick)...]
                continue
            }
            rest = rest[tick...]
            let width = rest.prefix(while: { $0 == "`" }).count
            rest = rest.dropFirst(width)
            if delimiter == 0 { delimiter = width } else if delimiter == width { delimiter = 0 }
        }
        return delimiter != 0
    }

    private static let list = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:([-+*])|([0-9]{1,9})([.)]))([ \t]+)(\[[ xX]\][ \t]+)?"#)

    private func prefixed(_ format: MarkdownWritingTextView.Format, replacingCommand: Bool) -> Edit {
        let range = lines
        let content = NSMutableString(string: ns.substring(with: range))
        if replacingCommand {
            content.deleteCharacters(
                in: NSRange(location: selection.location - range.location, length: selection.length))
        }
        var rows: [(indent: String, old: String, prefix: String, text: Substring, end: String, applied: Bool)] = []
        var offset = 0
        var number = 1
        let blank = (content as String).allSatisfy(\.isWhitespace)
        repeat {
            var end = 0
            var stop = 0
            content.getLineStart(nil, end: &end, contentsEnd: &stop, for: NSRange(location: offset, length: 0))
            let line = content.substring(with: NSRange(location: offset, length: stop - offset))
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            let text = String(line.dropFirst(indent.count))
            var old = ""
            var prefix = ""
            if case .heading(let headingLevel) = format {
                prefix = String(repeating: "#", count: headingLevel) + " "
                if let match = text.range(of: #"^#{1,6}[ \t]+"#, options: .regularExpression) {
                    old = String(text[match])
                }
            } else if format == .quote {
                prefix = "> "
                if text.hasPrefix("> ") || text == ">" { old = String(text.prefix(2)) }
            } else {
                if let match = Self.list.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) {
                    old = (text as NSString).substring(with: match.range)
                }
                switch format {
                case .numbered: prefix = "\(number). "
                case .task: prefix = "- [ ] "
                default: prefix = "- "
                }
            }
            let applied = old == prefix || old == ">" || (format == .task && old.lowercased() == "- [x] ")
            // A blank line separates items, but it continues a quote.
            let skipped = text.isEmpty && !blank
            if skipped, format != .quote { prefix = "" }
            let ending = content.substring(with: NSRange(location: stop, length: end - stop))
            rows.append((indent, old, prefix, text.dropFirst(old.count), ending, applied || skipped))
            offset = end
            if !skipped { number += 1 }
        } while offset < content.length
        // One line without the format means that the selection doesn't have it yet.
        let removing = rows.allSatisfy(\.applied)
        let result = NSMutableString()
        for row in rows {
            let prefix = removing ? "" : row.applied && !row.old.isEmpty ? row.old : row.prefix
            result.append(row.indent + prefix + row.text + row.end)
        }

        let caret = max(range.location, selection.location + result.length - content.length)
        let selected =
            selection.length == 0 || replacingCommand
            ? NSRange(location: caret, length: 0)
            : NSRange(location: range.location, length: result.length)
        return Edit(range: range, text: result as String, selection: selected)
    }

    var insideFence: Bool {
        insideFence(MarkdownFence.opening, in: NSRange(0..<lines.location))
    }

    func insideFence(_ pattern: NSRegularExpression, in range: NSRange) -> Bool {
        var open: String?
        pattern.enumerateMatches(in: source, range: range) { [ns] match, _, _ in
            guard let match else { return }
            let marker = ns.substring(with: match.range(at: 1))
            if let opening = open {
                if marker.hasPrefix(opening), ns.substring(with: match.range(at: 2)).allSatisfy(\.isWhitespace) {
                    open = nil
                }
            } else {
                open = marker
            }
        }
        return open != nil
    }

    func continuation() -> Edit? {
        guard selection.length == 0 else { return nil }
        let range = lines
        let line = ns.substring(with: range)
        let relative = selection.location - range.location
        if let edit = continueQuote(line, relative: relative) { return edit }
        if relative == range.length,
            let fence = MarkdownFence.opening.firstMatch(in: line, range: NSRange(location: 0, length: range.length)),
            !insideFence, NSMaxRange(range) == ns.length
        {
            let marker = (line as NSString).substring(with: fence.range(at: 1))
            return Edit(
                range: selection, text: newline + newline + marker,
                selection: NSRange(location: selection.location + newline.utf16.count, length: 0))
        }
        guard let match = Self.list.firstMatch(in: line, range: NSRange(location: 0, length: range.length)),
            relative >= match.range.length, !insideFence
        else { return nil }
        func group(_ index: Int) -> String {
            (line as NSString).substring(with: match.range(at: index))
        }
        if line.dropFirst(match.range.length).allSatisfy(\.isWhitespace) {
            return Edit(range: range, text: "", selection: NSRange(location: range.location, length: 0))
        }
        let marker = match.range(at: 2).location != NSNotFound ? group(2) : "\((Int(group(3)) ?? 0) + 1)" + group(4)
        let task = match.range(at: 6).location == NSNotFound ? "" : "[ ] "
        let text = newline + group(1) + marker + group(5) + task
        return Edit(
            range: selection, text: text, selection: NSRange(location: selection.location + text.utf16.count, length: 0)
        )
    }

    func commandRange() -> NSRange? {
        guard selection.length == 0, selection.location > 0 else { return nil }
        let line = lines
        let prefix = ns.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        guard let slash = prefix.lastIndex(of: "/"),
            slash == prefix.startIndex || prefix[prefix.index(before: slash)].isWhitespace,
            prefix[slash...].dropFirst().allSatisfy(\.isLetter), !insideFence,
            !Self.insideCode(prefix[..<slash])
        else { return nil }
        let width = prefix[slash...].utf16.count
        return NSRange(location: selection.location - width, length: width)
    }
}

extension MarkdownWritingInput {
    /// Recover only structures that the sheet knows how to edit. Otherwise
    /// leave the caret alone so Insert can't unexpectedly replace prose.
    func enclosingObject(_ kind: MarkdownInsertController.Kind) -> NSRange? {
        guard selection.upperBound <= ns.length else { return nil }
        if kind == .image || kind == .link {
            guard !insideFence, let row = Range(lines, in: source) else { return nil }
            guard let target = Range(trimmed(selection), in: source) else { return nil }
            let image = kind == .image
            var remaining = source[row]
            // Bound rescans of malformed destinations such as a long series of "[x](".
            var budget = remaining.utf8.count * 2
            while let bracket = remaining.firstIndex(of: "[") {
                remaining = remaining[remaining.index(after: bracket)...]
                let prefix = source[row.lowerBound..<bracket]
                let hasImage = prefix.last == "!" && !Self.escaped(prefix.dropLast())
                guard image == hasImage, !Self.escaped(prefix) else { continue }
                let start = image ? source.index(before: bracket) : bracket
                guard start <= target.lowerBound else { break }
                var tail = source[start..<row.upperBound]
                let link = MarkdownInsertLink.consume(&tail, image: image)
                budget -= source[start..<tail.startIndex].utf8.count
                guard budget >= 0 else { return nil }
                guard link != nil else { continue }
                if target.lowerBound < tail.startIndex, target.upperBound <= tail.startIndex {
                    return Self.insideCode(prefix) ? nil : NSRange(start..<tail.startIndex, in: source)
                }
                remaining = tail
            }
            return nil
        }
        // A cell selected with Tab can reopen the grid. A selection crossing
        // lines may span different tables and must keep its exact boundaries.
        guard
            selection.length == 0
                || (kind == .table && ns.rangeOfCharacter(from: .newlines, range: selection).location == NSNotFound)
        else { return nil }
        let line = lines
        if kind == .mermaid {
            let opening = ns.range(
                of: "(?m)^```mermaid$",
                options: [.regularExpression, .backwards], range: NSRange(0..<line.upperBound))
            guard opening.location != NSNotFound else { return nil }
            let closing = ns.range(
                of: "(?m)^```[^\u{a}]*$", options: .regularExpression,
                range: NSRange(opening.upperBound..<ns.length))
            guard closing.location != NSNotFound, closing.upperBound >= selection.location,
                ns.substring(with: closing) == "```",
                !Self(source: source, selection: opening).insideFence
            else { return nil }
            return NSUnionRange(opening, closing)
        }
        guard !insideFence else { return nil }
        if kind == .table {
            func isRow(_ row: NSRange) -> Bool {
                row.length > 0 && ns.range(of: "|", range: row).location != NSNotFound
            }
            guard isRow(line) else { return nil }
            var extent = ns.lineRange(for: line)
            for _ in 0..<(MarkdownInsertTable.maxRows + 2) {
                guard extent.location > 0 else { break }
                let previous = ns.lineRange(for: NSRange(location: extent.location - 1, length: 0))
                guard isRow(previous) else { break }
                extent = NSUnionRange(previous, extent)
            }
            for _ in 0..<(MarkdownInsertTable.maxRows + 2) {
                guard extent.upperBound < ns.length else { break }
                let next = ns.lineRange(for: NSRange(location: extent.upperBound, length: 0))
                guard isRow(next) else { break }
                extent = NSUnionRange(extent, next)
            }
            if ns.character(at: extent.upperBound - 1) == 10 { extent.length -= 1 }
            guard MarkdownInsertTable.selected(ns.substring(with: extent)) != nil else { return nil }
            return extent
        }
        return nil
    }
}
