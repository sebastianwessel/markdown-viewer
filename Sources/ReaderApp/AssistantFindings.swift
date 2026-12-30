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
        var citesChange = false
        var replacement: String?
        var acceptsReply: Bool {
            kind == .question || (!evidence.isEmpty && (kind == .risk || kind == .conflict))
        }
        var judgment: String?
        var question: String?
        var proposalBatch: UUID?
        // The source question stays available if its proposed solution is declined.
        var suggestedResolution: UUID?
        // A refinement may replace only one of several files. Retain the
        // connection to untouched siblings without combining approval batches.
        var previousResolutionBatches = Set<UUID>()

        func addresses(_ batch: UUID) -> Bool {
            suggestedResolution == batch || previousResolutionBatches.contains(batch)
        }

        var unmatchedEdits = [Int]()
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

    /// Recompute offsets solely for unchanged siblings. Never relocate a proposed
    /// edit in the edited document by matching a similarly worded passage.
    mutating func appendRemaining(
        _ item: Item, previous: AssistantProject, current: AssistantProject, excluding: Set<URL>
    ) {
        guard item.isProposal, let citation = item.evidence.first,
            let (url, span) = previous.resolve(citation), !excluding.contains(url),
            let index = current.files.firstIndex(where: { $0.url == url }),
            previous.files.first(where: { $0.url == url })?.bytes == current.files[index].bytes
        else { return }
        let file = current.files[index]
        let range = NSRange(
            location: file.range.location + span.location - (file.excerpt?.location ?? 0), length: span.length)
        let updated = AssistantEvidence(
            number: citation.number, quote: citation.quote, sourceRange: range,
            markerRange: citation.markerRange)
        guard current.resolve(updated)?.0 == url else { return }
        items.append(
            Item(
                kind: item.kind, text: item.text, evidence: [updated], replacement: item.replacement,
                question: item.question, proposalBatch: item.proposalBatch, unmatchedEdits: item.unmatchedEdits))
        fileLabels[range] = "\(index + 1) · \(url.lastPathComponent)"
    }

    /// Walk complete lines once, preserving UTF-16 offsets across BOM and CRLF.
    private static func lines(_ source: String, visit: (String, NSRange) -> Bool) -> Bool {
        let text = source as NSString
        var position = 0
        while position < text.length {
            guard !Task.isCancelled else { return true }
            var end = 0
            var contents = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: position, length: 0))
            let start = position == 0 && text.character(at: 0) == 0xfeff ? 1 : position
            let range = NSRange(start..<contents)
            guard visit(text.substring(with: range), range) else { return true }
            position = end
        }
        return false
    }

    static func analysis(
        _ turn: AssistantConversation.Turn, source: String, project: AssistantProject? = nil, isDiff: Bool = false
    ) -> Self {
        var result = Self()
        if let project, !project.source.utf8.elementsEqual(source.utf8) { return Self(partial: true) }
        let original = source as NSString
        // Classify citations by the original Git line. A plus sign in prose,
        // the file header and unchanged context do not establish an update.
        let firstHunk = isDiff ? original.range(of: "\n@@ ").location : NSNotFound
        func changedLine(_ citation: AssistantEvidence) -> Bool {
            let range = citation.sourceRange
            guard range.location > firstHunk else { return false }
            let line = original.lineRange(for: NSRange(location: range.location, length: 0))
            guard range.upperBound <= line.upperBound else { return false }
            let marker = original.substring(with: NSRange(location: line.location, length: 1))
            return marker == "+" || marker == "-"
        }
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
                guard let file = project.sourceFile(for: item),
                    let first = project.files.firstIndex(where: { $0.url == file.url })
                else { return false }
                // The review sheet approves edits per file, including disjoint excerpts.
                result.fileLabels[range] = "\(first + 1) · \(file.url.lastPathComponent)"
            }
            return true
        }
        var remaining = references[...]
        // The provider may repeat the same finding with a new citation number.
        // Merge only when we can prove that the passages and wording match.
        struct CitedFinding: Hashable {
            let kind: Kind
            let text: String
            let locations: [NSRange]
            let replacement: String?
        }
        var seen = Set<CitedFinding>()
        result.partial = lines(turn.answer) { line, range in
            // Never interpret a typed "[1]" as a reference. Use the marker ranges
            // produced by AssistantEvidence, including both sides of a conflict.
            let citations = Array(remaining.prefix { $0.markerRange.location < NSMaxRange(range) })
            remaining = remaining.dropFirst(citations.count)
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
                            question: turn.question, proposalBatch: batch, unmatchedEdits: turn.unmatchedEdits))
                } else if range.location == 0 {
                    result.summary = body
                }
                return true
            }
            if let bullet = body.prefixMatch(of: #/^(?:[-*+]|\d+[.)])\h+/#) {
                body.removeSubrange(bullet.range)
            }
            // The reader displays the real input scope. A provider's access
            // note must never produce a task, a proposed edit or a comment.
            guard !body.lowercased().hasPrefix("[scope]") else { return true }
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
                if !proposed.isEmpty, !proposed.contains(" => "),
                    !proposed.contains("[[cite:"), proposed != citation.quote,
                    proposed.rangeOfCharacter(from: .controlCharacters) == nil,
                    let divider = body.range(of: " => ")
                {
                    replacement = proposed
                    body = String(body[..<divider.lowerBound]).trimmingCharacters(in: .whitespaces)
                }
            }
            let distinct =
                kind == .conflict && citations.count > 1
                && (citations.map { $0.sourceRange.location }.max() ?? 0)
                    >= (citations.map { NSMaxRange($0.sourceRange) }.min() ?? Int.max)
            let verifiedKind: Kind =
                kind == .conflict && !distinct ? .question : kind ?? .interpretation
            if !citations.isEmpty {
                let key = CitedFinding(
                    kind: verifiedKind, text: body, locations: citations.map(\.sourceRange), replacement: replacement)
                guard seen.insert(key).inserted else { return true }
            }
            result.items.append(
                Item(
                    kind: verifiedKind, text: body, evidence: citations,
                    citesChange: citations.contains(where: changedLine),
                    replacement: kind == .conflict ? nil : replacement))
            return true
        }
        result.partial = result.partial || !turn.uncitedFiles.isEmpty
        // A model can propose a plausible-looking edit without a verified unit.
        // Veto that action without inserting unrelated local checks into the review.
        if turn.proposals.isEmpty, result.items.contains(where: { $0.replacement != nil }) {
            var unresolved = IndexSet()
            for issue in AssistantClarity.scan(source, project: project).issues
            where issue.kind == .unit && issue.replacement == nil {
                if let range = issue.evidence.first?.sourceRange {
                    unresolved.insert(integersIn: range.location..<NSMaxRange(range))
                }
            }
            for index in result.items.indices {
                guard let range = result.items[index].evidence.first?.sourceRange,
                    unresolved.intersects(integersIn: range.location..<NSMaxRange(range))
                else { continue }
                result.items[index].replacement = nil
            }
        }
        if turn.proposals.isEmpty {
            for index in result.items.indices {
                result.items[index].judgment = result.items[index].evidenceKey(in: source, project: project)
            }
        }
        return result
    }
}

