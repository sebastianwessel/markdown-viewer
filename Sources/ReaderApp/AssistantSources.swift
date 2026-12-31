import AppKit
import CryptoKit
import ReaderRendering

struct AssistantPassage: Sendable {
    let url: URL
    let bytes: Data
    let range: NSRange
}

extension AssistantPassage {
    init(_ passage: RelatedPassage) {
        self.init(url: passage.url, bytes: passage.bytes, range: passage.range)
    }
}

/// Only explicitly selected saved files or passages. Labels omit absolute paths.
/// Ranges come from concatenation here, never from a model-supplied filename.
struct AssistantProject: Sendable {
    // Shared by the file picker, dropped files, Explore and final validation.
    // All excerpts in one file share a validated snapshot. The model
    // budgets tokens separately, after the reader has chosen the sources.
    static let maxBytes = 512 * 1024

    struct File: Sendable {
        let url: URL
        let range: NSRange
        let bytes: Data
        var excerpt: NSRange?
        // The owner validates pinned drafts and revisions independently of the working copy.
        var revisionLabel = ""
        var isRetired = false
        var snapshot: Bool { !revisionLabel.isEmpty }

        var current: Bool {
            snapshot || ReaderFileData.matchesSingleLink(url, bytes: bytes)
        }
    }
    let source: String
    let files: [File]

    // Historical quotations are citable but cannot supply a missing unit
    // for a different passage. Keep the original numbering for every source.
    var definitionRanges: [NSRange] { files.compactMap { $0.isRetired ? nil : $0.range } }

    // Keep source numbering intact. A typed question copied from the page
    // cannot serve as its own evidence, even through a shorter literal quote.
    func evidenceRanges(excluding question: String) -> [NSRange] {
        let query = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = source as NSString
        return files.map(\.range).filter {
            text.substring(with: $0).trimmingCharacters(in: .whitespacesAndNewlines) != query
        }
    }
    // Automatically discovered pages retain their checkout boundary through
    // approval, follow-ups and retries. Explicit file picks need no inventory.
    var discovery: AssistantRelatedContext.Selection?
    let revision: SHA256.Digest

    /// A quote and a visible name can stay identical across revisions. Bind
    /// navigation and citations to the same approved files, excerpts and bytes.
    private static func revision(
        of files: [File], source: String, commentRevision: SHA256.Digest? = nil, includesComments: Bool = false
    ) -> SHA256.Digest {
        var digest = SHA256()
        var hashes = [URL: SHA256.Digest]()
        for file in files {
            digest.update(data: Data(file.url.absoluteString.utf8))
            digest.update(data: Data([0]))
            if let excerpt = file.excerpt {
                digest.update(data: Data("\(excerpt.location):\(excerpt.length)".utf8))
                let hash = hashes[file.url] ?? SHA256.hash(data: file.bytes)
                hashes[file.url] = hash
                digest.update(data: Data(hash))
            }
            digest.update(data: Data([0]))
        }
        digest.update(data: Data(source.utf8))
        if let commentRevision {
            digest.update(data: Data([includesComments ? 1 : 0]))
            digest.update(data: Data(commentRevision))
        }
        return digest.finalize()
    }
    private(set) var highlight: String?
    // Discussion is additional context, never a document or an editable citation.
    private(set) var documentComments: String?
    private var commentRevision: SHA256.Digest?

    func commentsAreCurrent(_ current: @autoclosure () -> String?) -> Bool {
        guard let commentRevision else { return true }
        guard let text = current() else { return false }
        return SHA256.hash(data: Data(text.utf8)) == commentRevision
    }

    var excerptsOnly: Bool { files.first?.excerpt != nil }
    var editable: Bool { !files.contains { $0.snapshot || ReaderMedia.isMermaidFile($0.url) } }

