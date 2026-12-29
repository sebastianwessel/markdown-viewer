import Foundation
import ReaderRendering

/// Derive reviewable destinations from two admitted snapshots. A matching
/// filename or a nearby heading alone is insufficient to identify a move.
enum IntegrityLinkOptions {
    private typealias Page = PassageLibrary.Page
    private typealias Link = PassageLibrary.Link

    struct Destination: Hashable, Sendable {
        let url: URL
        let section: ReaderHeading?

        func address(relativeTo root: URL) -> String {
            let path = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            return path + (section.map { "#" + $0.id } ?? "")
        }
    }

    static func suggestions(for issue: KnowledgeIndex.Issue, report: KnowledgeIntegrity)
        -> [(change: PassageChange, target: Destination)]
    {
        let source = issue.source
        let library = report.index.library
        guard report.issues.contains(where: { $0.fingerprint == issue.fingerprint }),
            let page = library.pages[source.url], !page.partial, page.bytes == source.bytes,
            let doc = String(data: page.bytes, encoding: .utf8), let span = Range(source.range, in: doc),
            doc[span].utf8.elementsEqual(source.quote.utf8)
        else { return [] }
        let matches = Set(
            page.links.filter {
                $0.line == source.sourceLine && ($0.target + ($0.fragment.map { "#" + $0 } ?? "")) == issue.title
            })
        guard matches.count == 1, let link = matches.first,
            let range = destination(link, in: source.quote)
        else { return [] }

        let directory = PassageLibrary.Directory(library)
        let prior = report.baseline.library
        let address = String(source.quote[range])
        let fragment = String(address.drop(while: { $0 != "#" }))
        var candidates = [String]()
        switch issue.kind {
        case .missingLink:
            if let path = directory.relativePath(link, from: page),
                let old = prior.pages[library.root.appendingPathComponent(path)], !old.partial, !old.bytes.isEmpty
            {
                let copies = library.pages.values.filter { prior.pages[$0.url] == nil && $0.bytes == old.bytes }
                if copies.count == 1, let copy = copies.first,
                    let path = relativePath(to: copy.url, from: page.url)
                {
                    candidates.append(path + fragment)
                }
            }
        case .missingHeading:
            if let id = link.fragment, let target = directory.targets(link, from: page).first,
                let old = prior.pages[target], let current = library.pages[target],
                let renamed = renamedHeading(id, from: old, to: current)
            {
                candidates.append(String(address.prefix(while: { $0 != "#" })) + "#" + renamed)
            }
        case .ambiguous where link.wiki:
            let targets = directory.targets(link, from: page)
            for option in issue.related where targets.contains(option.url) {
                let path = option.url.pathComponents.dropFirst(library.root.pathComponents.count).joined(separator: "/")
                guard !path.contains(where: { "[]|#\\".contains($0) || $0.isNewline }) else { continue }
                candidates.append(path + fragment)
            }
        default: return []
        }
        // If only the destination changed, allow the author to reinstate the
        // earlier spelling, provided the destination still resolves today.
        if let previous = report.previous(for: source) {
            let prefix = source.quote[..<range.lowerBound]
            let suffix = source.quote[range.upperBound...]
            if previous.quote.utf8.starts(with: prefix.utf8), previous.quote.hasSuffix(suffix),
                previous.quote.count > prefix.count + suffix.count
            {
                candidates.append(String(previous.quote.dropFirst(prefix.count).dropLast(suffix.count)))
            }
        }

        var offered = Set<Destination>()
        return Set(candidates).sorted().compactMap { address in
            let candidate = PassageChange(
                source: source, replacement: source.quote.replacingCharacters(in: range, with: address))
            guard let target = verifiedTarget(of: candidate, page: page, directory: directory, root: library.root),
                offered.insert(target).inserted
            else { return nil }
            return (candidate, target)
        }
    }

    /// The new target may never have been cited by the original broken link.
    /// Keep its exact bytes with the proposal so approval can detect replacement.
    static func evidence(for change: PassageChange, in report: KnowledgeIntegrity) -> [URL: Data] {
        let library = report.index.library
        guard let page = library.pages[change.source.url], !page.partial,
            let target = verifiedTarget(
                of: change, page: page,
                directory: PassageLibrary.Directory(library), root: library.root),
            let bytes = library.pages[target.url]?.bytes
        else { return [:] }
        return [target.url: bytes]
    }

