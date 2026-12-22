import Foundation
import ReaderRendering

struct RelatedPassage: Sendable {
    enum Reason: String, Sendable { case linked, backlink, possible, ambiguous, selection }
    let url: URL
    let bytes: Data
    let range: NSRange
    let quote: String
    let heading: String?
    let metadata: String
    let reason: Reason
    let score: Int

    var current: Bool {
        (try? ReaderFileData.read(url, maximumBytes: bytes.count, requireSingleLink: true)) == bytes
    }
}

/// A snapshot of one granted folder. Each explicit lookup rereads the bounded
/// inventory. Reuse parsing only for identical bytes, then resolve links again:
/// adding one file can make a previously unique wiki target ambiguous.
struct RelatedPassageIndex: Sendable {
    let matches: [RelatedPassage]
    let partial: Bool
    private let root: URL
    private let pages: [URL: Page]

    private struct Line: Sendable {
        let number: Int
        let range: NSRange
        let text: String
    }

    private struct Link: Sendable {
        let line: Int
        let target: String
        let fragment: String?
        let wiki: Bool
    }

    private struct Page: Sendable {
        let url: URL
        let bytes: Data
        let lines: [Line]
        let links: [Link]
        let outline: ReaderDraftOutline
        let metadata: String
        let status: String?
        let aliases: [String]
        let partial: Bool

        init(file: URL, bytes: Data, source: String) throws {
            url = file
            self.bytes = bytes
            let diagram = ReaderMedia.isMermaidFile(file)
            let header = diagram ? nil : ReaderDocumentProperties(markdown: source)
            let fields = header?.items ?? []
            status = fields.first { $0.key == "status" }?.value?.lowercased()
            metadata = fields.compactMap { item -> String? in
                guard ["status", "decision", "release", "superseded_by", "supersedes"].contains(item.key ?? ""),
                    let value = item.value
                else { return nil }
                return String(value.prefix(60))
            }.joined(separator: " · ")
            aliases = fields.filter { $0.key == "aliases" || $0.key == "alias" }.flatMap { item -> [String] in
                item.children.compactMap(\.value) + [item.value].compactMap { $0 }
            }
            outline = ReaderDraftOutline(source: diagram ? "" : source)
            var found = [Line]()
            var number = 0
            let raw = source as NSString
            var start = 0
            while start < raw.length && found.count < 4096 {
                try Task.checkCancellation()
                var end = 0
                var next = 0
                raw.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
                number += 1
                defer { start = next }
                guard end > start, number > (header?.sourceLineCount ?? 0) else { continue }
                let range = NSRange(start..<end)
                let line = raw.substring(with: range)
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                found.append(Line(number: number, range: range, text: line))
            }
            lines = found
            var incomplete = start < raw.length
            var references = [Link]()
            if !diagram && source.contains("[") {
                if let parsed = try? AttributedString(
                    markdown: source, options: .init(appliesSourcePositionAttributes: true))
                {
                    for run in parsed.runs {
                        try Task.checkCancellation()
                        guard references.count < 1024 else {
                            incomplete = true
                            break
                        }
                        guard run.imageURL == nil, let line = run.markdownSourcePosition?.startLine,
                            line > (header?.sourceLineCount ?? 0)
                        else { continue }
                        if let url = run.link, url.scheme == nil, url.host == nil, url.query == nil,
                            !url.path.isEmpty, !url.path.hasPrefix("/"), !url.path.contains("\\"),
                            !url.path.contains(":")
                        {
                            references.append(
                                Link(
                                    line: line, target: url.path, fragment: url.fragment?.removingPercentEncoding,
                                    wiki: false))
                        } else if run.link == nil, run.inlinePresentationIntent?.contains(.code) != true,
                            run.presentationIntent?.components.contains(where: {
                                if case .codeBlock = $0.kind { return true }
                                return false
                            }) != true
                        {
                            let text = String(parsed[run.range].characters)
                            guard text.contains("[[") else { continue }
                            for match in text.matches(of: #/\[\[([^\[\]\n|#]+)(?:#([^\[\]\n|]+))?(?:\|[^\]\n]*)?\]\]/#)
                            {
                                guard references.count < 1024 else {
                                    incomplete = true
                                    break
                                }
                                references.append(
                                    Link(
                                        line: line, target: String(match.1), fragment: match.2.map(String.init),
                                        wiki: true))
                            }
                        }
                    }
                } else {
                    incomplete = true
                }
            }
            links = references
            partial = incomplete
        }
    }

