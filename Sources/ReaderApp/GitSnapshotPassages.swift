import Foundation

extension GitSnapshot {
    func verifiedCommentLine(path: String, line: Int, startLine: Int? = nil, previous: Bool, head: String) -> (
        String, NSRange
    )? {
        let first = startLine ?? line
        guard currentCommit == head, change.path.utf8.elementsEqual(path.utf8),
            first > 0, first <= line,
            let (source, start) = sourceLine(first, previous: previous),
            let (_, end) = sourceLine(line, previous: previous),
            end.upperBound > start.location
        else { return nil }
        let range = NSRange(start.location..<end.upperBound)
        guard GitHubReviewPreview.lines(for: range, in: source, patch: diff, previous: previous) == first...line
        else { return nil }
        return (source, range)
    }

    /// Git counts LF only. Retain the CR in offsets but exclude it from the
    /// selected line, including for a file with mixed line endings.
    private func sourceLine(_ line: Int, previous: Bool) -> (String, NSRange)? {
        guard line > 0, let bytes = previous ? old : new,
            let source = String(data: bytes, encoding: .utf8)
        else { return nil }
        let text = source as NSString
        var start = 0
        for _ in 1..<line {
            let end = text.range(of: "\n", options: .literal, range: NSRange(start..<text.length))
            guard end.location != NSNotFound else { return nil }
            start = end.upperBound
        }
        let end = text.range(of: "\n", options: .literal, range: NSRange(start..<text.length))
        var limit = end.location == NSNotFound ? text.length : end.location
        if limit > start && text.character(at: limit - 1) == 13 { limit -= 1 }
        return (source, NSRange(start..<limit))
    }

    /// A citation is one line. Derive its side and column from the hunk,
    /// then verify the entire line against the captured blob. Matching by
    /// text alone would jump to the wrong occurrence of a repeated sentence.
    func assistantDiffPassage(_ range: NSRange) -> (range: NSRange, previous: Bool)? {
        let patch = diff as NSString
        guard range.location >= 0, range.length > 0, range.location <= patch.length,
            range.length <= patch.length - range.location, Range(range, in: diff) != nil
        else { return nil }
        var before = 0
        var after = 0
        var offset = 0
        while offset <= range.location {
            let end = patch.range(of: "\n", options: .literal, range: NSRange(offset..<patch.length))
            let limit = end.location == NSNotFound ? patch.length : end.location
            let line = patch.substring(with: NSRange(offset..<limit))
            if line.hasPrefix("@@ ") {
                let parts = line.split(separator: " ")
                guard parts.count >= 4, parts[3] == "@@", parts[1].first == "-", parts[2].first == "+",
                    let left = Int(parts[1].dropFirst().prefix { $0 != "," }), left >= 0, left <= (old?.count ?? 0) + 1,
                    let right = Int(parts[2].dropFirst().prefix { $0 != "," }), right >= 0,
                    right <= (new?.count ?? 0) + 1
                else { return nil }
                before = left
                after = right
            } else if before > 0 || after > 0, let marker = line.first, " +-".contains(marker) {
                if range.location < limit {
                    let previous = marker == "-"
                    let body = line.dropFirst().dropLast(line.last == "\r" ? 1 : 0)
                    guard let (source, row) = sourceLine(previous ? before : after, previous: previous),
                        (source as NSString).substring(with: row).utf8.elementsEqual(body.utf8)
                    else { return nil }
                    let column = max(0, range.location - offset - 1)
                    let stop = range.upperBound - offset - 1
                    guard column < stop, stop <= row.length else { return nil }
                    return (NSRange(location: row.location + column, length: stop - column), previous)
                }
                if marker != "+" { before += 1 }
                if marker != "-" { after += 1 }
            }
            offset = limit + 1
        }
        return nil
    }
}
