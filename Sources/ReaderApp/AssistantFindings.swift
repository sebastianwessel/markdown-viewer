import Foundation

func overviewString(_ key: String) -> String {
    localized(key, table: "AssistantOverview")
}

/// Findings belong to one immutable source. Only locally assigned offsets can lead
/// to an action. A citation in a model answer establishes location, never truth.
struct AssistantFindings: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case risk, conflict, task, decision, question, diagram, fact, interpretation

        // Protocol tags stay the same in every language.
        static let tags: [Kind] = [.risk, .conflict, .task, .decision, .question, .diagram, .fact]
    }

    struct Item: Sendable, Equatable {
        let kind: Kind
        let text: String
        let evidence: [AssistantEvidence]
        var replacement: String?
        var acceptsReply: Bool {
            kind == .question || (!evidence.isEmpty && (kind == .risk || kind == .conflict))
        }
        var proposalBatch: UUID?
        var isProposal: Bool { proposalBatch != nil }
        var needsReview: Bool {
            replacement != nil || [.risk, .conflict, .task, .question].contains(kind)
        }
        var canCompare: Bool { kind == .conflict && evidence.count >= 2 }
    }

    var summary = ""
    var items = [Item]()
    var partial = false
    // Citation numbers start over with each reply in a single review.
    private var fileLabels = [NSRange: String]()

    func fileLabel(for citation: AssistantEvidence) -> String? { fileLabels[citation.sourceRange] }

    mutating func append(_ item: Item, from previous: Self) {
        items.append(item)
        for citation in item.evidence {
            if let label = previous.fileLabel(for: citation) { fileLabels[citation.sourceRange] = label }
        }
    }

    /// Process complete lines only, with bounded cost even when called from the inspector
    /// on a large draft. The original source may contain a BOM, CRLF or surrogate pairs.
    private static func lines(_ source: String, limit: Int, visit: (String, NSRange) -> Bool) -> Bool {
        let clipped = source.utf8.count > limit
        let text = (clipped ? String(decoding: source.utf8.prefix(limit), as: UTF8.self) : source) as NSString
        var position = 0
        while position < text.length {
            guard !Task.isCancelled else { return true }
            var end = 0
            var contents = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: position, length: 0))
            guard !(clipped && end == text.length) else { break }
            let start = position == 0 && text.character(at: 0) == 0xfeff ? 1 : position
            let range = NSRange(start..<contents)
            guard visit(text.substring(with: range), range) else { return true }
            position = end
        }
        return clipped
    }

    static func analysis(_ turn: AssistantConversation.Turn, source: String, project: AssistantProject? = nil) -> Self {
        var result = Self()
        if let project, !project.source.utf8.elementsEqual(source.utf8) { return Self(partial: true) }
        let original = source as NSString
        let answer = turn.answer as NSString
        let batch = UUID()
        let references = turn.evidence.filter { item in
            let range = item.sourceRange
            let marker = item.markerRange
            guard
                range.location >= 0 && range.location <= original.length && range.length > 0
                    && range.length <= original.length - range.location
                    && marker.location >= 0 && marker.location <= answer.length && marker.length > 0
                    && marker.length <= answer.length - marker.location
                    && answer.substring(with: marker) == "[\(item.number)]"
                    && original.substring(with: range).utf8.elementsEqual(item.quote.utf8)
            else { return false }
            if let project {
                guard let index = project.files.firstIndex(where: { NSIntersectionRange($0.range, range) == range })
                else { return false }
                result.fileLabels[range] = "\(index + 1) · \(project.files[index].url.lastPathComponent)"
            }
            return true
        }
        result.partial = lines(turn.answer, limit: 64 * 1024) { line, range in
            guard result.items.count < 256 else { return false }
            // Never interpret a typed "[1]" as a reference. Use the marker ranges
            // produced by AssistantEvidence, including both sides of a conflict.
            let citations = references.filter { range.contains($0.markerRange.location) }
            let content = NSMutableString(string: line)
            for citation in citations.reversed() {
                let marker = citation.markerRange
                content.deleteCharacters(in: NSRange(location: marker.location - range.location, length: marker.length))
            }
            var body = (content as String).trimmingCharacters(in: .whitespaces)
            if !turn.proposals.isEmpty {
                if let citation = citations.first, let replacement = turn.proposals[citation.number] {
                    result.items.append(
                        Item(
                            kind: .interpretation, text: body, evidence: [citation], replacement: replacement,
                            proposalBatch: batch))
                } else if range.location == 0 {
                    result.summary = body
                }
                return true
            }
            if let bullet = body.prefixMatch(of: #/^(?:[-*+]|\d+[.)])\h+/#) {
                body.removeSubrange(bullet.range)
            }
            let kind = Kind.tags.first { body.lowercased().hasPrefix("[\($0.rawValue)]") }
            if let kind {
                body.removeFirst(kind.rawValue.count + 2)
                body = body.trimmingCharacters(in: .whitespaces)
            }
            guard !body.isEmpty else { return true }
            if kind == nil, citations.isEmpty, result.summary.isEmpty, result.items.isEmpty {
                result.summary = body
                return true
            }
            var replacement: String?
            if kind != nil, citations.count == 1, let citation = citations.first,
                let separator = line.range(of: " => "),
                line[..<separator.lowerBound].utf16.count + range.location == NSMaxRange(citation.markerRange)
            {
                let proposed = String(line[separator.upperBound...])
                if !proposed.isEmpty, proposed.utf8.count <= 1024, !proposed.contains(" => "),
                    !proposed.contains("[[cite:"), proposed != citation.quote,
                    proposed.rangeOfCharacter(from: .controlCharacters) == nil,
                    let divider = body.range(of: " => ")
                {
                    replacement = proposed
                    body = String(body[..<divider.lowerBound]).trimmingCharacters(in: .whitespaces)
                }
            }
            let distinct = citations.contains { first in
                citations.contains { NSIntersectionRange(first.sourceRange, $0.sourceRange).length == 0 }
            }
            let verifiedKind: Kind =
                kind == .conflict && !distinct ? .question : kind ?? .interpretation
            result.items.append(
                Item(
                    kind: verifiedKind, text: body, evidence: citations,
                    replacement: kind == .conflict ? nil : replacement))
            return true
        }
        // A model can propose a plausible-looking edit without a verified unit.
        // Veto that action without inserting unrelated local checks into the review.
        if turn.proposals.isEmpty, result.items.contains(where: { $0.replacement != nil }) {
            let unresolved = AssistantClarity.scan(source, project: project).issues.compactMap { issue in
                issue.kind == .unit && issue.replacement == nil ? issue.evidence.first?.sourceRange : nil
            }
            for index in result.items.indices {
                guard let range = result.items[index].evidence.first?.sourceRange,
                    unresolved.contains(where: { NSIntersectionRange($0, range).length > 0 })
                else { continue }
                result.items[index].replacement = nil
            }
        }
        return result
    }
}