    init?(
        passages: [AssistantPassage], highlight: String? = nil, pinnedRevision: String? = nil,
        includeSourceStatus: Bool = false
    ) {
        guard !passages.isEmpty else { return nil }
        var result = ""
        var list: [File] = []
        var budget = Self.maxBytes
        var texts = [URL: String]()
        var historical = Set<URL>()
        // Validate once per URL. Sorting within each file detects overlaps
        // without comparing every pair. Keep the approved order below.
        for (url, group) in Dictionary(grouping: passages, by: \.url) {
            let snapshot = pinnedRevision != nil && url == passages.first?.url
            guard let first = group.first, !snapshot || group.count == 1, url.isFileURL,
                ProjectDocumentIndex.isDocument(url), first.bytes.count <= budget,
                let text = String(data: first.bytes, encoding: .utf8), !text.contains("\0"),
                snapshot || ReaderFileData.matchesSingleLink(url, bytes: first.bytes)
            else { return nil }
            // The pin is separate from the checked rows. Derive status once
            // from each approved snapshot, including the pin, never a path.
            if includeSourceStatus, !ReaderMedia.isMermaidFile(url),
                PassageLibrary.Page.isHistorical(ReaderDocumentProperties(markdown: text))
            {
                historical.insert(url)
            }
            let length = text.utf16.count
            var end = 0
            for item in group.sorted(by: { $0.range.location < $1.range.location }) {
                guard item.bytes == first.bytes, item.range.location >= end, item.range.length > 0,
                    item.range.length <= length - item.range.location
                else { return nil }
                end = NSMaxRange(item.range)
            }
            budget -= first.bytes.count
            texts[url] = text
        }
        var offset = 0
        for passage in passages {
            let url = passage.url
            guard let text = texts[url], let span = Range(passage.range, in: text) else { return nil }
            let revision = list.isEmpty ? pinnedRevision.map { " · " + $0 } ?? "" : ""
            let status = historical.contains(url) ? " · Historical source (does not establish current policy)" : ""
            let label = "\n\n## \(list.count + 1) · \(url.lastPathComponent)\(revision)\(status)\n\n"
            result += label
            offset += label.utf16.count
            list.append(
                File(
                    url: url, range: NSRange(location: offset, length: passage.range.length),
                    bytes: passage.bytes, excerpt: passage.range, revisionLabel: revision,
                    isRetired: historical.contains(url)))
            result += text[span]
            offset += passage.range.length
        }
        source = result
        files = list
        revision = Self.revision(of: list, source: result)
        if let focus = highlight?.trimmingCharacters(in: .whitespacesAndNewlines), !focus.isEmpty,
            let firstPassage, firstPassage.range(of: focus, options: .literal) != nil, focus != firstPassage
        {
            self.highlight = focus
        }
    }

    init?(_ urls: [URL], documentComments: String? = nil) {
        let revision = documentComments.map { SHA256.hash(data: Data($0.utf8)) }
        self.init(urls, documentComments: documentComments, commentRevision: revision)
    }

    /// Remaining proposals depend on the original discussion. Keep only its
    /// fingerprint so a fresh recheck can't send private comments implicitly.
    init?(resuming old: AssistantProject) {
        self.init(old.files.map(\.url), documentComments: nil, commentRevision: old.commentRevision)
        discovery = old.discovery
    }

    private init?(_ urls: [URL], documentComments: String?, commentRevision: SHA256.Digest?) {
        guard !urls.isEmpty, Set(urls.map(MarkdownDraft.key)).count == urls.count else {
            return nil
        }
        var result = ""
        var list: [File] = []
        self.documentComments = documentComments
        self.commentRevision = commentRevision
        var budget = Self.maxBytes - (documentComments?.utf8.count ?? 0)
        var offset = 0
        for url in urls {
            guard url.isFileURL, ["md", "markdown", "mdown", "mkd"].contains(url.pathExtension.lowercased()),
                let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, size <= budget,
                let data = try? ReaderFileData.read(url, maximumBytes: budget, requireSingleLink: true),
                data.count <= budget,
                let text = String(data: data, encoding: .utf8), !text.contains("\0")
            else { return nil }
            budget -= data.count
            let label = "\n\n## \(list.count + 1) · \(url.lastPathComponent)\n\n"
            result += label
            offset += label.utf16.count
            list.append(File(url: url, range: NSRange(location: offset, length: text.utf16.count), bytes: data))
            result += text
            offset += text.utf16.count
        }
        source = result
        files = list
        revision = Self.revision(
            of: list, source: result, commentRevision: commentRevision, includesComments: documentComments != nil)
    }

    var current: Bool {
        var checked = Set<URL>()
        return files.allSatisfy { !checked.insert($0.url).inserted || $0.current }
    }

    func displayName(for url: URL) -> String {
        guard let file = files.first(where: { $0.url == url }) else { return url.lastPathComponent }
        return displayName(file)
    }

