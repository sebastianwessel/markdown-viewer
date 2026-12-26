#if !APP_STORE
    import Foundation

    extension MergeConflict {
        /// Paper identifiers are only for display. A revision citation
        /// reads from these bytes and never opens a namesake on disk.
        @MainActor
        func evidence(in plan: MergePlan, root: URL) -> EvidencePages? {
            let url = root.appendingPathComponent(path, isDirectory: false)
            let sides = [
                (plan.proposed[path], proposed, line, "proposal", plan.head),
                (plan.team[path], team, teamLine, "target", plan.target),
                (plan.original[path], original, originalLine, "original", plan.base),
            ]
            var passages = [RelatedPassage]()
            var citations = [AssistantComparison.Citation]()
            for (bytes, quote, line, name, reference) in sides {
                if quote.isEmpty { continue }
                guard let bytes, let text = String(data: bytes, encoding: .utf8), line > 0,
                    let range = text.range(of: quote, options: .literal),
                    text[range].utf8.elementsEqual(quote.utf8),
                    text[..<range.lowerBound].utf8.count(where: { $0 == 10 }) == line - 1
                else { return nil }
                passages.append(
                    RelatedPassage(
                        url: url, bytes: bytes, range: NSRange(range, in: text),
                        quote: quote, heading: nil, metadata: "", reason: .selection, score: 0, sourceLine: line))
                citations.append(
                    .init(
                        name: mergeText(name) + " · " + url.lastPathComponent,
                        location: String(reference.prefix(8)) + " · \(line)", kind: .revision))
            }
            guard let source = passages.first, passages.count >= 2 else { return nil }
            return EvidencePages(
                source: source, related: Array(passages.dropFirst()), citations: citations,
                revision: plan.head, onOpen: { _ in })
        }
    }
#endif