    /// The changed lines of both versions matter when an author removes a term.
    static func impact(before: String, current: String) -> String {
        let old = before as NSString
        let new = current as NSString
        let changes = SnapshotEdit.markdown(before: before, current: current)
        return changes.flatMap { edit in
            [old.substring(with: edit.before), new.substring(with: edit.current)]
        }.joined(separator: "\n")
    }

    static func scan(
        root: URL, document: URL, source: String, focus: String,
        previous: Self? = nil, limit: Int = 512
    ) throws -> Self {
        guard AssistantProjectSearch.canSuggest(in: root), source.utf8.count <= 512 * 1024 else {
            throw CocoaError(.fileReadNoPermission)
        }
        let context = AssistantRelatedContext(document: document, source: source, root: root, included: [document])
        let inventory = try RelatedPassageInventory.scan(context, limit: limit, includeDiagrams: true)
        var pages = [URL: Page]()
        var partial = inventory.partial
        for file in inventory.documents {
            try Task.checkCancellation()
            if previous?.root == root, let cached = previous?.pages[file.file], cached.bytes == file.data {
                pages[file.file] = cached
            } else {
                pages[file.file] = try Page(file: file.file, bytes: file.data, source: file.text)
            }
            if pages[file.file]?.partial == true { partial = true }
        }
        let origin = try Page(file: document, bytes: Data(source.utf8), source: source)
        pages[document] = origin
        var paths = [String: URL]()
        var names = [String: Set<URL>]()
        for page in pages.values {
            let path = page.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            paths[path] = page.url
            let stem = (path as NSString).deletingPathExtension
            for label in [path, stem] {
                var parts = label.split(separator: "/")[...]
                while !parts.isEmpty {
                    names[parts.joined(separator: "/"), default: []].insert(page.url)
                    parts = parts.dropFirst()
                }
            }
            for alias in page.aliases { names[alias, default: []].insert(page.url) }
        }
        func targets(_ link: Link, from page: Page) -> Set<URL> {
            if link.wiki { return names[link.target] ?? [] }
            var parts = Array(page.url.deletingLastPathComponent().pathComponents.dropFirst(root.pathComponents.count))
            for piece in link.target.split(separator: "/") {
                if piece == "." { continue }
                if piece == ".." {
                    guard !parts.isEmpty else { return [] }
                    parts.removeLast()
                } else {
                    parts.append(String(piece))
                }
            }
            if let url = paths[parts.joined(separator: "/")] { return [url] }
            return []
        }
        var outward = [URL: Link]()
        var inbound = [URL: Link]()
        var ambiguous = Set<URL>()
        for page in pages.values {
            try Task.checkCancellation()
            for link in page.links {
                let hits = targets(link, from: page)
                if page.url == document {
                    if hits.count == 1, let hit = hits.first {
                        if outward[hit]?.fragment == nil { outward[hit] = link }
                    } else {
                        ambiguous.formUnion(hits)
                    }
                } else if hits.contains(document) {
                    if hits.count == 1 { inbound[page.url] = link } else { ambiguous.insert(page.url) }
                }
            }
        }
        let query = Query(source: source, focus: focus)
        var matches = [RelatedPassage]()
        for page in pages.values where page.url != document {
            try Task.checkCancellation()
            let out = outward[page.url]
            let back = inbound[page.url]
            let reason: RelatedPassage.Reason =
                out != nil ? .linked : back != nil ? .backlink : ambiguous.contains(page.url) ? .ambiguous : .possible
            let fragment = out?.fragment.flatMap { page.outline.range(for: $0) }
            let direct = reason == .linked || reason == .backlink
            var best = (score: Int.min, line: Optional<Line>.none)
            for line in page.lines {
                if line.number.isMultiple(of: 32) { try Task.checkCancellation() }
                var score = query.score(line.text, linked: direct)
                // Prefer the actual sentence linking to this instruction over a
                // historical replay table repeating only the old wording.
                if line.number == back?.line {
                    score += score >= 5 && query.matchesFocus(line.text) ? 10 : 1
                }
                if fragment?.location == line.range.location { score += 40 }
                if score > best.score { best = (score, line) }
            }
            guard let line = best.line, reason != .possible || best.score >= 5 else { continue }
            let heading = page.outline.headingID(at: line.range.location).flatMap { id in
                page.outline.headings.first { $0.id == id }?.title
            }
            let status = page.status ?? ""
            let weight =
                ["accepted", "approved"].contains(status)
                ? 5 : ["draft", "superseded", "rejected"].contains(status) ? -6 : 0
            let score = best.score + (direct ? 5 : 0) + (best.score >= 5 ? weight : 0)
            matches.append(
                RelatedPassage(
                    url: page.url, bytes: page.bytes, range: line.range, quote: line.text,
                    heading: heading, metadata: page.metadata, reason: reason, score: score))
        }
        matches.sort { $0.score == $1.score ? $0.url.path < $1.url.path : $0.score > $1.score }
        return Self(matches: matches, partial: partial || origin.partial || query.partial, root: root, pages: pages)
    }

