import CryptoKit
import Foundation
import ReaderRendering

func teamString(_ key: String) -> String { localized(key, table: "TeamQuestions") }

/// Only admitted saved files participate. A link in a question can never expand the scan.
struct TeamQuestions: Sendable {
    let records: [TeamQuestion]
    private let byLocation: [[String]: [TeamQuestion]]
    var count: Int { records.count }
    var isEmpty: Bool { records.isEmpty }

    /// Metadata-only suggestions must not read an unselected file to inspect its header.
    static func hasRecordName(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("Review-")
            && url.lastPathComponent.wholeMatch(of: #/Review-[a-f0-9]{20}\.md/#) != nil
    }

    static func isRecord(_ file: URL, bytes: Data) -> Bool {
        hasRecordName(file) && bytes.starts(with: "# Review question".utf8)
    }

    static func isRecord(_ page: PassageLibrary.Page, root: URL) -> Bool {
        page.url.pathComponents.starts(with: root.pathComponents) && isRecord(page.url, bytes: page.bytes)
    }

    init(library: PassageLibrary) {
        let pages = library.pages.values.filter {
            $0.url.deletingLastPathComponent().path == library.root.path && Self.isRecord($0.url, bytes: $0.bytes)
        }
        var versions = [URL: String]()
        records = pages.compactMap { TeamQuestion(page: $0, library: library, versions: &versions) }
            .sorted { ($0.priority, $0.id) < ($1.priority, $1.id) }
        byLocation = Dictionary(grouping: records) { $0.sources.map(\.label).sorted() }
    }

    func existing(for issue: KnowledgeIndex.Issue) -> TeamQuestion? {
        guard let root = records.first?.root, issue.kind != .task else { return nil }
        let locations = TeamQuestion.locations(issue, in: root)
        guard let matches = byLocation[locations] else { return nil }
        let name = TeamQuestion.filename(issue, locations: locations)
        if let match = matches.first(where: { $0.id == name }) { return match }
        // The same instructions may now agree after a correction. Only offer
        // the prior discussion if it still covers exactly this group.
        guard issue.kind == .changedCopy || issue.kind == .repeated else { return nil }
        return matches.count == 1 ? matches.first : nil
    }

    func status(for issue: KnowledgeIndex.Issue) -> String? { existing(for: issue)?.status }

    func matching(_ query: String) -> [TeamQuestion] {
        Self.matching(query, in: records)
    }

    static func matching(_ query: String, in records: [TeamQuestion]) -> [TeamQuestion] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return records }
        return records.filter { item in
            item.question.localizedStandardContains(term) || item.status.localizedStandardContains(term)
                || item.askedBy.localizedStandardContains(term)
                || item.sources.contains { $0.label.localizedStandardContains(term) }
                || item.messages.contains {
                    $0.text.localizedStandardContains(term) || $0.author.localizedStandardContains(term)
                }
        }
    }

    enum Update {
        case current
        case reload(TeamQuestion)
        case conflict

        var isCurrent: Bool {
            if case .current = self { return true }
            return false
        }
    }
}

extension KnowledgeIndex {
    /// Never change the intended action on reload. In particular, a resolution
    /// must not become a reopening if the sources revert to their checked state.
    func teamUpdate(
        for item: TeamQuestion, action: TeamQuestion.Action, changes: FolderIntegrity? = nil
    ) -> TeamQuestions.Update {
        guard root == item.root else { return .conflict }
        let next = team.records.first { $0.id == item.id }
        if item.bytes == nil {
            let evidence: [Issue]
            if let changes {
                guard changes.report.index.generation == generation else { return .conflict }
                evidence = changes.issues
            } else {
                evidence = issues
            }
            guard next == nil,
                evidence.contains(where: { issue in
                    issue.fingerprint == item.origin && team.existing(for: issue) == nil
                })
            else { return .conflict }
            return .current
        }
        guard let next else { return .conflict }
        if next.bytes == item.bytes && next.sources.map(\.current) == item.sources.map(\.current) {
            return .current
        }
        guard next.available, next.actions.contains(action), next.resolved == item.resolved, next.owner == item.owner,
            next.question == item.question, next.askedBy == item.askedBy,
            next.messages.starts(with: item.messages),
            next.messages.dropFirst(item.messages.count).allSatisfy({ $0.action == .reply }),
            next.sources.map(\.label) == item.sources.map(\.label),
            next.sources.map(\.revision) == item.sources.map(\.revision)
        else { return .conflict }
        return .reload(next)
    }
}

struct TeamQuestion: Identifiable, Sendable {
    struct Source: Sendable {
        let path: String
        let line: Int
        let revision: String
        let passage: RelatedPassage?
        let current: String?
        var changed: Bool { current != revision }

