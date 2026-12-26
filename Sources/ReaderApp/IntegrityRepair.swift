import Foundation
import ReaderRendering

/// Options are evidence, not votes. Never choose a policy by file order,
/// frequency, or which document was saved most recently.
struct IntegrityRepair: Sendable {
    enum Origin: Equatable, Sendable {
        case passage(RelatedPassageKey)
        case link(IntegrityLinkOptions.Destination)
        case restore, definition, custom
    }

    struct RelatedPassageKey: Equatable, Sendable {
        let url: URL
        let range: NSRange
        init(_ passage: RelatedPassage) {
            url = passage.url
            range = passage.range
        }
    }

    struct Option: Sendable, Equatable {
        let origin: Origin
        let edits: [PassageChange]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.origin == rhs.origin
                && lhs.edits.elementsEqual(rhs.edits) {
                    $0.source.sameSource(as: $1.source) && $0.replacement.utf8.elementsEqual($1.replacement.utf8)
                }
        }
    }

    /// Retain the checked sources and choices, never an old folder index.
    /// The finding fingerprint binds all quoted pages' full revisions. A
    /// moved link or an earlier wording can also depend on a separate page.
    struct Evidence: Equatable, Sendable {
        let fingerprint: String
        let passages: [RelatedPassageKey]
        let choices: [Option]
        let destinations: [URL: Data]
        let original: Data?
    }

    var evidence: Evidence {
        var destinations = [URL: Data]()
        for option in options {
            if case .link(let target) = option.origin {
                destinations[target.url] = report.index.library.pages[target.url]?.bytes
            }
        }
        return Evidence(
            fingerprint: issue.fingerprint, passages: passages.map(RelatedPassageKey.init), choices: choices,
            destinations: destinations, original: restoration?.previous.bytes)
    }

    let issue: KnowledgeIndex.Issue
    let report: KnowledgeIntegrity
    let options: [Option]
    let choices: [Option]
    let restoration: (source: RelatedPassage, previous: RelatedPassage)?

    var passages: [RelatedPassage] { [issue.source] + issue.related }

    init(issue: KnowledgeIndex.Issue, report: KnowledgeIntegrity) {
        self.issue = issue
        self.report = report
        var results = [Option]()
        switch issue.kind {
        case .clarification:
            if let fix = report.index.fixes.first(where: { item in
                item.source.sameSource(as: issue.source) && issue.related.contains(where: item.evidence.sameSource)
            }) {
                results.append(Option(origin: .definition, edits: [fix.change]))
            }
        case .changedCopy:
            let rows = [issue.source] + issue.related
            // An unscoped instruction can relate to two distinct policies.
            // That does not make their values interchangeable.
            let pages = report.index.library.pages
            guard let context = pages[issue.source.url]?.instructionScope(at: issue.source.range.location),
                !context.historical, KnowledgeRule.compatibleHeadings(rows),
                rows.allSatisfy({ row in
                    guard let peer = pages[row.url], !peer.isRetired, peer.bytes == row.bytes else { return false }
                    return peer.instructionScope(at: row.range.location) == context
                })
            else { break }
            // The same wording in another file gives the same choice. Its
            // source still participates in validation and in the proposed edits.
            var seen = Set<Data>()
            for anchor in rows where seen.insert(Data(anchor.quote.utf8)).inserted {
                let peers = rows.filter { $0.quote != anchor.quote }
                let changes = peers.compactMap { target -> PassageChange? in
                    guard let proposed = Self.aligned(target: target.quote, reference: anchor.quote),
                        proposed != target.quote
                    else { return nil }
                    return PassageChange(source: target, replacement: proposed)
                }
                if !changes.isEmpty
                    && !results.contains(where: {
                        $0.edits.elementsEqual(changes) {
                            $0.source.sameSource(as: $1.source) && $0.replacement == $1.replacement
                        }
                    })
                {
                    results.append(Option(origin: .passage(.init(anchor)), edits: changes))
                }
            }
        case .missingLink, .missingHeading, .ambiguous:
            results = IntegrityLinkOptions.suggestions(for: issue, report: report).map {
                Option(origin: .link($0.target), edits: [$0.change])
            }
        default: break
        }
        restoration = report.restoration(for: issue)
        if let change = restoration,
            !results.contains(where: {
                $0.edits.count == 1 && $0.edits.first?.source.sameSource(as: change.source) == true
                    && $0.edits.first?.replacement == change.previous.quote
            })
        {
            results.append(
                Option(
                    origin: .restore,
                    edits: [
                        PassageChange(source: change.source, replacement: change.previous.quote)
                    ]))
        }
        options = results
        // Custom wording may include the original source itself. Only allow
        // passages that were already valid targets of a supported change.
        if issue.kind == .changedCopy, results.count > 1 {
            let peers = results.flatMap { option -> [PassageChange] in
                guard case .passage = option.origin else { return [] }
                return option.edits
            }
            let targets = ([issue.source] + issue.related).filter { row in
                peers.contains { row.sameSource(as: $0.source) }
            }
            if targets.count > 1 {
                let edits = targets.map { PassageChange(source: $0, replacement: $0.quote) }
                results.append(Option(origin: .custom, edits: edits))
            }
        }
        choices = results
    }

    /// Keep a target's own sentences, list prefixes and Markdown. Copy one
    /// comparable value only. A table header or link URL isn't an instruction.
    static func aligned(target: String, reference: String) -> String? {
        guard target != reference, !target.contains("]("), !reference.contains("]("),
            !target.contains("[["), !reference.contains("[[")
        else { return nil }
        // Preserve the local list number, including when a peer is plain prose.
        let marker = #/^\s*(?:\d+[.)]|[*+-])\s+/#
        if let prefix = target.prefixMatch(of: marker)?.output {
            let other = reference.replacing(marker, with: "")
            return aligned(target: String(target.dropFirst(prefix.count)), reference: other).map { String(prefix) + $0 }
        }
        let peer = reference.replacing(marker, with: "")
        if let alternatives = KnowledgeRule.alternatives(in: [target, peer], requireSameFrame: true),
            let span = target.range(of: alternatives[0], options: .literal),
            target.range(of: alternatives[0], options: [.literal, .backwards]) == span
        {
            return target.replacingCharacters(in: span, with: alternatives[1])
        }
        // A polarity change cannot be repaired by copying a numeric token.
        // Offer the exact alternative only for a pair of plain statements.
        let safe = [target, peer].allSatisfy {
            $0.first?.isLetter == true && !$0.contains(where: \.isNumber)
                && $0.rangeOfCharacter(from: CharacterSet(charactersIn: "|[]<>{}*_#~=\u{60}\r\n")) == nil
        }
        guard safe else { return nil }
        // A shared heading or similar subject alone cannot authorize copying
        // a sentence. Keep the whole instruction, including any role qualifier.
        let fullStop = CharacterSet(charactersIn: ".。")
        let left = target.trimmingCharacters(in: fullStop)
        let right = peer.trimmingCharacters(in: fullStop)
        guard left.hasPrefix(right + " ") || right.hasPrefix(left + " ") else { return nil }
        return peer
    }

    /// Keep the approved review bound to every supporting passage, including
    /// unchanged pages and the original evidence for a suggested restoration.
    func stillOffered(in current: KnowledgeIntegrity, option index: Int) -> Bool {
        guard choices.indices.contains(index), current.index.root == report.index.root,
            let match = current.issues.first(where: { $0.fingerprint == issue.fingerprint })
        else { return false }
        return Self(issue: match, report: current).evidence == evidence
    }

    struct Prepared: Sendable {
        let support: [URL: Data]
        let draft: MarkdownDraft
        let range: NSRange
        let replacement: String
        let expected: String
    }

    func prepare(_ index: Int, wording: [Int: String]) throws -> [Prepared] {
        guard choices.indices.contains(index), !wording.isEmpty, passages.allSatisfy(\.current)
        else { throw MarkdownDraft.Failure.conflict }
        let option = choices[index]
        var support: [URL: Data] = [:]
        let changes = try wording.map { id, text -> (RelatedPassage, String) in
            guard option.edits.indices.contains(id), !text.contains("\0"),
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !text.utf8.elementsEqual(option.edits[id].source.quote.utf8)
            else { throw MarkdownDraft.Failure.conflict }
            if case .link(let target) = option.origin {
                let edit = option.edits[id]
                let verified = IntegrityLinkOptions.evidence(for: edit, in: report)
                guard verified[target.url] != nil, text.utf8.elementsEqual(edit.replacement.utf8) else {
                    throw MarkdownDraft.Failure.conflict
                }
                support.merge(verified) { old, _ in old }
            }
            return (option.edits[id].source, MarkdownDraft.normalized(text))
        }
        return try Self.prepare(changes, support: support)
    }

    /// The caller validates the selected finding and its evidence first.
    /// Both folder answers and proposed repairs must still match saved bytes,
    /// exact text and the document size limit when constructing a draft.
    static func prepare(_ changes: [(RelatedPassage, String)], support: [URL: Data]) throws -> [Prepared] {
        let files = Dictionary(grouping: changes) { $0.0.url }
        return try files.keys.sorted(by: { $0.path < $1.path }).map { url in
            let draft = try MarkdownDraft(contentsOf: url)
            guard let bytes = draft.savedBytes, let source = String(data: bytes, encoding: .utf8),
                let rows = files[url]?.sorted(by: { $0.0.range.location > $1.0.range.location })
            else { throw MarkdownDraft.Failure.conflict }
            let updated = NSMutableString(string: draft.text)
            var upper = 0
            var lower = updated.length
            for (passage, text) in rows {
                guard passage.bytes == bytes, let range = draft.selection(passage.range, in: source),
                    NSMaxRange(range) <= lower,
                    updated.substring(with: range).utf8.elementsEqual(MarkdownDraft.normalized(passage.quote).utf8)
                else { throw MarkdownDraft.Failure.conflict }
                upper = max(upper, NSMaxRange(range))
                lower = range.location
                updated.replaceCharacters(in: range, with: text)
            }
            let expected = updated as String
            guard upper >= lower, expected.utf8.count <= ReaderFileData.markdownLimit, expected != draft.text else {
                throw MarkdownDraft.Failure.conflict
            }
            let range = NSRange(location: lower, length: upper - lower)
            let newLength = range.length + updated.length - draft.text.utf16.count
            let replacement = updated.substring(with: NSRange(location: lower, length: newLength))
            return Prepared(support: support, draft: draft, range: range, replacement: replacement, expected: expected)
        }
    }
}
