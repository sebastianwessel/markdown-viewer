import Foundation

/// A citation may describe a file, an immutable revision, or only a fragment.
/// Never use the working copy to fill gaps in a selection, patch or thread.
enum AssistantComparison {
    struct Citation {
        enum Kind { case file, revision, excerpt }
        let name: String
        let location: String
        let kind: Kind
    }

    /// Reject the whole comparison if any one of its sources no longer matches.
    @MainActor
    static func pages(
        _ items: [AssistantEvidence], in source: String, scope: ReviewAssistant.Scope, document: URL,
        project: AssistantProject? = nil, open: @escaping (AssistantEvidence) -> Void
    ) -> EvidencePages? {
        guard items.count >= 2 else { return nil }
        if scope == .project {
            guard let project, project.source.utf8.elementsEqual(source.utf8) else { return nil }
        }
        let complete = [.document, .current, .previous, .draft].contains(scope)
        let documentBytes = complete ? Data(source.utf8) : nil
        var passages = [RelatedPassage]()
        var citations = [Citation]()
        for item in items {
            guard item.sourceRange.length > 0, let span = Range(item.sourceRange, in: source),
                source[span].utf8.elementsEqual(item.quote.utf8)
            else { return nil }
            let url: URL
            let name: String
            let bytes: Data
            let range: NSRange
            let kind: Citation.Kind
            let line: Int?
            if scope == .project {
                guard let project, let file = project.sourceFile(for: item), let (_, local) = project.resolve(item),
                    let text = String(data: file.bytes, encoding: .utf8), let match = Range(local, in: text),
                    text[match].utf8.elementsEqual(item.quote.utf8)
                else { return nil }
                url = file.url
                let display = project.displayName(file)
                name = display.hasPrefix("/") ? url.lastPathComponent + file.revisionLabel : display
                line = 1 + text[..<match.lowerBound].lazy.filter(\.isNewline).count
                if let excerpt = file.excerpt {
                    guard let admitted = Range(excerpt, in: text) else { return nil }
                    bytes = Data(text[admitted].utf8)
                    range = NSRange(location: local.location - excerpt.location, length: local.length)
                    kind = .excerpt
                } else {
                    bytes = file.bytes
                    range = local
                    kind = file.snapshot ? .revision : .file
                }
            } else {
                url = document
                let label = assistantString(scope.rawValue)
                name = complete ? document.lastPathComponent + " · " + label : label
                line =
                    complete || scope == .excerpt ? 1 + source[..<span.lowerBound].lazy.filter(\.isNewline).count : nil
                bytes = documentBytes ?? Data(item.quote.utf8)
                range = complete ? item.sourceRange : NSRange(location: 0, length: item.quote.utf16.count)
                kind = scope == .document ? .file : complete ? .revision : .excerpt
            }
            let number = String(format: overviewString("source"), item.number)
            let location = [number, line.map { proposalReviewString("line", $0) }].compactMap { $0 }.joined(
                separator: " · ")
            citations.append(Citation(name: name, location: location, kind: kind))
            passages.append(
                RelatedPassage(
                    url: url, bytes: bytes, range: range, quote: item.quote, heading: nil, metadata: "",
                    reason: passages.isEmpty ? .selection : .possible, score: 0, sourceLine: line))
        }
        return EvidencePages(
            source: passages[0], related: Array(passages.dropFirst()), citations: citations
        ) { passage in
            guard let index = passages.firstIndex(where: { $0.sameSource(as: passage) }),
                citations[index].kind == .file
            else { return }
            open(items[index])
        }
    }
}