        // If a line now contains different text, accept it for human review only
        // when all surrounding bytes are unchanged. Never silently follow a move.
        static func mark(_ passage: RelatedPassage, version: String) -> String? {
            guard let body = String(data: passage.bytes, encoding: .utf8), let span = Range(passage.range, in: body),
                body[span].utf8.elementsEqual(passage.quote.utf8)
            else { return nil }
            let context = body.replacingCharacters(in: span, with: "\0")
            return version + ":" + digest(Data(context.utf8)) + ":" + digest(Data(passage.quote.utf8))
        }

        var label: String { "\(path) · L\(line)" }
        var markdown: String {
            let allowed = CharacterSet(
                charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
            let link = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            return "- [\(escaped(label))](\(link)) <!-- \(revision) -->"
        }
    }

    enum Action: String, Sendable {
        case reply = "Reply"
        case resolve = "Resolve"
        case reopen = "Reopen"
    }

    struct Message: Equatable, Sendable {
        let action: Action
        let author: String
        let text: String
        var markdown: String { "- **\(action.rawValue)** · \(escaped(author)) · \(escaped(text))" }
    }

    let root: URL
    let id: String
    fileprivate let origin: String?
    var file: URL { root.appendingPathComponent(id, isDirectory: false) }
    let bytes: Data?
    private(set) var sources: [Source]
    var question = ""
    var owner = ""
    var askedBy = ""
    private(set) var messages = [Message]()
    var resolved: Bool { messages.last?.action == .resolve }
    var needsCheck: Bool { sources.contains(where: \.changed) }
    var available: Bool { sources.allSatisfy { $0.passage != nil } }
    var actions: [Action] {
        if !resolved { return [.reply, .resolve] }
        return needsCheck ? [.reopen, .resolve] : [.reopen]
    }
    var priority: Int { needsCheck ? 0 : resolved ? 2 : 1 }
    var status: String {
        let key =
            needsCheck ? "recheck" : resolved ? "resolved" : messages.last?.action == .reply ? "answered" : "waiting"
        return teamString(key) + " · " + owner
    }

    /// Share the saved conversation, without hidden fingerprints, absolute paths or source contents.
    var shareText: String {
        (["\(askedBy) · \(question)", status] + sources.map(\.label)
            + messages.map { "\($0.author) · \(teamString($0.action.rawValue)) · \($0.text)" })
            .joined(separator: "\n")
    }

    var suggestedOwner: String? {
        let files = Dictionary(grouping: sources.compactMap(\.passage), by: \.url)
        var owners = Set<String>()
        for rows in files.values {
            guard let data = rows.first?.bytes, let body = String(data: data, encoding: .utf8),
                let fields = ReaderDocumentProperties(markdown: body)?.items
            else { continue }
            for field in fields where field.key?.lowercased() == "owner" {
                guard field.kind == .string, let name = field.value, Self.validName(name) else {
                    return nil
                }
                owners.insert(name)
            }
        }
        return owners.count == 1 ? owners.first : nil
    }

    var suggestedQuestion: String {
        let rows = sources.compactMap { $0.passage?.quote.trimmingCharacters(in: .whitespacesAndNewlines) }
        if rows.count == 2, rows.allSatisfy({ !$0.contains("|") && $0.count <= 120 }) {
            return maintenanceString("whichValue", rows[0], rows[1])
        }
        let subject = sources.first?.passage?.heading ?? sources.first?.path
        let question: String
        if let choices = KnowledgeRule.alternatives(in: rows) {
            question = maintenanceString("whichValue", choices[0], choices[1])
        } else {
            question = teamString("suggest")
        }
        return subject.map { $0 + " — " + question } ?? question
    }

    func suggestedQuestion(for issue: KnowledgeIndex.Issue) -> String? {
        guard bytes == nil else { return nil }
        let subject = issue.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        switch issue.kind {
        case .changedCopy: return suggestedQuestion
        case .gap, .clarification: return knowledgeString("gapQuestion", subject)
        case .missingHeading, .missingLink, .ambiguous: return knowledgeString("linkQuestion", subject)
        default: return nil
        }
    }

    var sourcePaths: String {
        Set(sources.map(\.path)).sorted().joined(separator: " · ")
    }

    fileprivate static func locations(_ issue: KnowledgeIndex.Issue, in root: URL) -> [String] {
        ([issue.source] + issue.related).map { row in
            let path = row.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            return "\(path) · L\(row.sourceLine ?? 0)"
        }.sorted()
    }

    fileprivate static func filename(_ issue: KnowledgeIndex.Issue, locations: [String]) -> String {
        // A seed alone cannot distinguish a new third passage or a split group.
        // Never use the absolute checkout path or the discovery order here.
        let key = ([issue.id] + locations).joined(separator: "\0").precomposedStringWithCanonicalMapping
        return "Review-" + digest(Data(key.utf8)).prefix(20) + ".md"
    }

