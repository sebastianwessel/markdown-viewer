import AppKit

/// A separate margin layer leaves the selectable document and source offsets
/// untouched. The two lanes let additions and removals share a wrapped line.
struct ReaderChangeMark {
    enum Tone: Int {
        case removed, added

        var color: NSColor { self == .removed ? .systemRed : .systemGreen }
    }

    static let attribute = NSAttributedString.Key("ReaderChangeMark")
    static let codeTint = NSAttributedString.Key("ReaderChangedCodeLine")
    static let rawCode = NSAttributedString.Key("ReaderRawCode")
    let range: NSRange
    let tone: Tone

    struct Segment {
        let frame: CGRect
        let tone: Tone
    }

    static func apply(_ tone: Tone, to text: NSMutableAttributedString, range: NSRange, inline: Bool = false) {
        guard range.length > 0 else { return }
        text.addAttribute(attribute, value: tone.rawValue, range: range)
        tint(tone, in: text, range: range, inline: inline, detail: false)
        if inline {
            text.addAttribute(
                tone == .removed ? .strikethroughStyle : .underlineStyle,
                value: NSUnderlineStyle.single.rawValue, range: range)
        }
    }

    static func applyDetail(_ tone: Tone, to text: NSMutableAttributedString, range: NSRange) {
        tint(tone, in: text, range: range, inline: false, detail: true)
    }

    private static func tint(
        _ tone: Tone, in text: NSMutableAttributedString, range: NSRange,
        inline: Bool, detail: Bool
    ) {
        // A rendered code panel paints a full-width line under the token's
        // background. Raw and inline changes have only one background layer.
        // Keep the combined tint below 14% so syntax colors remain legible.
        let prose = tone.color.withAlphaComponent(detail ? 0.30 : inline ? 0.19 : 0.12)
        let code = tone.color.withAlphaComponent(inline || detail ? 0.13 : 0.08)
        text.enumerateAttributes(in: range, options: .longestEffectiveRangeNotRequired) { attributes, span, _ in
            let panel = attributes[ReaderTextStyle.codeBlock] != nil
            let isCode = panel || attributes[rawCode] != nil
            if detail && isCode {
                let background = panel ? tone.color.withAlphaComponent(0.06) : code
                text.addAttributes(
                    [
                        .backgroundColor: background, .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: tone.color,
                    ], range: span)
            } else {
                text.addAttribute(
                    panel && !inline ? codeTint : .backgroundColor,
                    value: isCode ? code : prose, range: span)
            }
        }
    }

    static func marks(in text: NSAttributedString) -> [ReaderChangeMark] {
        var result: [ReaderChangeMark] = []
        text.enumerateAttribute(attribute, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let raw = value as? Int, let tone = Tone(rawValue: raw) {
                result.append(ReaderChangeMark(range: range, tone: tone))
            }
        }
        return result
    }
}

extension MediaTextView {
    func drawChangeMarks(in dirty: CGRect) {
        for segment in changeMarkSegments(in: dirty) {
            segment.tone.color.setFill()
            NSBezierPath(roundedRect: segment.frame, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    func changeMarkSegments(in dirty: CGRect) -> [ReaderChangeMark.Segment] {
        guard !changeMarks.isEmpty, let layout = textLayoutManager, let content = layout.textContentManager,
            let storage = textStorage
        else { return [] }
        let origin = textContainerOrigin
        let start = layout.textViewportLayoutController.viewportRange?.location ?? content.documentRange.location
        let first = content.offset(from: content.documentRange.location, to: start)
        var index = changeMarks.firstIndex(where: { $0.range.upperBound >= first }) ?? changeMarks.count
        var result: [ReaderChangeMark.Segment] = []
        var lastBar: [ReaderChangeMark.Tone: Int] = [:]

        func append(_ tone: ReaderChangeMark.Tone, at y: CGFloat, height: CGFloat, isAnchor: Bool) {
            // A solid vertical bar marks actual content; a short horizontal
            // tick marks a corresponding empty position in the other revision.
            let x = origin.x - 6 - CGFloat(tone == .removed ? 5 : 0)
            let rect =
                isAnchor
                ? CGRect(x: x - 1, y: y, width: 5, height: 2)
                : CGRect(x: x, y: y + 1, width: 3, height: max(3, height - 2))
            guard dirty.intersects(rect) else { return }
            if !isAnchor {
                if let previous = lastBar[tone], rect.minY - result[previous].frame.maxY <= 2 {
                    result[previous] = .init(frame: result[previous].frame.union(rect), tone: tone)
                    return
                }
                lastBar[tone] = result.count
            }
            result.append(.init(frame: rect, tone: tone))
        }

        if storage.length == 0 {
            for mark in changeMarks { append(mark.tone, at: origin.y, height: 3, isAnchor: true) }
            return result
        }
        layout.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if frame.minY > dirty.maxY { return false }
            guard frame.maxY >= dirty.minY, let elementRange = fragment.textElement?.elementRange else { return true }
            let offset = content.offset(from: content.documentRange.location, to: elementRange.location)
            for line in fragment.textLineFragments {
                let span = NSRange(location: offset + line.characterRange.location, length: line.characterRange.length)
                // TextKit also emits an empty trailing line after a newline.
                // Match verticalSpans by anchoring EOF to the last real line.
                guard span.location >= 0, span.length > 0 else { continue }
                let bounds = line.typographicBounds.offsetBy(dx: 0, dy: frame.minY)
                while index < self.changeMarks.count, self.changeMarks[index].range.upperBound < span.location {
                    index += 1
                }
                var additions = false
                var removals = false
                var addedAnchor = false
                var removedAnchor = false
                var next = index
                while next < self.changeMarks.count, self.changeMarks[next].range.location <= span.upperBound {
                    let mark = self.changeMarks[next]
                    next += 1
                    if mark.range.length == 0 {
                        if mark.range.location == storage.length, span.upperBound == storage.length {
                            append(mark.tone, at: bounds.maxY, height: 2, isAnchor: true)
                            continue
                        }
                        guard NSLocationInRange(mark.range.location, span) else { continue }
                        if mark.tone == .added { addedAnchor = true } else { removedAnchor = true }
                    } else if NSIntersectionRange(mark.range, span).length > 0 {
                        if mark.tone == .added { additions = true } else { removals = true }
                    }
                }
                if additions || addedAnchor {
                    append(.added, at: bounds.minY, height: bounds.height, isAnchor: !additions)
                }
                if removals || removedAnchor {
                    append(.removed, at: bounds.minY, height: bounds.height, isAnchor: !removals)
                }
            }
            return true
        }
        return result
    }
}
