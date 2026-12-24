import Foundation
import ReaderRendering

/// A move observed by the reader. A broken link alone never identifies the replacement.
struct LinkRepair: Sendable {
    struct Change: Sendable {
        let id: Int
        let line: Int
        let range: NSRange
        let before: String
        let after: String
    }

    struct File: Sendable {
        let document: RelatedPassageInventory.Document
        let changes: [Change]

        func edit(selected: Set<Int>) -> AssistantFileEdit? {
            let edits = changes.filter { selected.contains($0.id) }.map { change in
                (
                    AssistantEvidence(
                        number: change.id, quote: change.before, sourceRange: change.range, markerRange: NSRange()),
                    change.after
                )
            }
            return AssistantFileEdit(edits: edits, source: document.text, number: 0, markerRange: NSRange())
        }
    }

    let root: URL
    let original: WorkspaceFile
    let destination: URL
    let files: [File]
    let partial: Bool
    private let checkout: URL?
    private let destinationBytes: Data

    /// Link targets, never labels, are candidates. Validate each candidate against the native Markdown
    /// parser using a distinct probe filename. This rejects code, comments, images, escaped brackets,
    /// unused definitions and strings that merely look like links, even on a line with a real link.
    private static let links = try? NSRegularExpression(
        pattern: #"(?:\]\(|^ {0,3}\[[^\]\r\n]+\]:)[ \t]*(?:<([^>\r\n]+)>|([^\s)>]+))"#,
        options: .anchorsMatchLines)

