import Foundation
import ReaderRendering

/// Parsed local sources shared by folder review and passage search. The caller
/// supplies a freshly admitted inventory in its own order. A draft or historical
/// origin is visible only in this lookup, never in the saved document cache.
struct PassageLibrary: Sendable {
    let root: URL
    let documents: [RelatedPassageInventory.Document]
    let pages: [URL: Page]
    let coverage: KnowledgeCoverage

    init(
        root: URL, documents: [RelatedPassageInventory.Document], coverage: KnowledgeCoverage,
        previous: PassageLibrary?, overlay: Page? = nil
    ) throws {
        self.root = root
        self.documents = documents
        let prior = previous?.root == root ? previous : nil
        var pages = [URL: Page]()
        var coverage = coverage
        for document in documents {
            try Task.checkCancellation()
            if let cached = prior?.pages[document.file], cached.bytes == document.data {
                pages[document.file] = cached
            } else {
                pages[document.file] = try Page(file: document.file, bytes: document.data, source: document.text)
            }
        }
        if let overlay { pages[overlay.url] = overlay }
        coverage.truncated += pages.values.count(where: { $0.partial })
        self.pages = pages
        self.coverage = coverage
    }

    /// Without the overlay. A draft or historical origin must not outlive its lookup.
    var savedOnly: Self {
        let files = Set(documents.map(\.file))
        return Self(
            root: root, documents: documents, pages: pages.filter { files.contains($0.key) }, coverage: coverage)
    }

    private init(
        root: URL, documents: [RelatedPassageInventory.Document], pages: [URL: Page], coverage: KnowledgeCoverage
    ) {
        self.root = root
        self.documents = documents
        self.pages = pages
        self.coverage = coverage
    }

    func matches(_ admitted: [RelatedPassageInventory.Document]) -> Bool {
        documents.elementsEqual(admitted, by: { $0.file == $1.file && $0.data == $1.data })
    }

    struct Line: Sendable {
        let number: Int
        let range: NSRange
        let text: String
        let facts: [String]
        let prepared: PassageQuery.Prepared?
        let canSample: Bool
        var overlapsComment = false
    }

    struct Link: Hashable, Sendable {
        let line: Int
        let target: String
        let fragment: String?
        let wiki: Bool
    }

    struct Page: Sendable {
        let url: URL
        let bytes: Data
        let lines: [Line]
        let links: [Link]
        let outline: ReaderDraftOutline
        private let headingTitles: [String: String]
        private let sectionScopes: [String: AssistantClarity.SectionScope]
        let hasCustomAnchors: Bool
        let metadata: String
        let status: String?
        let isRetired: Bool
        // An absent header has an empty scope. An unreadable or ambiguous
        // scope can be discussed, but cannot authorize a value transfer.
        let ruleScope: [String: String]?
        let aliases: [String]
        let partial: Bool

        private static func scope(in header: ReaderDocumentProperties?) -> [String: String]? {
            guard let header else { return [:] }
            guard let items = header.items else { return nil }
            let keys: Set<String> = [
                "version", "release", "environment", "audience", "region", "period", "jurisdiction",
            ]
            var values = [String: String]()
            for field in items {
                guard let key = field.key?.lowercased(), keys.contains(key) else { continue }
                guard values[key] == nil, field.kind == .string || field.kind == .number,
                    let value = field.value, value != "\"\""
                else { return nil }
                values[key] = value.lowercased()
            }
            return values
        }