    func displayName(_ file: File, fullPath: Bool = false) -> String {
        let url = file.url
        let others = files.lazy.map(\.url).filter { $0 != url }
        let components = url.pathComponents
        for depth in 1...max(1, components.count - 1) {
            let suffix = components.suffix(depth)
            let matches = others.filter { $0.pathComponents.suffix(depth).elementsEqual(suffix) }
            // When one path is a suffix of the other (Guide.md and
            // Staff/Guide.md), stop at their common parent. Only a
            // deliberate disclosure of full paths needs the parent too.
            if matches.isEmpty
                || (!fullPath
                    && matches.allSatisfy({
                        $0.pathComponents.starts(with: components.dropLast(depth))
                    }))
            {
                return suffix.joined(separator: "/") + file.revisionLabel
            }
            if fullPath { break }
        }
        return url.path + file.revisionLabel
    }

    var firstPassage: String? {
        guard excerptsOnly, let first = files.first, let range = Range(first.range, in: source) else { return nil }
        return String(source[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Exclude generated file labels and keep excerpt-only reviews within their approved ranges.
    var documentBodies: String {
        files.compactMap { file in
            Range(file.range, in: source).map { String(source[$0]) }
        }.joined(separator: "\n\n")
    }

    func sourceFile(for item: AssistantEvidence) -> File? {
        guard item.projectRevision == nil || item.projectRevision == revision,
            let range = Range(item.sourceRange, in: source),
            source[range].utf8.elementsEqual(item.quote.utf8)
        else { return nil }
        return files.first { NSIntersectionRange($0.range, item.sourceRange) == item.sourceRange }
    }

    func resolve(_ item: AssistantEvidence) -> (URL, NSRange)? {
        guard let file = sourceFile(for: item),
            file.current
        else { return nil }
        return (
            file.url,
            NSRange(
                location: item.sourceRange.location - file.range.location + (file.excerpt?.location ?? 0),
                length: item.sourceRange.length)
        )
    }
}

/// A checkpoint is local. The old text is shared only in a dedicated,
/// explicitly selected scope. Keep complete changed lines and label omissions.
enum AssistantCheckpoint {
    struct Change: Sendable {
        let line: Int
        let previous: String
        let current: String

        var patch: String {
            func mark(_ value: String, sign: String) -> String {
                let text = value as NSString
                var position = 0
                var result = ""
                while position < text.length {
                    let line = text.lineRange(for: NSRange(location: position, length: 0))
                    result += sign + text.substring(with: line)
                    position = line.upperBound
                }
                return result
            }
            let old = mark(previous, sign: "-")
            let separator = old.last?.isNewline == false && !current.isEmpty ? "\n" : ""
            return old + separator + mark(current, sign: "+")
        }
    }

    static func hunks(from before: String, to after: String) -> [Change] {
        guard !before.utf8.elementsEqual(after.utf8) else { return [] }
        let old = before as NSString
        let new = after as NSString
        return SnapshotEdit.markdown(before: before, current: after).map { edit in
            Change(
                line: edit.sourceLine ?? 1, previous: old.substring(with: edit.before),
                current: new.substring(with: edit.current))
        }
    }

    static func changes(from before: String, to after: String) -> String? {
        let diff = hunks(from: before, to: after)
        return diff.isEmpty ? nil : diff.map(\.patch).joined(separator: "\n@@\n")
    }
}

/// Watch parent folders so an atomic replacement of a file is observed too.
/// The coalesced event is only a hint. Read just the original approved files
/// off the main thread and discard late results from a previous review.
@MainActor
final class AssistantSourceMonitor {
    enum Snapshot: Sendable {
        case document(URL, String)
        case project(AssistantProject)

        var folders: Set<URL> {
            switch self {
            case .document(let url, _): return [url.deletingLastPathComponent()]
            case .project(let project):
                return Set(project.files.compactMap { $0.snapshot ? nil : $0.url.deletingLastPathComponent() })
            }
        }

        @concurrent
        func matchesDisk() async -> Bool {
            switch self {
            case .document(let url, let source):
                guard let bytes = try? ReaderFileData.read(url, maximumBytes: source.utf8.count) else { return false }
                return bytes.elementsEqual(source.utf8)
            case .project(let project): return project.current
            }
        }
    }

    private var revision: UUID?
    private var events: ProjectEvents?
    private var pending: Task<Void, Never>?

    func watch(_ snapshot: Snapshot, revision: UUID, onChange: @escaping @MainActor () -> Void) {
        guard revision != self.revision else { return }
        stop()
        self.revision = revision
        events = ProjectEvents(folders: snapshot.folders) { [weak self] in
            guard let self, self.revision == revision else { return }
            self.pending?.cancel()
            self.pending = Task {
                let current = await snapshot.matchesDisk()
                guard !Task.isCancelled, !current else { return }
                onChange()
            }
        }
    }

    func stop() {
        revision = nil
        pending?.cancel()
        pending = nil
        events = nil
    }
}

@MainActor
final class AssistantMemory {
    struct Key: Hashable {
        let document: URL
        let revision: String
        let scope: AssistantConversation.Scope
        let provider: AssistantModel?
        let digest: SHA256.Digest
        var sessionID: UUID?
        var routedModel: String?
    }

    // One open Assistant session owns the current review for each scope and
    // provider. Changing the source retires that scope's previous judgments,
    // including the ones made with another provider. Closing releases them all.
    private var reviews = [Key: AssistantOverview]()

    func overview(_ key: Key, create: () -> AssistantOverview) -> AssistantOverview {
        let previous = reviews[key]
        reviews = reviews.filter { stored, _ in
            stored.scope != key.scope
                || (stored.document == key.document && stored.revision == key.revision && stored.digest == key.digest
                    && stored.provider != key.provider)
        }
        let model = previous?.copyForTab() ?? create()
        reviews[key] = model
        return model
    }

    func forget(_ key: Key) { reviews[key] = nil }
    func forget(scope: AssistantConversation.Scope) { reviews = reviews.filter { $0.key.scope != scope } }
}

extension AssistantProject {
    /// A small local index of parallel statements for a multi-part question.
    /// Keep the full context in the prompt. These are candidates, never proof
    /// that two settings have the same scope or supersede one another.
    func correspondingPassages(for question: String) -> [String] {
        guard files.count > 1, source.utf8.count <= 16_384, question.utf8.count <= 1_024 else { return [] }
        func phrases(_ text: String) -> [String] {
            let words = text.lowercased().split { !$0.isLetter && $0 != "_" }
            return zip(words, words.dropFirst()).compactMap { first, second in
                guard first.count >= 4, second.count >= 4 else { return nil }
                return String(first) + " " + String(second)
            }
        }
        let requested = phrases(question)
        guard !requested.isEmpty else { return [] }
        let text = source as NSString
        var hits = [String: [(Int, String)]]()
        for (index, file) in files.enumerated() {
            for line in text.substring(with: file.range).split(whereSeparator: \.isNewline) {
                guard line.utf8.count <= 240, line.contains(where: \.isNumber) else { continue }
                let statement = String(line)
                for phrase in Set(phrases(statement)) {
                    // Accept short inflections on the last word of the question.
                    guard requested.contains(where: { $0.hasPrefix(phrase) && $0.count - phrase.count <= 2 })
                    else { continue }
                    hits[phrase, default: []].append((index, statement))
                }
            }
        }
        var groups = [String]()
        var used = Set<String>()
        for key in requested {
            for topic in hits.keys.sorted() where key.hasPrefix(topic) {
                guard let matches = hits[topic], matches.count >= 2,
                    Set(matches.map { $0.0 }).count == matches.count,
                    matches.allSatisfy({ !used.contains($0.1) })
                else { continue }
                let lines = matches.map { $0.1 }
                used.formUnion(lines)
                groups.append(lines.joined(separator: "\n"))
            }
        }
        return used.count <= 6 && groups.joined().utf8.count <= 1024 ? groups : []
    }

    func recheckPrompt(_ request: String, question: String) -> String {
        let groups = correspondingPassages(for: question)
        guard !groups.isEmpty else { return request }
        return request + "\n\n" + """
            Possible corresponding statements from the selected files, grouped by the terms in the question.
            Check each group independently against its surrounding context. For each requested subject, first copy
            one complete line from each relevant file into quotes. Then answer in one short sentence about
            that subject only. Name the subject using a short exact phrase from the source in quotation
            marks. Write the rest in the requested language. Describe the current state, without
            inventing technical terms, inferring prior values or transferring values between settings. Use only the copied evidence for numbers and units.

            """ + groups.joined(separator: "\n\n")
    }
}