    private static func changes(
        for document: RelatedPassageInventory.Document, from old: URL, to new: URL, root: URL,
        count: inout Int, partial: inout Bool
    ) throws -> [Change] {
        let source = document.text
        guard let links, source.contains("]"),
            let encoded = new.lastPathComponent.addingPercentEncoding(
                withAllowedCharacters: CharacterSet(
                    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"))
        else { return [] }
        // The editor preserves a single original line ending. A mixed document would
        // change unrelated lines on save, so leave this file for manual review.
        if source.utf8.contains(13) {
            let endings = Set(source.filter { $0 == "\r" || $0 == "\n" || $0 == "\r\n" })
            if endings.count > 1 {
                partial = true
                return []
            }
        }
        let raw = source as NSString
        let headerLines = ReaderDocumentProperties(markdown: source)?.sourceLineCount ?? 0
        let marker = UUID().uuidString
        let probe = NSMutableString(string: source)
        var candidates = [(key: String, offset: Int, change: Change)]()
        var line = 1
        var position = 0
        let base = document.file.deletingLastPathComponent().pathComponents
        for match in links.matches(in: source, range: NSRange(location: 0, length: raw.length)) {
            try Task.checkCancellation()
            let range = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
            let before = raw.substring(with: range)
            let path = before.prefix { $0 != "#" && $0 != "?" }
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"),
                let name = path.split(separator: "/", omittingEmptySubsequences: false).last,
                name.removingPercentEncoding == old.lastPathComponent
            else { continue }
            // Resolve lexically within the grant. Reject encoded separators, hidden names and
            // parent traversal through an unverified directory, including a symlink.
            var directory = base
            var descended = false
            var valid = true
            for part in path.split(separator: "/", omittingEmptySubsequences: false).dropLast() {
                if part == "." { continue }
                if part == ".." && !descended && directory.count > root.pathComponents.count {
                    directory.removeLast()
                    continue
                }
                guard let decoded = part.removingPercentEncoding, !decoded.isEmpty,
                    !decoded.hasPrefix("."), !decoded.contains("/"), !decoded.contains("\\")
                else {
                    valid = false
                    break
                }
                descended = true
                directory.append(decoded)
            }
            guard valid, directory == old.deletingLastPathComponent().pathComponents else { continue }
            while position < range.location {
                var next = 0
                raw.getLineStart(nil, end: &next, contentsEnd: nil, for: NSRange(location: position, length: 0))
                guard next <= range.location, next > position else { break }
                position = next
                line += 1
            }
            guard line > headerLines else { continue }
            guard count + candidates.count < 512 else {
                partial = true
                break
            }
            let prefix = String(path.dropLast(name.count))
            let suffix = String(before.dropFirst(path.count))
            let key = marker + "-\(candidates.count)-"
            let change = Change(
                id: count + candidates.count, line: line, range: range,
                before: before, after: prefix + encoded + suffix)
            candidates.append((key, range.location + prefix.utf16.count, change))
        }
        guard !candidates.isEmpty else { return [] }
        // Preserve the full URL syntax. Replacing the whole URL with a valid one could
        // accidentally turn malformed, inert Markdown into a link.
        for candidate in candidates.reversed() {
            probe.insert(candidate.key, at: candidate.offset)
        }
        guard let parsed = try? AttributedString(markdown: probe as String) else {
            partial = true
            return []
        }
        var destinations = Set<String>()
        var images = Set<String>()
        for run in parsed.runs {
            if let link = run.link, run.imageURL == nil, link.scheme == nil, link.host == nil,
                !link.path.hasPrefix("/")
            {
                destinations.insert(link.lastPathComponent)
            }
            if let image = run.imageURL { images.insert(image.lastPathComponent) }
        }
        count += candidates.count
        return candidates.compactMap { candidate in
            let name = candidate.key + old.lastPathComponent
            return destinations.contains(name) && !images.contains(name) ? candidate.change : nil
        }
    }

    /// Use the same Markdown link recognition as repair, including code,
    /// fragments and encoded names. This is an impact preview, never an edit.
    static func incoming(to file: WorkspaceFile, in root: URL) throws -> (paths: [String], partial: Bool) {
        let inventory = try RelatedPassageInventory.scan(root: root, includeDiagrams: false)
        var partial = inventory.partial
        var count = 0
        var paths = [String]()
        for document in inventory.documents where document.file != file.url {
            try Task.checkCancellation()
            let references = try changes(
                for: document, from: file.url, to: file.url, root: root, count: &count, partial: &partial)
            if !references.isEmpty {
                paths.append(document.file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/"))
            }
        }
        return (paths.sorted(), partial)
    }

    static func scan(root: URL, original: WorkspaceFile, destination: URL) throws -> Self? {
        guard destination.path == (try original.destination(named: destination.lastPathComponent)).path,
            original.url.path != destination.path, original.url.pathComponents.starts(with: root.pathComponents),
            WorkspaceFile.Version(destination) == original.version, oldPathIsFree(original.url, destination)
        else { return nil }
        let checkout = GitInspection.root(containing: root)
        let inventory = try RelatedPassageInventory.scan(root: root, includeDiagrams: false)
        guard let moved = inventory.documents.first(where: { $0.file.path == destination.path }) else { return nil }
        var files = [File]()
        var partial = inventory.partial
        var count = 0
        for document in inventory.documents.sorted(by: { $0.file.path < $1.file.path }) {
            try Task.checkCancellation()
            // The label, target and revision form one reference. Replacing just
            // the target breaks the discussion. Let the question report the move.
            guard !TeamQuestions.isRecord(document.file, bytes: document.data) else { continue }
            let changes = try changes(
                for: document, from: original.url, to: destination, root: root, count: &count, partial: &partial)
            if !changes.isEmpty { files.append(File(document: document, changes: changes)) }
            if count >= 512 || files.count >= 24 {
                partial = true
                break
            }
        }
        guard !files.isEmpty else { return nil }
        return Self(
            root: root, original: original, destination: destination, files: files,
            partial: partial, checkout: checkout, destinationBytes: moved.data)
    }

    private static func oldPathIsFree(_ old: URL, _ new: URL) -> Bool {
        var info = stat()
        guard let path = try? ReaderFileData.physicalPath(old) else { return false }
        if lstat(path, &info) != 0 { return errno == ENOENT }
        // A case-only rename on a case-insensitive volume still resolves under both spellings.
        // Check the actual entry name too. Both URLs still resolve after somebody renames
        // the file back, so comparing file IDs or lowercased paths alone cannot prove the move.
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, MarkdownDraft.key(old) == MarkdownDraft.key(new),
            let actual = try? URL(fileURLWithPath: new.path).resourceValues(forKeys: [.nameKey]).name
        else { return false }
        return actual == new.lastPathComponent
    }

    var moveIsCurrent: Bool {
        WorkspaceFile.Version(destination) == original.version && Self.oldPathIsFree(original.url, destination)
            && ReaderFileData.matchesSingleLink(destination, bytes: destinationBytes)
    }

    /// Recheck the whole selection before opening even the first editor. A stale selection needs
    /// another review. The previous destination must still be absent, including dangling symlinks.
    func prepare(selected: Set<Int>) throws -> [(MarkdownDraft, AssistantFileEdit)] {
        let chosen = files.filter { file in file.changes.contains { selected.contains($0.id) } }
        let urls = Set(chosen.map { $0.document.file } + [destination])
        guard !chosen.isEmpty, GitInspection.root(containing: root) == checkout, moveIsCurrent
        else { throw MarkdownDraft.Failure.conflict }
        let allowed = try AssistantProjectSearch.inventory(root, limitingTo: Array(urls))
        let context = AssistantRelatedContext(document: destination, source: "", root: root, included: [])
        guard
            urls.allSatisfy({ url in
                context.accepts([url]) && allowed?.contains(url.path) != false
                    && GitInspection.root(containing: url.deletingLastPathComponent()) == checkout
            })
        else { throw MarkdownDraft.Failure.conflict }
        return try chosen.map { file in
            try Task.checkCancellation()
            let draft = try MarkdownDraft(contentsOf: file.document.file)
            guard draft.savedBytes == file.document.data, let edit = file.edit(selected: selected) else {
                throw MarkdownDraft.Failure.conflict
            }
            return (draft, edit)
        }
    }
}