extension AssistantFindings.Item {
    /// A disposition is a judgment about this wording, all its dependencies
    /// and their context, never a vote on the next item at the same index.
    func evidenceKey(in source: String, project: AssistantProject?) -> String? {
        guard !evidence.isEmpty, !isProposal else { return nil }
        var parts = [kind.rawValue, text, replacement ?? ""]
        for citation in evidence {
            let path: String
            let raw: NSString
            let location: Int
            if let project {
                guard
                    let file = project.files.first(where: {
                        NSIntersectionRange($0.range, citation.sourceRange) == citation.sourceRange
                    }),
                    let content = String(data: file.bytes, encoding: .utf8)
                else { return nil }
                path = file.url.absoluteString
                raw = content as NSString
                location = citation.sourceRange.location - file.range.location + (file.excerpt?.location ?? 0)
            } else {
                path = ""
                raw = source as NSString
                location = citation.sourceRange.location
            }
            guard let match = raw.uniqueRange(of: citation.quote), match.location == location else { return nil }
            let line = raw.lineRange(for: match)
            let start =
                line.location == 0 ? 0 : raw.lineRange(for: NSRange(location: line.location - 1, length: 0)).location
            let end =
                line.upperBound == raw.length
                ? raw.length : raw.lineRange(for: NSRange(location: line.upperBound, length: 0)).upperBound
            let heading = Self.heading(in: raw, before: line.location)
            parts += [path, heading, citation.quote, raw.substring(with: NSRange(start..<end))]
        }
        return ReviewEvidence.key(parts)
    }

    static func heading(in text: NSString, before offset: Int) -> String {
        var index = offset
        while index > 0 {
            let line = text.lineRange(for: NSRange(location: index - 1, length: 0))
            guard line.location < index else { break }
            let value = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            let marker = value.prefix(while: { $0 == "#" })
            if (1...6).contains(marker.count) && value.dropFirst(marker.count).first?.isWhitespace == true {
                return String(value.dropFirst(marker.count).drop(while: { $0.isWhitespace }))
            }
            index = line.location
        }
        return ""
    }
}
