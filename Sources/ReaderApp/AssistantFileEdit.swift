import Foundation

/// One approval and one undo operation per file. Keep unchanged text between
/// passages byte-for-byte, but only show the actual replacements in the sheet.
struct AssistantFileEdit {
    let item: AssistantEvidence
    let replacement: String
    let review: String
    let passages: [(AssistantEvidence, String)]

    init?(
        passage: AssistantEvidence, replacement: String, proposals: [AssistantFindings.Item], source: String,
        project: AssistantProject? = nil
    ) {
        var edits = [(AssistantEvidence, String)]()
        for proposal in proposals {
            guard proposal.isProposal, proposal.evidence.count == 1, let quote = proposal.evidence.first,
                let value = proposal.replacement, proposal.proposalBatch == proposals.first?.proposalBatch
            else { return nil }
            edits.append((quote, value))
        }
        if edits.isEmpty { edits = [(passage, replacement)] }
        guard edits.contains(where: { $0.0 == passage && $0.1.utf8.elementsEqual(replacement.utf8) }) else {
            return nil
        }
        // Combine approved changes only after mapping the separately shared
        // excerpts back to the same file. The untouched gaps stay local.
        var source = source
        if let project {
            guard project.editable, project.source.utf8.elementsEqual(source.utf8),
                let (url, _) = project.resolve(passage),
                let bytes = project.files.first(where: { $0.url == url })?.bytes,
                let text = String(data: bytes, encoding: .utf8)
            else { return nil }
            source = text
            for index in edits.indices {
                let item = edits[index].0
                guard let (file, range) = project.resolve(item), file == url else { return nil }
                edits[index].0 = AssistantEvidence(
                    number: item.number, quote: item.quote, sourceRange: range, markerRange: item.markerRange)
            }
        }
        self.init(edits: edits, source: source, number: passage.number, markerRange: passage.markerRange)
    }

    /// The local link reviewer and the Assistant use the same validated, single-undo splice.
    init?(edits: [(AssistantEvidence, String)], source: String, number: Int, markerRange: NSRange) {
        guard !edits.isEmpty else { return nil }
        var edits = edits
        edits.sort { $0.0.sourceRange.location < $1.0.sourceRange.location }
        let text = source as NSString
        let start = edits[0].0.sourceRange.location
        var position = start
        var revised = ""
        var changes = [String]()
        for (quote, value) in edits {
            guard quote.sourceRange.location >= position, let range = Range(quote.sourceRange, in: source),
                !quote.quote.isEmpty, source[range].utf8.elementsEqual(quote.quote.utf8),
                !value.contains("\0"), value.utf8.count <= 8192
            else { return nil }
            revised += text.substring(with: NSRange(position..<quote.sourceRange.location)) + value
            position = NSMaxRange(quote.sourceRange)
            changes.append("− " + quote.quote + "\n\n+ " + value)
        }
        let span = NSRange(start..<position)
        passages = edits
        item = AssistantEvidence(
            number: number, quote: text.substring(with: span), sourceRange: span,
            markerRange: markerRange)
        self.replacement = revised
        review = changes.joined(separator: "\n\n")
    }
}
