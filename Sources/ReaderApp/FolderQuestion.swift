import Foundation
import ReaderRendering

/// A temporary question belongs to the primary passage. Every passage that
/// informed the question must still be admitted and unchanged when it is added.
struct FolderQuestion: Sendable {
    private let root: URL
    private let source: RelatedPassage
    private let related: [RelatedPassage]

    init?(issue: KnowledgeIndex.Issue, root: URL) {
        guard issue.kind != .task else { return nil }
        for row in [issue.source] + issue.related {
            guard row.url.isWithin(root), row.sourceLine != nil,
                !LegacyDiscussion.isRecord(row.url, bytes: row.bytes),
                let body = String(data: row.bytes, encoding: .utf8), let span = Range(row.range, in: body),
                body[span].utf8.elementsEqual(row.quote.utf8)
            else { return nil }
            let path = row.url.path(below: root)
            guard !path.contains(":"), !path.contains("\\"),
                path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
                path.components(separatedBy: "/").allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") })
            else { return nil }
        }
        self.root = root
        source = issue.source
        related = issue.related
    }

    func suggestedQuestion(for issue: KnowledgeIndex.Issue) -> String? {
        let subject = issue.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        switch issue.kind {
        case .changedCopy:
            let rows = ([source] + related).map { $0.quote.trimmingCharacters(in: .whitespacesAndNewlines) }
            if rows.count == 2, rows.allSatisfy({ !$0.contains("|") && $0.count <= 120 }) {
                return maintenanceString("whichValue", rows[0], rows[1])
            }
            let question: String
            if let choices = KnowledgeRule.alternatives(in: rows) {
                question = maintenanceString("whichValue", choices[0], choices[1])
            } else {
                question = maintenanceString("suggest")
            }
            return (source.heading ?? source.url.path(below: root)) + " — " + question
        case .gap, .clarification: return knowledgeString("gapQuestion", subject)
        case .missingHeading, .missingLink, .ambiguous: return knowledgeString("linkQuestion", subject)
        default: return nil
        }
    }

    func savePrivate(_ text: String, grant: ProjectFolderIdentity, checkout: URL?) throws {
        let invalid = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\t\r\n"))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.rangeOfCharacter(from: invalid) == nil,
            ProjectFolderIdentity(root) == grant, GitInspection.root(containing: root) == checkout,
            let original = String(data: source.bytes, encoding: .utf8)
        else { throw MarkdownDraft.Failure.conflict }

        let passages = [source] + related
        let files = Array(Set(passages.map(\.url)))
        let allowed = try AssistantProjectSearch.inventory(root, limitingTo: files)
        let context = AssistantRelatedContext(document: source.url, source: "", root: root, included: [])
        guard
            files.allSatisfy({ url in
                context.accepts([url], allowMermaid: true) && allowed?.contains(url.path) != false
                    && GitInspection.root(containing: url.deletingLastPathComponent()) == checkout
            })
        else { throw MarkdownDraft.Failure.conflict }

        let digest = PassageAnchor.fingerprint(original)
        guard
            let anchor = PassageAnchor(
                text: original, selection: source.range, sourceRange: source.range, digest: digest)
        else { throw MarkdownDraft.Failure.conflict }
        let location = ReviewSource(digest: digest, range: source.range, heading: source.heading)
        var note = ReviewNote(anchor: anchor, comment: text, intent: .question, source: location)
        note.author = .local
        try ReviewStore(pinnedDocument: source.url).update { notes in
            guard ProjectFolderIdentity(root) == grant, passages.allSatisfy(\.current)
            else { throw MarkdownDraft.Failure.conflict }
            if !notes.contains(where: {
                !$0.resolved && $0.intent == .question && $0.author == .local && $0.source == location
                    && $0.comment == text
            }) {
                notes.append(note)
            }
        }
    }
}
