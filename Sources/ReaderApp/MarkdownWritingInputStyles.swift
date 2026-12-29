import Foundation

extension MarkdownWritingInput {
    private static let styles = ["**", "*", "~~", "`"]

    /// Remove an enclosing style without disturbing intervening pairs.
    /// The selection stays on the words so another command can follow.
    private func removingStyle(_ marker: String) -> Edit? {
        var span = selection
        while span.location > 0, span.upperBound < ns.length {
            guard
                let pair = Self.styles.first(where: { token in
                    let length = token.utf16.count
                    return span.location >= length && span.upperBound + length <= ns.length
                        && ns.substring(with: NSRange((span.location - length)..<span.location)) == token
                        && ns.substring(with: NSRange(span.upperBound..<(span.upperBound + length))) == token
                })
            else { return nil }
            let length = pair.utf16.count
            let outer = NSRange((span.location - length)..<(span.upperBound + length))
            if pair == marker {
                let retained = NSRange(location: selection.location - length, length: selection.length)
                return Edit(range: outer, text: ns.substring(with: span), selection: retained)
            }
            span = outer
        }
        return nil
    }

    func wrapped(_ body: String, with marker: String) -> Edit {
        let content = trimmed(selection)
        if content != selection {
            return Self(source: source, selection: content).wrapped(ns.substring(with: content), with: marker)
        }
        let width = marker.utf16.count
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
        if body.utf16.count == selection.length {
            if Self.styles.contains(marker), let change = removingStyle(marker) { return change }
            let outer = NSRange(location: selection.location - width, length: selection.length + 2 * width)
            if !Self.styles.contains(marker), selection.location >= width, outer.upperBound <= ns.length,
                ns.substring(with: outer) == marker + body + marker
            {
                return unwrapped(outer, body)
            }
        }
        // Emphasis inside a code span would display literal punctuation.
        if marker != "`", !body.isEmpty, selection.location > 0, selection.upperBound < ns.length,
            ns.character(at: selection.location - 1) == 96, ns.character(at: selection.upperBound) == 96
        {
            let code = NSRange((selection.location - 1)..<(selection.upperBound + 1))
            return Edit(
                range: code, text: marker + ns.substring(with: code) + marker,
                selection: NSRange(location: selection.location + width, length: selection.length))
        }
        return surround(body, with: marker, closing: marker)
    }

    func surround(_ body: String, with opening: String, closing: String) -> Edit {
        Edit(
            range: selection, text: opening + body + closing,
            selection: NSRange(location: selection.location + opening.utf16.count, length: body.utf16.count),
            pairedOpening: opening)
    }

    static let listQuotePrefix = try! NSRegularExpression(pattern: #"^(?:[ \t]*>[ \t]*)+"#)

    /// A selection can start inside one task and end inside another. Keep the
    /// list structure and line endings intact, including inside block quotes.
    func formatListLabels(with marker: String) -> Edit? {
        var offset = lines.location
        var edits = [Edit]()
        let unchanged = Edit(range: NSRange(), text: "", selection: selection)
        var includesList = false
        var includesOtherText = false
        while offset < selection.upperBound {
            var end = 0
            var stop = 0
            ns.getLineStart(nil, end: &end, contentsEnd: &stop, for: NSRange(location: offset, length: 0))
            guard end > offset else { break }
            let row = NSRange(offset..<stop)
            offset = end
            let quote = Self.listQuotePrefix.firstMatch(in: source, range: row)
            let rest = NSRange((quote?.range.upperBound ?? row.location)..<stop)
            let prefix = Self.list.firstMatch(in: source, range: rest)
            guard let prefix else {
                if !ns.substring(with: row).allSatisfy(\.isWhitespace) { includesOtherText = true }
                continue
            }
            includesList = true
            let label = trimmed(NSRange(prefix.range.upperBound..<stop))
            let part = trimmed(NSIntersectionRange(selection, label))
            guard part.length > 0, !ns.substring(with: part).allSatisfy(\.isWhitespace) else { continue }
            // Dragging across folded syntax can capture the trailing markers
            // of the first row and the leading markers of the last row.
            let value = ns.substring(with: label)
            var relative = NSRange(location: part.location - label.location, length: part.length)
            var inner = value[...]
            var inset = 0
            while let pair = Self.styles.first(where: {
                inner.hasPrefix($0) && inner.hasSuffix($0) && inner.utf16.count > 2 * $0.utf16.count
            }) {
                inset += pair.utf16.count
                inner = inner.dropFirst(pair.count).dropLast(pair.count)
            }
            let words = NSRange(location: inset, length: inner.utf16.count)
            if NSIntersectionRange(relative, words) == words { relative = words }
            let input = Self(source: value, selection: relative)
            let edit = input.wrapped(input.ns.substring(with: relative), with: marker)
            func absolute(_ span: NSRange) -> NSRange {
                NSRange(location: label.location + span.location, length: span.length)
            }
            edits.append(
                Edit(
                    range: absolute(edit.range), text: edit.text, selection: absolute(edit.selection),
                    pairedOpening: edit.pairedOpening))
        }
        guard includesList else { return nil }
        guard !includesOtherText, !edits.isEmpty, !touchesFence, !insideQuotedFence, !insideFrontMatter else {
            return unchanged
        }
        if edits.count == 1 { return edits[0] }
        // A mixed selection becomes uniform on the first press. A second
        // press removes the style. One contiguous edit gives one undo step.
        let adding = edits.contains { $0.pairedOpening != nil }
        let changes = edits.filter { ($0.pairedOpening != nil) == adding }
        let range = changes.reduce(selection) { NSUnionRange($0, $1.range) }
        let result = NSMutableString(string: ns.substring(with: range))
        for change in changes.reversed() {
            let local = NSRange(location: change.range.location - range.location, length: change.range.length)
            result.replaceCharacters(in: local, with: change.text)
        }
        return Edit(
            range: range, text: result as String, selection: NSRange(location: range.location, length: result.length))
    }
}
