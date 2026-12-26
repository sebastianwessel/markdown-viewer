#if !APP_STORE
    import SwiftUI

    /// Emphasize the changed words. Never hide a URL or turn a link or
    /// image into a live target in a control that selects an entire version.
    struct MergeWording: View {
        let text: String
        let original: String

        var body: some View {
            let line = text.trimmingCharacters(in: .newlines)
            if text.isEmpty {
                Text(mergeText("removed")).italic()
            } else if line.contains(where: \.isNewline) || line.isEmpty {
                Text(verbatim: text)
            } else {
                Text(formatted(line))
            }
        }

        private func formatted(_ line: String) -> AttributedString {
            let previous = original.trimmingCharacters(in: .newlines)
            // Share the paper renderer for ordinary emphasis. If formatting
            // itself changed, keep the exact source so the choice stays clear.
            let (display, reference) = Self.passages(line, previous)
            var result = display
            let visible = String(display.characters)
            let tokens = visible.split(whereSeparator: \.isWhitespace)
            let prior = String(reference.characters).split(whereSeparator: \.isWhitespace)
            // Compare common ends in linear time, even on long physical lines.
            let prefix = zip(tokens, prior).prefix(while: ==).count
            let suffix = zip(tokens.dropFirst(prefix).reversed(), prior.dropFirst(prefix).reversed()).prefix(while: ==)
                .count
            if let first = tokens.dropFirst(prefix).first, prefix + suffix < tokens.count,
                let last = tokens.dropLast(suffix).last,
                let range = Range(first.startIndex..<last.endIndex, in: result)
            {
                result[range].backgroundColor = Color.yellow.opacity(0.28)
            }
            return result
        }

        static func passages(_ line: String, _ previous: String) -> (AttributedString, AttributedString) {
            func literal() -> (AttributedString, AttributedString) {
                (AttributedString(line), AttributedString(previous))
            }
            func marks(_ text: String) -> String { text.filter { "*_~`".contains($0) } }
            guard !previous.contains(where: \.isNewline),
                ![line, previous].contains(where: { $0.contains { "[]<>|\\#".contains($0) } }),
                line.contains(where: { "*_~`".contains($0) }), marks(line) == marks(previous)
            else { return literal() }
            let display = EvidenceExcerpt.render(line, literal: false)
            let reference = EvidenceExcerpt.render(previous, literal: false)
            guard !display.characters.isEmpty, !reference.characters.isEmpty,
                !display.characters.elementsEqual(reference.characters)
            else { return literal() }
            return (display, reference)
        }
    }
#endif