    init?(issue: KnowledgeIndex.Issue, root: URL) {
        guard issue.kind != .task else { return nil }
        self.root = root
        origin = issue.fingerprint
        id = Self.filename(issue, locations: Self.locations(issue, in: root))
        bytes = nil
        var list = [Source]()
        for row in [issue.source] + issue.related {
            guard row.url.pathComponents.starts(with: root.pathComponents), let line = row.sourceLine else {
                return nil
            }
            let path = row.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            guard safePath(path), let mark = Source.mark(row, version: digest(row.bytes)) else { return nil }
            list.append(Source(path: path, line: line, revision: mark, passage: row, current: mark))
        }
        guard list.count <= 9 else { return nil }
        sources = list
    }

    /// The English structure is portable between locales. Refuse to rewrite
    /// unknown sections, merge markers, malformed links or inconsistent checkboxes.
    fileprivate init?(page: PassageLibrary.Page, library: PassageLibrary, versions: inout [URL: String]) {
        guard page.bytes.count <= 64 * 1024, let body = String(data: page.bytes, encoding: .utf8) else { return nil }
        let text = MarkdownDraft.normalized(body)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 13, lines[2].hasPrefix("- [ ] ") || lines[2].hasPrefix("- [x] "),
            let end = lines.firstIndex(of: "## Discussion"), (10...18).contains(end)
        else { return nil }
        root = library.root
        origin = nil
        id = page.url.lastPathComponent
        bytes = page.bytes
        question = unescaped(lines[2].dropFirst(6))
        owner = unescaped(lines[3].dropFirst("- Owner · ".count))
        askedBy = unescaped(lines[4].dropFirst("- Asked by · ".count))
        var list = [Source]()
        for line in lines[8..<(end - 1)] {
            guard
                let m = line.wholeMatch(
                    of: #/- \[.+ · L([0-9]+)\]\(([^)]+)\) <!-- ([a-f0-9]{64}:[a-f0-9]{64}:[a-f0-9]{64}) -->/#),
                let number = Int(m.1), number > 0, let path = m.2.removingPercentEncoding, safePath(path)
            else { return nil }
            let url = root.appendingPathComponent(path, isDirectory: false)
            guard url != page.url else { return nil }
            var passage: RelatedPassage?
            var current: String?
            if let source = library.pages[url] {
                if versions[url] == nil { versions[url] = digest(source.bytes) }
                let matches = source.lines.lazy.filter { $0.number == number }.prefix(2)
                if matches.count == 1, let row = matches.first, let version = versions[url] {
                    let candidate = source.excerpt(row)
                    if let mark = Source.mark(candidate, version: version) {
                        let old = m.3.split(separator: ":")
                        let now = mark.split(separator: ":")
                        if old[1] == now[1] || old[2] == now[2] {
                            passage = candidate
                            current = mark
                        }
                    }
                }
            }
            list.append(
                Source(
                    path: path, line: number, revision: String(m.3), passage: passage,
                    current: current))
        }
        sources = list
        for line in lines.dropFirst(end + 2).dropLast() {
            let fields = line.components(separatedBy: " · ")
            guard fields.count >= 3, let action = Action(rawValue: String(fields[0].dropFirst(4).dropLast(2)))
            else { return nil }
            messages.append(
                Message(
                    action: action, author: unescaped(fields[1]),
                    text: unescaped(fields.dropFirst(2).joined(separator: " · "))))
        }
        guard valid, text.utf8.elementsEqual(markdown.utf8) else { return nil }
    }

    var markdown: String {
        let lines = [
            "# Review question", "", "- [\(resolved ? "x" : " ")] \(escaped(question))",
            "- Owner · " + escaped(owner), "- Asked by · " + escaped(askedBy), "", "## Sources", "",
        ]
        return (lines + sources.map(\.markdown) + ["", "## Discussion", ""] + messages.map(\.markdown))
            .joined(separator: "\n") + "\n"
    }

    /// The folder format stores each message on one line. Show the user the
    /// same wording in the composer, including content pasted from a table.
    static func inputLine(_ text: String) -> String {
        guard text.contains(where: { $0 == "\t" || $0.isNewline }) else { return text }
        return text.split(whereSeparator: { $0 == "\t" || $0.isNewline }).joined(separator: " ")
    }

    static func validText(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    static func validName(_ value: String) -> Bool { validText(value) && !value.contains(" · ") }

    private var valid: Bool {
        Self.validText(question) && Self.validName(owner) && Self.validName(askedBy) && !sources.isEmpty
            && messages.allSatisfy { Self.validName($0.author) && Self.validText($0.text) }
            && markdown.utf8.count <= 64 * 1024
    }

    func proposal(author: String, text: String, action: Action, checked: Bool) -> Self? {
        guard available else { return nil }
        var updated = self
        if bytes == nil {
            updated.askedBy = author
            updated.question = text
        } else {
            guard actions.contains(action), action != .resolve || checked
            else { return nil }
            updated.messages.append(Message(action: action, author: author, text: text))
            if action == .resolve {
                updated.sources = sources.compactMap { source in
                    guard let current = source.current else { return nil }
                    return Source(
                        path: source.path, line: source.line, revision: current, passage: source.passage,
                        current: current)
                }
            }
        }
        return updated.valid ? updated : nil
    }

    var files: [URL] { Array(Set(sources.compactMap { $0.passage?.url })) + [file] }

    func verify(grant: ProjectFolderIdentity, checkout: URL?, recordOnly: Bool = false, privateNote: Bool = false)
        throws
    {
        guard ProjectFolderIdentity(root) == grant, GitInspection.root(containing: root) == checkout,
            !recordOnly || bytes != nil
        else { throw MarkdownDraft.Failure.conflict }
        #if !APP_STORE
            if !privateNote, bytes == nil, let checkout {
                let relative = file.pathComponents.dropFirst(checkout.pathComponents.count).joined(separator: "/")
                var options = [String]()
                if let path = try PullUpdateGit.userIgnoreFile(in: checkout, user: .init()).first {
                    options = ["-c", "core.excludesFile=" + path.dropFirst("--exclude-from=".count)]
                }
                let ignored = try GitInspection().run(
                    options + ["check-ignore", "--", relative], in: checkout, acceptOne: true)
                guard ignored.isEmpty else { throw MarkdownDraft.Failure.conflict }
            }
        #endif
        let urls = recordOnly ? [file] : files.filter { $0 != file || bytes != nil }
        let allowed = try AssistantProjectSearch.inventory(root, limitingTo: urls)
        let context = AssistantRelatedContext(document: file, source: "", root: root, included: [])
        guard
            urls.allSatisfy({ url in
                context.accepts([url], allowMermaid: true) && allowed?.contains(url.path) != false
                    && GitInspection.root(containing: url.deletingLastPathComponent()) == checkout
            }), bytes.map({ ReaderFileData.matchesSingleLink(file, bytes: $0) }) != false,
            recordOnly || sources.allSatisfy({ $0.passage?.current == true })
        else { throw MarkdownDraft.Failure.conflict }
    }

    /// An unassigned question uses the regular private comment store. It belongs
    /// to the first passage and never creates a Markdown file in the project.
    func savePrivate(_ text: String, grant: ProjectFolderIdentity, checkout: URL?) throws {
        guard bytes == nil, Self.validText(text), let source = sources.first?.passage,
            let original = String(data: source.bytes, encoding: .utf8),
            let range = Range(source.range, in: original), original[range].utf8.elementsEqual(source.quote.utf8)
        else { throw MarkdownDraft.Failure.conflict }
        try verify(grant: grant, checkout: checkout, privateNote: true)
        let digest = PassageAnchor.fingerprint(original)
        guard
            let anchor = PassageAnchor(
                text: original, selection: source.range, sourceRange: source.range, digest: digest)
        else { throw MarkdownDraft.Failure.conflict }
        let location = ReviewSource(digest: digest, range: source.range, heading: source.heading)
        var note = ReviewNote(anchor: anchor, comment: text, intent: .question, source: location)
        note.author = .local
        try ReviewStore(pinnedDocument: source.url).update { notes in
            guard ProjectFolderIdentity(root) == grant, sources.allSatisfy({ $0.passage?.current == true })
            else { throw MarkdownDraft.Failure.conflict }
            if !notes.contains(where: {
                !$0.resolved && $0.intent == .question && $0.author == .local && $0.source == location
                    && $0.comment == text
            }) {
                notes.append(note)
            }
        }
    }

    func save(grant: ProjectFolderIdentity, checkout: URL?) throws {
        guard valid, available else { throw MarkdownDraft.Failure.conflict }
        try verify(grant: grant, checkout: checkout)
        var draft = bytes == nil ? MarkdownDraft() : try MarkdownDraft(contentsOf: file)
        guard draft.savedBytes == bytes, ProjectFolderIdentity(root) == grant,
            sources.allSatisfy({ $0.passage?.current == true })
        else { throw MarkdownDraft.Failure.conflict }
        try draft.save(markdown, to: file)
    }
}

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func safePath(_ path: String) -> Bool {
    TeamQuestion.validText(path) && !path.contains(":") && !path.contains("\\")
        && path.components(separatedBy: "/").allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
}

private func escaped(_ value: String) -> String {
    value.replacing(#/([\\\[\]<>*_`~&!])/#) { "\\" + $0.1 }
}

private func unescaped(_ value: some StringProtocol) -> String {
    String(value).replacing(#/\\(.)/#) { String($0.1) }
}
