import Foundation

/// Source lines can disappear (front matter), collapse (diagrams), or
/// acquire generated content (list markers). Index the reader's existing
/// source positions once so each line boundary takes a binary search.
struct SnapshotProjection {
    typealias Span = (source: NSRange, rendered: NSRange)
    private let spans: [Span]
    private let end: Int

    init(_ positions: [Span], end: Int) {
        self.end = end
        var ordered: [Span] = []
        for span in positions.sorted(by: {
            ($0.source.location, $0.rendered.location) < ($1.source.location, $1.rendered.location)
        }) {
            // Footnotes can be relocated to the end of the document. Their
            // original position must not send subsequent anchors backwards.
            while let last = ordered.last, last.rendered.location > span.rendered.location {
                ordered.removeLast()
            }
            ordered.append(span)
        }
        spans = ordered
    }

    private func lowerBound(_ offset: Int) -> Int {
        var low = 0
        var high = spans.count
        while low < high {
            let mid = low + (high - low) / 2
            if spans[mid].source.location < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func lines(for range: NSRange) -> NSRange {
        func boundary(_ offset: Int) -> Int {
            let index = lowerBound(offset)
            if index > 0 {
                let span = spans[index - 1]
                if offset < span.source.upperBound {
                    if span.source.length == span.rendered.length {
                        return span.rendered.location + offset - span.source.location
                    }
                    // An entire fenced diagram becomes one attachment.
                    return offset == range.location ? span.rendered.location : span.rendered.upperBound
                }
            }
            return index < spans.count ? spans[index].rendered.location : end
        }
        let start = boundary(range.location)
        return NSRange(start..<max(start, boundary(range.upperBound)))
    }

    /// Word emphasis is safe only within a literal run. Omit syntax and
    /// ambiguous transformed text instead of emphasizing an adjacent word.
    func detail(for range: NSRange) -> NSRange {
        let index = lowerBound(range.location + 1)
        if index > 0 {
            let span = spans[index - 1]
            if span.source.length == span.rendered.length, range.upperBound <= span.source.upperBound {
                return NSRange(
                    location: span.rendered.location + range.location - span.source.location,
                    length: range.length)
            }
        }
        return NSRange(location: 0, length: 0)
    }
}
