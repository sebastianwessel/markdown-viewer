import Foundation
import ReaderRendering

extension PassageLibrary.Page {
    /// A selected value may have no subject of its own. Offer its labels
    /// separately, never expanding the shared range or selecting them by default.
    func contextLabels(for selection: NSRange, in source: String) throws -> [RelatedPassage] {
        let text = source as NSString
        func row(at position: Int) -> NSRange {
            var start = 0
            var end = 0
            text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: position, length: 0))
            return NSRange(start..<end)
        }
        let current = row(at: selection.location)
        guard selection.upperBound <= current.upperBound,
            lines.contains(where: { !$0.overlapsComment && $0.range.contains(selection.location) })
        else { return [] }

        func label(_ range: NSRange) -> RelatedPassage? {
            guard range.length > 0, range.upperBound <= text.length,
                NSIntersectionRange(selection, range).length == 0,
                let line = lines.first(where: { $0.range.contains(range.location) }),
                !line.overlapsComment
            else { return nil }
            let quote = text.substring(with: range)
            guard !quote.contains(where: { "<>[]".contains($0) || $0.isNewline }) else { return nil }
            return RelatedPassage(
                url: url, bytes: bytes, range: range, quote: quote, heading: heading(at: range.location),
                metadata: metadata, reason: .context, score: 0, sourceLine: line.number,
                scopeEvidence: .manual, isRetired: isRetired)
        }

        let cells = MarkdownTableSource.cells(in: text, row: current)
        if cells.count > 1 {
            guard let column = cells.firstIndex(where: { NSIntersectionRange($0, selection) == selection }) else {
                return []
            }
            var cursor = current.location
            while cursor > 0 {
                try Task.checkCancellation()
                let previous = row(at: cursor - 1)
                guard previous.location < cursor else { return [] }
                cursor = previous.location
                let fields = MarkdownTableSource.cells(in: text, row: previous)
                guard fields.count == cells.count else { return [] }
                guard fields.allSatisfy({ text.substring(with: $0).wholeMatch(of: #/:?-+:?/#) != nil }) else {
                    continue
                }
                guard cursor > 0 else { return [] }
                let header = MarkdownTableSource.cells(in: text, row: row(at: cursor - 1))
                guard header.count == cells.count else { return [] }
                return (column == 0 ? [header[column]] : [cells[0], header[column]]).compactMap(label)
            }
            return []
        }
        // Only a standalone measurement, not an arbitrary number in prose.
        let value = text.substring(with: current).trimmingCharacters(in: .whitespaces)
        let span = NSRange(value.startIndex..., in: value)
        guard PassageFacts.quantity?.firstMatch(in: value, range: span)?.range == span,
            let id = outline.headingID(at: current.location), let heading = outline.range(for: id)
        else { return [] }
        // A Setext heading includes its underline. Offer just the title.
        let title = row(at: heading.location)
        guard title.location == heading.location, title.upperBound <= heading.upperBound else { return [] }
        if title != heading {
            let suffix = text.substring(with: NSRange(title.upperBound..<heading.upperBound))
            guard suffix.wholeMatch(of: #/\R\h*(?:=+|-+)\h*/#) != nil else { return [] }
        }
        return [title].compactMap(label)
    }
}