        /// A document can be retired without naming an explicit status.
        static func isHistorical(_ header: ReaderDocumentProperties?) -> Bool {
            let fields = header?.items ?? []
            let status = fields.first { $0.key?.lowercased() == "status" }?.value?.lowercased()
            return ["archived", "historical", "obsolete", "retired", "superseded", "rejected"].contains(status ?? "")
                || fields.contains {
                    guard $0.key?.lowercased() == "superseded_by" else { return false }
                    if !$0.children.isEmpty { return true }
                    guard $0.kind == .string || $0.kind == .number, let value = $0.value else { return false }
                    return value != "\"\"" && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
        }

        init(file: URL, bytes: Data, source: String) throws {
            url = file
            self.bytes = bytes
            let diagram = ReaderMedia.isMermaidFile(file)
            let header = diagram ? nil : ReaderDocumentProperties(markdown: source)
            let fields = header?.items ?? []
            status = fields.first { $0.key?.lowercased() == "status" }?.value?.lowercased()
            isRetired = Self.isHistorical(header)
            ruleScope = Self.scope(in: header)
            let keys = [
                "status", "decision", "release", "version", "owner", "audience", "environment",
                "superseded_by", "supersedes",
            ]
            var values = [String: String]()
            for field in fields {
                if let key = field.key, keys.contains(key), let value = field.value {
                    values[key] = value
                }
            }
            metadata = keys.compactMap { key in values[key].map { String($0.prefix(60)) } }.joined(separator: " · ")
            aliases = fields.filter { $0.key == "aliases" || $0.key == "alias" }.flatMap { item -> [String] in
                item.children.compactMap(\.value) + [item.value].compactMap { $0 }
            }
            outline = ReaderDraftOutline(source: diagram ? "" : source)
            headingTitles = Dictionary(uniqueKeysWithValues: outline.headings.map { ($0.id, $0.title) })
            let base = AssistantClarity.SectionScope(values: ruleScope ?? [:])
            var scopes = [String: AssistantClarity.SectionScope]()
            var ancestors = [(level: Int, scope: AssistantClarity.SectionScope)]()
            for heading in outline.headings {
                while let last = ancestors.last, last.level >= heading.level { ancestors.removeLast() }
                let context = (ancestors.last?.scope ?? base).including(heading.title)
                ancestors.append((heading.level, context))
                if context != base { scopes[heading.id] = context }
            }
            sectionScopes = scopes
            hasCustomAnchors =
                source.localizedCaseInsensitiveContains("<a ") || source.contains("{#")
                || source.localizedCaseInsensitiveContains("id=")
            var found = [Line]()
            var truncated = false
            var insideComment = false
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
                // Score the same exact excerpt that can later be inspected or shared.
                // Keep UTF-16 offsets even when a long paragraph contains emoji.
                let line = raw.substring(with: NSRange(start..<end))
                // Keep comments available for deliberate inspection, but never
                // preselect a line containing hidden text, even across chunks.
                let overlapsComment = insideComment || line.contains("<!--")
                if overlapsComment {
                    var tail = line[...]
                    while let delimiter = tail.range(of: insideComment ? "-->" : "<!--") {
                        insideComment.toggle()
                        tail = tail[delimiter.upperBound...]
                    }
                }
                var rest = line[...]
                var location = start
                while !rest.isEmpty {
                    try Task.checkCancellation()
                    var chunk = rest.prefix(320)
                    if chunk.endIndex < rest.endIndex,
                        let space = chunk.suffix(96).lastIndex(where: \.isWhitespace)
                    {
                        chunk = rest[...space]
                    }
                    let length = chunk.utf16.count
                    if chunk.contains(where: { !$0.isWhitespace }) {
                        guard found.count < 4096 else { break }
                        let text = String(chunk)
                        // Bound derived word sets even on a long or dense page.
                        let prepare = found.count < 8 && location + length <= 1024
                        found.append(
                            Line(
                                number: number, range: NSRange(location: location, length: length),
                                text: text, facts: PassageFacts.extract(text),
                                prepared: prepare ? PassageQuery.Prepared(text) : nil,
                                canSample: !text.hasPrefix("#") && !text.hasPrefix("|")
                                    && text.lazy.filter(\.isLetter).prefix(16).count == 16,
                                overlapsComment: overlapsComment))
                    }
                    location += length
                    rest = rest[chunk.endIndex...]
                }
                if !rest.isEmpty { truncated = true }
            }
            lines = found
            let parsed = try Self.references(in: source, diagram: diagram, skip: header?.sourceLineCount ?? 0)
            links = parsed.links
            partial = truncated || start < raw.length || parsed.incomplete
        }

        /// Both detection and proposed repairs must agree on which Markdown
        /// destinations are links, including multi-line comments and code.
        static func references(in source: String, diagram: Bool, skip: Int) throws -> (links: [Link], incomplete: Bool)
        {
            var incomplete = false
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
                            line > skip
                        else { continue }
                        if let url = run.link, url.scheme == nil, url.host == nil, url.query == nil,
                            !url.path.isEmpty || url.fragment != nil, !url.path.hasPrefix("/"),
                            !url.path.contains("\\"),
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
            return (references, incomplete)
        }

        func instructionScope(at location: Int) -> AssistantClarity.SectionScope? {
            guard let ruleScope else { return nil }
            if !sectionScopes.isEmpty, let id = outline.headingID(at: location), let scope = sectionScopes[id] {
                return scope
            }
            return .init(values: ruleScope)
        }

        func heading(at location: Int) -> String? {
            outline.headingID(at: location).flatMap { headingTitles[$0] }
        }

        func excerpt(_ line: Line, reason: RelatedPassage.Reason = .possible) -> RelatedPassage {
            RelatedPassage(
                url: url, bytes: bytes, range: line.range, quote: line.text, heading: heading(at: line.range.location),
                metadata: metadata, reason: reason, score: 0, sourceLine: line.number,
                overlapsComment: line.overlapsComment, isRetired: isRetired)
        }

        func excerpt(at position: Int?, reason: RelatedPassage.Reason = .linked) -> RelatedPassage? {
            guard let line = lines.first(where: { $0.range.location >= (position ?? 0) }) else { return nil }
            return excerpt(line, reason: reason)
        }
    }

    /// Resolve only against the admitted snapshot. Never follow a Markdown path on disk.
    struct Directory: Sendable {
        private let root: URL
        let pages: [URL: Page]
        private var paths = [String: URL]()
        private var names = [String: Set<URL>]()

        init(_ library: PassageLibrary) {
            root = library.root
            pages = library.pages
            for page in pages.values {
                let path = page.url.path(below: root)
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
        }

        func relativePath(_ link: Link, from page: Page) -> String? {
            guard !link.wiki, !link.target.isEmpty else { return nil }
            var parts = Array(page.url.deletingLastPathComponent().pathComponents.dropFirst(root.pathComponents.count))
            for piece in link.target.split(separator: "/") {
                if piece == "." { continue }
                if piece == ".." {
                    guard !parts.isEmpty else { return nil }
                    parts.removeLast()
                } else {
                    guard !piece.hasPrefix(".") else { return nil }
                    parts.append(String(piece))
                }
            }
            return parts.joined(separator: "/")
        }

        func targets(_ link: Link, from page: Page) -> Set<URL> {
            if link.wiki { return names[link.target] ?? [] }
            if link.target.isEmpty { return [page.url] }
            if let path = relativePath(link, from: page), let target = paths[path] { return [target] }
            return []
        }
    }
}
