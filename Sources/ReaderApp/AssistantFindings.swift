import Foundation

func overviewString(_ key: String) -> String {
    localized(key, table: "AssistantOverview")
}

/// Findings belong to one immutable source. Only locally assigned offsets can lead
/// to an action. A citation in a model answer establishes location, never truth.
struct AssistantFindings: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case risk, conflict, task, decision, question, diagram, fact, section, completed, interpretation, passage

        // Protocol tags stay the same in every language.
        static let tags: [Kind] = [.risk, .conflict, .task, .decision, .question, .diagram, .fact]
    }

    /// These observations stay in the inspector. They are never appended
    /// to the conversation or interpreted as model-supplied citations.
    struct LocalCheck: Sendable, Equatable {
        let explanation: String
        let question: String
        let usesCurrent: Bool
    }

    struct Item: Sendable, Equatable {
        let kind: Kind
        let text: String
        let evidence: [AssistantEvidence]
        var replacement: String?
        var check: LocalCheck?
        var proposalBatch: UUID?
        var isProposal: Bool { proposalBatch != nil }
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

    static func local(_ source: String, project: AssistantProject? = nil) -> Self {
        var result = Self()
        if let project {
            guard project.source.utf8.elementsEqual(source.utf8) else { return Self(partial: true) }
            for (index, file) in project.files.enumerated() {
                let first = result.items.count
                result.scan(String(decoding: file.bytes, as: UTF8.self), base: file.range.location)
                for item in result.items[first...] {
                    if let range = item.evidence.first?.sourceRange {
                        result.fileLabels[range] = "\(index + 1) · \(file.url.lastPathComponent)"
                    }
                }
            }
        } else {
            result.scan(source, base: 0)
        }
        let headings = result.items.filter { $0.kind == .section }.count
        let completed = result.items.filter { $0.kind == .completed }.count
        let tasks = result.items.filter { $0.kind == .task }.count + completed
        let diagrams = result.items.filter { $0.kind == .diagram }.count
        result.summary = [
            headings > 0 ? String(format: overviewString("headingsCount"), headings) : nil,
            tasks > 0 ? String(format: overviewString("tasksCount"), completed, tasks) : nil,
            diagrams > 0 ? String(format: overviewString("diagramsCount"), diagrams) : nil,
        ].compactMap { $0 }.joined(separator: " · ")
        let order = Kind.allCases
        result.items.sort { a, b in
            (order.firstIndex(of: a.kind) ?? order.count) < (order.firstIndex(of: b.kind) ?? order.count)
        }
        result.includeChecks(source, project: project)
        return result
    }

    /// Keep synthetic paths and stale or partial quotes out of actionable
    /// cards. The first verified range identifies the resolution target.
    mutating func includeChecks(_ source: String, project: AssistantProject? = nil, usesCurrent: Bool = false) {
        if let project, !project.source.utf8.elementsEqual(source.utf8) {
            partial = true
            return
        }
        guard !Task.isCancelled else { return }
        let report = AssistantClarity.scan(source, project: project)
        partial = partial || report.partial
        guard !report.issues.isEmpty else { return }
        var number = items.flatMap(\.evidence).map(\.number).max() ?? 0
        var checks: [Item] = []
        for issue in report.issues {
            var citations: [AssistantEvidence] = []
            for item in issue.evidence {
                guard let range = Range(item.sourceRange, in: source),
                    !item.quote.isEmpty, source[range].utf8.elementsEqual(item.quote.utf8)
                else { break }
                number += 1
                if let project {
                    guard
                        let index = project.files.firstIndex(where: {
                            NSIntersectionRange($0.range, item.sourceRange) == item.sourceRange
                        })
                    else { break }
                    fileLabels[item.sourceRange] = "\(index + 1) · \(project.files[index].url.lastPathComponent)"
                }
                citations.append(
                    AssistantEvidence(
                        number: number, quote: item.quote, sourceRange: item.sourceRange,
                        markerRange: NSRange(location: NSNotFound, length: 0)))
            }
            guard !citations.isEmpty, citations.count == issue.evidence.count else {
                partial = true
                continue
            }
            let check = LocalCheck(explanation: issue.explanation, question: issue.question, usesCurrent: usesCurrent)
            checks.append(
                Item(
                    kind: issue.kind == .conflict ? .conflict : .risk, text: issue.message, evidence: citations,
                    replacement: issue.replacement, check: check))
        }
        // A patch and its Current file have independent coordinate systems.
        // Match an exact quoted line there, and overlapping validated ranges
        // in a single document. Keep unrelated tasks and decisions actionable.
        items.removeAll { item in
            guard
                item.kind == .risk || item.kind == .conflict || item.kind == .question
                    || item.replacement != nil && item.evidence.first?.markerRange.location != NSNotFound
            else { return false }
            return checks.contains { check in
                guard let target = check.evidence.first else { return false }
                return item.evidence.contains { reference in
                    if usesCurrent { return target.quote == reference.quote || "+" + target.quote == reference.quote }
                    return NSIntersectionRange(target.sourceRange, reference.sourceRange).length > 0
                }
            }
        }
        items.insert(contentsOf: checks, at: 0)
    }

    /// A selection may begin halfway through a code block. Treat its text,
    /// notes and feedback as passages, never as editable Markdown tasks.
    static func passages(_ source: String) -> Self {
        var result = Self()
        var start: Int?
        var end = 0
        let text = source as NSString
        func finish() {
            guard let first = start else { return }
            let range = NSRange(first..<end)
            let quote = text.substring(with: range)
            let evidence = AssistantEvidence(
                number: result.items.count + 1, quote: quote, sourceRange: range,
                markerRange: NSRange(location: NSNotFound, length: 0))
            result.items.append(Item(kind: .passage, text: quote, evidence: [evidence]))
            start = nil
        }
        let clipped = lines(source, limit: 256 * 1024) { line, range in
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                finish()
                return true
            }
            if let first = start, range.upperBound - first > 2048 { finish() }
            if result.items.count == 512 { return false }
            if range.length > 2048 {
                result.partial = true
                return true
            }
            if start == nil { start = range.location }
            end = range.upperBound
            return true
        }
        finish()
        result.partial = result.partial || clipped
        return result
    }

    private mutating func scan(_ source: String, base: Int) {
        var fence: String?
        var frontMatter = false
        var inList = false
        var warning = false
        var diagram = false
        var title = ""
        var linesRead = 0
        let clipped = Self.lines(source, limit: 256 * 1024) { line, range in
            linesRead += 1
            guard linesRead <= 8192, items.count < 512 else { return false }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            func add(_ kind: Kind, _ label: String, replacement: String? = nil) {
                let evidence = AssistantEvidence(
                    number: items.count + 1, quote: line,
                    sourceRange: NSRange(location: base + range.location, length: range.length),
                    markerRange: NSRange(location: NSNotFound, length: 0))
                items.append(Item(kind: kind, text: label, evidence: [evidence], replacement: replacement))
            }
            if let delimiter = fence {
                if trimmed.hasPrefix(delimiter), trimmed.allSatisfy({ $0 == delimiter.first }) {
                    fence = nil
                    diagram = false
                } else if diagram && !trimmed.isEmpty && range.length <= 2048 {
                    add(.diagram, title.isEmpty ? "Mermaid · " + trimmed : title + " · " + trimmed)
                    diagram = false
                }
                return true
            }
            if frontMatter {
                if line == "---" || line == "..." { frontMatter = false }
                return true
            }
            if linesRead == 1, trimmed == "---" {
                frontMatter = true
                return true
            }
            if warning {
                warning = false
                if trimmed.hasPrefix(">"), trimmed.count > 1, range.length <= 2048 {
                    add(.risk, trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
                    return true
                }
            }
            guard !trimmed.isEmpty else { return true }
            if let first = trimmed.first, first == "`" || first == "~" {
                let delimiter = trimmed.prefix { $0 == first }
                if delimiter.count >= 3 {
                    fence = String(delimiter)
                    if trimmed.dropFirst(delimiter.count).trimmingCharacters(in: .whitespaces).lowercased() == "mermaid"
                    {
                        diagram = true
                    }
                    return true
                }
            }
            guard range.length <= 2048 else {
                partial = true
                return true
            }
            let indented = line.hasPrefix("    ") || line.hasPrefix("\t")
            if indented && !inList { return true }
            if let prefix = line.prefixMatch(of: #/^\h*(?:[-*+]|\d{1,9}[.)])\h+/#) {
                inList = true
                let body = line[prefix.range.upperBound...]
                if let marker = body.prefixMatch(of: #/^\[([ xX])\]\h+(\S.*)/#) {
                    let done = marker.1 != " "
                    var replacement = line
                    replacement.replaceSubrange(marker.1.startIndex..<marker.1.endIndex, with: done ? " " : "x")
                    add(done ? .completed : .task, String(marker.2), replacement: replacement)
                    return true
                }
            } else if !indented {
                inList = false
            }
            if let heading = trimmed.prefixMatch(of: #/^#{1,6}\h+(.+)/#) {
                title = String(heading.1)
                add(.section, title)
            } else if trimmed.hasSuffix("?") {
                add(.question, trimmed)
            } else if trimmed == "> [!WARNING]" || trimmed == "> [!CAUTION]" {
                warning = true
            } else if trimmed.hasPrefix("Decision:") || trimmed.hasPrefix("Entscheidung:") {
                add(.decision, trimmed)
            }
            return true
        }
        partial = partial || clipped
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
            let verifiedKind: Kind =
                kind == .conflict && citations.count < 2 ? .question : kind ?? .interpretation
            result.items.append(
                Item(
                    kind: verifiedKind, text: body, evidence: citations,
                    replacement: kind == .conflict ? nil : replacement))
            return true
        }
        return result
    }
}
