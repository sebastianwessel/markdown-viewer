import Foundation

/// Resolve model references only within the numbered excerpts of the current Explore request.
/// Never ask the model to reproduce Unicode text, file paths or offsets.
struct PassageAnswer {
    /// Only this standalone signal can request an app-authored answer without citations.
    static let abstention = "[[insufficient-evidence]]"

    static func isAbstention(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines) == abstention
    }

    static let instructions = """
        Answer the question directly, including a decision when the facts settle it. Combine the applicable conditions. Keep incompatible rules together with both citations and state what remains undecided.
        If only part is supported, name the missing detail in the same line as the supported answer before its citations. Put \(abstention) on a separate line. A superseded rule can establish what used to apply. Cite it as historical and leave the current rule open unless supported.
        If nothing answers the question, output only \(abstention). Never rely on the question itself or a similar name to fill a gap.
        Use one self-contained point per line with its subject and conditions. End each point with its supporting passage IDs from the numbered headings, e.g. [[cite:@2]] or [[cite:@2]] [[cite:@3]]. The app supplies exact quotes. Use source numbers only inside citation markers. Never invent IDs, cite filenames or copy quotes into markers. No headings, source lists or uncited summary.
        """

    static func languageInstruction(explainPassages: Bool) -> String {
        let preference = explainPassages ? "" : " Honor a language explicitly requested by the reader in this chat."
        return
            "Write the answer in \(AssistantLanguage.name), even when the question and all evidence are in another language. Translate roles, instructions and conditions. Preserve names and codes.\(preference)"

    }

    private(set) var text = ""
    private(set) var evidence = [AssistantEvidence]()
    private(set) var partial = false

    static func usesIDs(_ reply: String) -> Bool {
        reply.contains(#/\[\[cite:@[0-9]+\]\]/#)
    }

    init?(_ reply: String, project: AssistantProject, allowed: [NSRange]? = nil) {
        guard project.excerptsOnly, project.current, !reply.contains("```"), !reply.contains("~~~") else {
            return nil
        }
        let source = project.source as NSString
        let passages = project.files.map(\.range)
        let definitions = project.definitionRanges
        let permitted = allowed.map { Set($0) }
        let quotes = passages.map { range -> String? in
            guard permitted?.contains(range) != false else { return nil }
            return source.substring(with: range)
        }
        var remaining = AssistantConversation.transcriptBytes
        var seen = Set<String>()
        var length = 0
        for line in reply.split(whereSeparator: \.isNewline) {
            if Task.isCancelled { return nil }
            let point = line.trimmingCharacters(in: .whitespaces)
            guard !point.isEmpty, seen.insert(point).inserted else { continue }
            if point == Self.abstention {
                partial = true
                continue
            }
            // A malformed or ungrounded point is omitted as a whole. Never repair it
            // by borrowing a valid citation from the next line.
            let offset = length + (text.isEmpty ? 0 : 1)
            guard
                let point = Self.point(
                    point, quotes: quotes, remaining: &remaining, definitions: definitions, offset: offset,
                    preceding: evidence.count, project: project)
            else {
                if remaining < 0 { return nil }
                partial = true
                continue
            }
            if !text.isEmpty { text += "\n" }
            text += point.text
            length = offset + point.text.utf16.count
            evidence += point.references
        }
        guard !evidence.isEmpty else { return nil }
    }

    private static func point(
        _ line: String, quotes: [String?], remaining: inout Int, definitions: [NSRange], offset: Int,
        preceding: Int, project: AssistantProject
    ) -> (text: String, references: [AssistantEvidence])? {
        guard let start = line.range(of: "[["), !line.contains("\u{0}") else { return nil }
        let claim = line[..<start.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !claim.contains("]]"), !claim.localizedCaseInsensitiveContains("[cite:"),
            claim.filter({ $0 == "`" }).count.isMultiple(of: 2)
        else { return nil }
        var rest = line[start.lowerBound...]
        var text = claim + " "
        var length = offset + text.utf16.count
        var ids = Set<Int>()
        var references = [AssistantEvidence]()
        while let match = rest.prefixMatch(of: #/\[\[cite:@([1-9][0-9]*)\]\]\h*/#) {
            guard let id = Int(match.1), id <= project.files.count else { return nil }
            rest = rest[match.range.upperBound...]
            guard ids.insert(id).inserted else { continue }
            guard let quote = quotes[id - 1] else { return nil }
            // Charge even discarded points to bound work on malformed responses.
            remaining -= quote.utf8.count
            guard remaining >= 0 else { return nil }
            let range = project.files[id - 1].range
            let number = preceding + references.count + 1
            let marker = "[\(number)]"
            let location = NSRange(location: length, length: marker.utf16.count)
            references.append(
                AssistantEvidence(
                    number: number, quote: quote, sourceRange: range,
                    markerRange: location, projectRevision: project.revision))
            text += marker
            length += location.length
        }
        guard rest.allSatisfy({ ".!?。！？؟".contains($0) }),
            AssistantEvidence.supports(claim, references: references, passages: definitions)
        else { return nil }
        return (text, references)
    }
}