    private static func verifiedTarget(
        of change: PassageChange, page: Page, directory: PassageLibrary.Directory, root: URL
    ) -> Destination? {
        // Confirm with the reader's parser in full document context. Reject
        // guesses inside code, descriptions and inert link-shaped text.
        let source = change.source
        let line = change.replacement
        guard page.bytes == source.bytes, !line.contains(where: \.isNewline),
            let doc = String(data: page.bytes, encoding: .utf8), let span = Range(source.range, in: doc),
            doc[span].utf8.elementsEqual(source.quote.utf8)
        else { return nil }
        let proposed = doc.replacingCharacters(in: span, with: line)
        let skip = ReaderDocumentProperties(markdown: doc)?.sourceLineCount ?? 0
        guard let parsed = try? Page.references(in: proposed, diagram: false, skip: skip),
            !parsed.incomplete, parsed.links.count == page.links.count
        else { return nil }
        let changed = zip(page.links, parsed.links).filter { $0 != $1 }
        guard let (link, replacement) = changed.first,
            changed.allSatisfy({ $0 == link && $1 == replacement }),
            link.line == source.sourceLine, replacement.line == link.line, replacement.wiki == link.wiki,
            let original = destination(link, in: source.quote),
            let address = destination(replacement, in: line),
            source.quote.replacingCharacters(in: original, with: line[address]).utf8.elementsEqual(line.utf8)
        else { return nil }
        let targets = directory.targets(replacement, from: page)
        guard targets.count == 1, let target = targets.first, let candidate = directory.pages[target],
            !candidate.partial, !TeamQuestions.isRecord(candidate, root: root)
        else { return nil }
        if let anchor = replacement.fragment, !anchor.isEmpty {
            let headings = candidate.outline.headings
            guard
                let section = headings.first(where: { $0.id == anchor })
                    ?? headings.first(where: { $0.title == anchor })
            else { return nil }
            return Destination(url: target, section: section)
        }
        return Destination(url: target, section: nil)
    }

    private static func destination(_ link: Link, in line: String) -> Range<String.Index>? {
        let ranges: [Range<String.Index>]
        if link.wiki {
            let label = link.target + (link.fragment.map { "#" + $0 } ?? "")
            ranges = line.matches(of: #/\[\[([^\[\]|\n]+)(?:\|[^\]\n]*)?\]\]/#)
                .filter { $0.1 == label }.map { $0.1.startIndex..<$0.1.endIndex }
        } else {
            guard let regex = LinkRepair.links else { return nil }
            ranges = regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { match in
                let field = match.range(at: 1).location == NSNotFound ? 2 : 1
                guard let range = Range(match.range(at: field), in: line),
                    let url = URL(string: String(line[range])), url.scheme == nil, url.host == nil,
                    url.query == nil, url.path == link.target, url.fragment?.removingPercentEncoding == link.fragment
                else { return nil }
                return range
            }
        }
        return ranges.count == 1 ? ranges.first : nil
    }

    private static func relativePath(to file: URL, from source: URL) -> String? {
        let base = source.deletingLastPathComponent().pathComponents
        let path = file.pathComponents
        let common = zip(base, path).prefix(while: { $0 == $1 }).count
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        let relative =
            String(repeating: "../", count: base.count - common) + path.dropFirst(common).joined(separator: "/")
        return relative.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    /// Require the section body to be nonempty and unique on both revisions.
    private static func renamedHeading(_ id: String, from old: Page, to current: Page) -> String? {
        guard !old.partial, !current.partial, !current.hasCustomAnchors else { return nil }
        func sections(_ page: Page) -> [(heading: ReaderHeading, body: String)] {
            guard let source = String(data: page.bytes, encoding: .utf8) else { return [] }
            let text = source as NSString
            var end = text.length
            return page.outline.headings.reversed().compactMap { heading in
                guard let range = page.outline.range(for: heading.id), NSMaxRange(range) <= end else { return nil }
                defer { end = range.location }
                let body = text.substring(with: NSRange(NSMaxRange(range)..<end)).trimmingCharacters(
                    in: .whitespacesAndNewlines)
                return (heading, body)
            }
        }
        let prior = sections(old)
        guard let section = prior.first(where: { $0.heading.id == id || $0.heading.title == id }),
            !section.body.isEmpty, prior.count(where: { $0.body == section.body }) == 1
        else { return nil }
        let matches = sections(current).filter { $0.body == section.body && $0.heading.level == section.heading.level }
        return matches.count == 1 ? matches.first?.heading.id : nil
    }
}