    /// Treat a shared number or a directory name as insufficient evidence.
    /// No language-specific claim about a threshold or conflict is made here.
    private struct Query {
        let context: Set<String>
        let focus: Set<String>
        let phrases: [String]
        let partial: Bool

        static func tokens(_ text: String) -> Set<String> {
            Set(
                text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "%" }
                    .filter { $0.count >= 4 || $0.contains("%") }.map(String.init))
        }

        init(source: String, focus: String) {
            partial = focus.utf8.count > 8192
            let subject = String(focus.prefix(8192))
            self.focus = Self.tokens(subject)
            phrases = subject.split(whereSeparator: \.isNewline).prefix(24).compactMap {
                let value = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return value.count >= 3 && value.contains(where: \.isLetter) ? value : nil
            }
            if !subject.isEmpty, let found = source.range(of: subject, options: .literal) {
                let line = (source as NSString).lineRange(for: NSRange(found, in: source))
                context = Self.tokens((source as NSString).substring(with: line))
            } else {
                context = self.focus
            }
        }

        func matchesFocus(_ text: String) -> Bool {
            !Self.tokens(text).isDisjoint(with: focus)
        }

        func score(_ text: String, linked: Bool) -> Int {
            let lowercase = text.lowercased()
            let words = Self.tokens(lowercase)
            let shared = words.intersection(focus)
            let common = words.intersection(context)
            let literal = phrases.contains { lowercase.contains($0) }
            let identifier = shared.contains { $0.contains("_") && $0.contains(where: \.isLetter) }
            let phrase = literal && (linked || focus.count > 1 || identifier || phrases.contains { $0.count > 8 })
            let meaningful = common.filter { $0.contains(where: \.isLetter) }
            guard phrase || identifier || meaningful.count >= 2 || (linked && !shared.isEmpty) else { return 0 }
            return (phrase ? 9 : 0) + (identifier ? 11 : 0) + min(12, meaningful.count * 2)
                + min(5, shared.count * 2) + (shared.contains(where: { $0.contains("%") }) ? 4 : 0)
        }
    }
}
