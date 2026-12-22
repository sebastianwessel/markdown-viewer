import Foundation

/// One approval and one undo operation per file. Keep unchanged text between
/// passages byte-for-byte, but only show the actual replacements in the sheet.
struct AssistantFileEdit {
    let item: AssistantEvidence
    let replacement: String
    let review: String

    init?(
        passage: AssistantEvidence, replacement: String, proposals: [AssistantFindings.Item], source: String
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
        item = AssistantEvidence(
            number: passage.number, quote: text.substring(with: span), sourceRange: span,
            markerRange: passage.markerRange)
        self.replacement = revised
        review = changes.joined(separator: "\n\n")
    }
}
