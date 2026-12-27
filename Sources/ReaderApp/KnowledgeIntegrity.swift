import Foundation
import ReaderRendering

/// A comparison of two local revisions. The older texts are evidence only.
/// Never infer approval, publication, or a successful fix from a missing result.
struct KnowledgeIntegrity: Sendable {
    struct Change: Equatable, Sendable {
        let url: URL
        let before: Data?
        let after: Data?
    }

    let baseline: KnowledgeIndex
    let index: KnowledgeIndex
    let issues: [KnowledgeIndex.Issue]
    let resolved: [KnowledgeIndex.Issue]
    let unchecked: [URL]
    private let selectedFingerprint: String?

    var existing: Bool { selectedFingerprint != nil }

    /// The saved inventory can be reused even if another change could not be read.
    func hasSameInputs(as other: Self?) -> Bool {
        guard let other else { return false }
        return baseline.generation == other.baseline.generation && index.generation == other.index.generation
            && unchecked == other.unchecked && selectedFingerprint == other.selectedFingerprint
    }

    var partial: Bool {
        !unchecked.isEmpty || baseline.coverage.partial || index.coverage.partial
            || baseline.window != index.window
    }

    /// Check completed writes against the actual saved library. Only overlay
    /// prior bytes on admitted files or on a confirmed deletion. An unrelated
    /// edit in another window must not be attributed to this save.
    static func check(
        root: URL, changes: [Change], previous: Self? = nil, latest current: KnowledgeIndex? = nil
    ) throws -> Self {
        let prior = previous?.index.root == root ? previous : nil
        let latest = try current ?? KnowledgeIndex.scan(root: root, previous: prior?.index)
        var files = Dictionary(uniqueKeysWithValues: latest.library.documents.map { ($0.file, $0.data) })
        var entries = latest.inventory.entries
        var omitted = Set<URL>()
        for (file, sequence) in Dictionary(grouping: changes, by: \.url) {
            try Task.checkCancellation()
            guard let first = sequence.first, let last = sequence.last,
                let path = KnowledgeSnapshot.path(file, under: root),
                zip(sequence, sequence.dropFirst()).allSatisfy({ $0.after == $1.before }),
                files[file] == last.after,
                last.after != nil || latest.inventory.confirmsMissing(path),
                latest.library.pages[file]?.partial != true
            else {
                omitted.insert(file)
                continue
            }
            guard first.before != last.after else { continue }
            files[file] = first.before
            if first.before == nil {
                entries.remove(path.lowercased())
            } else {
                entries.insert(path.lowercased())
            }
        }
        let earlier = try KnowledgeSnapshot.index(
            root: root, files: files, folders: latest.inventory.enumeratedFolders, entries: entries,
            coverage: latest.inventory.coverage, window: latest.window, previous: prior?.baseline ?? latest,
            omitted: &omitted)
        return try compare(before: earlier, after: latest, unchecked: omitted)
    }

    /// Both manifests come from the same authorized Git project. Interpret
    /// only the exact supplied bytes. Reading a supporting file from disk here
    /// could accidentally make an unselected local change part of the review.
    static func compare(
        root: URL, before: [URL: Data], after: [URL: Data], partial: Bool = false
    ) throws -> Self {
        var folders: Set<String> = [""]
        if partial {
            folders.removeAll()
        } else {
            for file in Set(before.keys).union(after.keys) {
                try Task.checkCancellation()
                if let path = KnowledgeSnapshot.path(file, under: root) {
                    folders.insert((path as NSString).deletingLastPathComponent)
                }
            }
        }
        var coverage = KnowledgeCoverage()
        coverage.limited = partial
        var omitted = Set<URL>()
        let baseline = try KnowledgeSnapshot.index(
            root: root, files: before, folders: folders, coverage: coverage, omitted: &omitted)
        let current = try KnowledgeSnapshot.index(
            root: root, files: after, folders: folders, coverage: coverage, previous: baseline, omitted: &omitted)
        return try compare(before: baseline, after: current, unchecked: omitted)
    }

    /// Compare a single candidate against independent immutable histories.
    static func integration(root: URL, parents: [[URL: Data]], result: [URL: Data], partial: Bool) throws -> [Self] {
        var folders = Set<String>()
        if !partial {
            folders.insert("")
            for snapshot in parents + [result] {
                for file in snapshot.keys {
                    if let path = KnowledgeSnapshot.path(file, under: root) {
                        folders.insert((path as NSString).deletingLastPathComponent)
                    }
                }
            }
        }
        var coverage = KnowledgeCoverage()
        coverage.limited = partial
        var omitted = Set<URL>()
        let after = try KnowledgeSnapshot.index(
            root: root, files: result, folders: folders, entries: [], coverage: coverage, omitted: &omitted)
        return try parents.map { files in
            var unchecked = omitted
            let before = try KnowledgeSnapshot.index(
                root: root, files: files, folders: folders, entries: [], coverage: coverage, previous: after,
                omitted: &unchecked)
            return try compare(before: before, after: after, unchecked: unchecked)
        }
    }

    /// An existing finding can use the same repair flow without attributing
    /// it to a recent edit. Unrelated new findings cannot replace the selection.
    static func review(_ issue: KnowledgeIndex.Issue, in index: KnowledgeIndex) -> Self? {
        guard issue.kind.affectsIntegrity,
            let current = index.issues.first(where: {
                $0.fingerprint == issue.fingerprint && $0.source.url == issue.source.url
            })
        else { return nil }
        return Self(
            baseline: index, index: index, issues: [current], resolved: [], unchecked: [],
            selectedFingerprint: current.fingerprint)
    }

    func rechecking(index: KnowledgeIndex) throws -> Self {
        guard let selectedFingerprint else {
            return try Self.compare(before: baseline, after: index, unchecked: Set(unchecked))
        }
        try Task.checkCancellation()
        guard index.root == baseline.root else { throw CocoaError(.fileReadNoPermission) }
        return Self(
            baseline: baseline, index: index, issues: index.issues.filter { $0.fingerprint == selectedFingerprint },
            resolved: [], unchecked: unchecked, selectedFingerprint: selectedFingerprint)
    }

    func markingUnchecked(_ files: Set<URL>) -> Self {
        guard !files.isEmpty else { return self }
        return Self(
            baseline: baseline, index: index, issues: issues, resolved: [],
            unchecked: files.union(unchecked).sorted { $0.path < $1.path }, selectedFingerprint: selectedFingerprint)
    }

    static func compare(
        before: KnowledgeIndex, after: KnowledgeIndex, unchecked: Set<URL> = []
    ) throws -> Self {
        try Task.checkCancellation()
        guard before.root == after.root else { throw CocoaError(.fileReadNoPermission) }
        let earlier = before.issues.filter { $0.kind.affectsIntegrity }
        let current = after.issues.filter { $0.kind.affectsIntegrity }
        let incomplete =
            !unchecked.isEmpty || before.window != after.window
            || before.coverage.partial || after.coverage.partial
        var introduced = [KnowledgeIndex.Issue]()
        if before.window == after.window {
            introduced = try difference(current, from: earlier)
            introduced += try after.emptiedReferences(since: before, reported: introduced)
        }
        return Self(
            baseline: before, index: after, issues: introduced,
            resolved: incomplete ? [] : try difference(earlier, from: current),
            unchecked: unchecked.sorted { $0.path < $1.path }, selectedFingerprint: nil)
    }

    /// IDs retain review state. File fingerprints invalidate stale actions.
    /// Neither alone establishes a new finding. Compare the marked passages
    /// instead, ignoring positions and unrelated edits on the same page.
    private static func difference(
        _ items: [KnowledgeIndex.Issue], from prior: [KnowledgeIndex.Issue]
    ) throws -> [KnowledgeIndex.Issue] {
        // A discussion holds a bounded set of passages. Removing a page can
        // move unchanged instructions between discussions of the same rule.
        var peers = [KnowledgeRule.NumericContext: Set<Observation.Mark>]()
        var known = Set<Observation>()
        var groups = [Observation.Mark: [Observation]]()
        for issue in prior {
            try Task.checkCancellation()
            let item = Observation(issue)
            if let rule = issue.repeatedRule {
                peers[rule, default: []].formUnion(item.passages)
            }
            if issue.kind == .changedCopy || issue.kind == .ambiguous {
                for passage in item.passages { groups[passage, default: []].append(item) }
            } else {
                known.insert(item)
            }
        }
        return try items.filter { issue in
            try Task.checkCancellation()
            let candidate = Observation(issue)
            if let rule = issue.repeatedRule, let previous = peers[rule] {
                return !previous.isSuperset(of: candidate.passages)
            }
            // Removing one of several competing rules cannot by itself
            // introduce the remaining disagreement. A prior superset must
            // contain this source, even if it used to be a supporting page.
            if issue.kind == .changedCopy || issue.kind == .ambiguous {
                let related = groups[Observation.Mark(issue.source)] ?? []
                return !related.contains {
                    $0.kind == candidate.kind && $0.destination == candidate.destination
                        && $0.passages.isSuperset(of: candidate.passages)
                }
            }
            return !known.contains(candidate)
        }
    }

    private struct Observation: Hashable {
        let kind: KnowledgeIndex.Kind
        let destination: String?
        let passages: Set<Mark>

        struct Mark: Hashable {
            let file: URL
            let heading: String?
            let text: String

            init(_ passage: RelatedPassage) {
                file = passage.url
                heading = passage.heading
                text = passage.quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
        }

        init(_ issue: KnowledgeIndex.Issue) {
            kind = issue.kind
            // A single line can contain several destinations. Losing a
            // second one is a new issue even when the reader did not change.
            destination = [.missingHeading, .missingLink, .ambiguous].contains(kind) ? issue.title : nil
            // A missing anchor's target excerpt is navigation context only.
            let evidence = kind == .missingHeading ? [] : issue.related
            passages = Set(([issue.source] + evidence).map(Mark.init))
        }
    }

    func changed(_ passage: RelatedPassage) -> Bool {
        guard let current = index.library.pages[passage.url], current.bytes == passage.bytes else { return false }
        guard let old = baseline.library.pages[passage.url] else { return true }
        let wholeLine = current.lines.contains { $0.range == passage.range }
        return old.bytes != passage.bytes
            && !old.lines.contains {
                (wholeLine ? $0.text == passage.quote : $0.text.contains(passage.quote))
                    && old.heading(at: $0.range.location) == passage.heading
            }
    }

    /// Restore only an unambiguous single replaced line. Matching a line
    /// number alone could reintroduce a neighboring instruction after a move.
    func previous(for passage: RelatedPassage) -> RelatedPassage? {
        guard changed(passage), let old = baseline.library.pages[passage.url],
            let new = index.library.pages[passage.url], !old.partial, !new.partial,
            let position = new.lines.firstIndex(where: { $0.range == passage.range }),
            new.lines[position].text == passage.quote,
            new.lines.count(where: { $0.text == passage.quote }) == 1
        else { return nil }

        func boundary(_ neighbor: Int) -> Int? {
            if neighbor < 0 { return -1 }
            if neighbor >= new.lines.count { return old.lines.count }
            let anchor = new.lines[neighbor].text
            guard let first = old.lines.firstIndex(where: { $0.text == anchor }),
                old.lines.lastIndex(where: { $0.text == anchor }) == first,
                new.lines.count(where: { $0.text == anchor }) == 1
            else { return nil }
            return first
        }
        guard let start = boundary(position - 1), let end = boundary(position + 1), end == start + 2 else {
            return nil
        }
        let previous = old.excerpt(old.lines[start + 1])
        guard previous.heading == passage.heading,
            !new.lines.contains(where: { $0.text == previous.quote }),
            old.lines.count(where: { $0.text == previous.quote }) == 1
        else { return nil }
        return previous
    }
}

extension KnowledgeIndex.Kind {
    fileprivate var affectsIntegrity: Bool {
        switch self {
        case .missingLink, .missingHeading, .ambiguous, .clarification, .changedCopy, .gap: true
        case .topic, .task, .repeated: false
        }
    }
}

/// A version provided by the caller has no local inode or modification date.
/// Keep it separate from the shared disk cache, including on partial failures.
private enum KnowledgeSnapshot {
    static func path(_ file: URL, under root: URL) -> String? {
        let base = root.pathComponents
        let parts = file.pathComponents.dropFirst(base.count)
        guard root.isFileURL, file.isFileURL, file.host == root.host,
            file.pathComponents.starts(with: base), !parts.isEmpty,
            !parts.contains(where: { $0.hasPrefix(".") || $0.isEmpty || $0.contains("/") || $0.contains("\0") }),
            !parts.dropLast().contains(where: { ProjectDocumentIndex.ignoredDirectories.contains($0.lowercased()) }),
            ProjectDocumentIndex.isDocument(file)
        else { return nil }
        return parts.joined(separator: "/")
    }

    static func index(
        root: URL, files: [URL: Data], folders: Set<String>, entries: Set<String>? = nil,
        coverage: KnowledgeCoverage, window: KnowledgeWindow = .init(),
        previous: KnowledgeIndex? = nil, omitted: inout Set<URL>
    ) throws -> KnowledgeIndex {
        var documents = [RelatedPassageInventory.Document]()
        var observed = entries ?? []
        var count = coverage
        var budget = RelatedPassageInventory.byteLimit
        for file in files.keys.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            guard let name = path(file, under: root), let bytes = files[file] else {
                count.unavailable += 1
                omitted.insert(file)
                continue
            }
            observed.insert(name.lowercased())
            guard documents.count < window.capacity, bytes.count <= budget,
                let document = RelatedPassageInventory.snapshot(file, bytes: bytes)
            else {
                count.unavailable += 1
                omitted.insert(file)
                continue
            }
            budget -= bytes.count
            documents.append(document)
        }
        count.checked = documents.count
        let inventory = RelatedPassageInventory(
            documents: documents, coverage: count, skipped: [], entries: observed,
            enumeratedFolders: folders, includesDiagrams: entries != nil)
        return try KnowledgeIndex.build(root: root, inventory: inventory, window: window, prior: previous)
    }
}

extension KnowledgeIndex {
    /// An empty section can be intentional. Surface it only when another page
    /// actually depended on that same section while it still had content.
    fileprivate func emptiedReferences(since prior: Self, reported: [Issue]) throws -> [Issue] {
        let changes = edits(since: prior)
        guard !changes.isEmpty else { return [] }
        let readers = affected(by: changes)
        let directory = PassageLibrary.Directory(library)
        let previous = PassageLibrary.Directory(prior.library)
        var seen = Set<String>()
        var review = Review(root: root, coverage: coverage)
        for file in library.documents where readers.contains(file.file.path) {
            try Task.checkCancellation()
            guard let page = library.pages[file.file], let old = prior.library.pages[file.file],
                !page.partial, !old.partial, !TeamQuestions.isRecord(page, root: root)
            else { continue }
            for link in page.links where !link.target.isEmpty {
                try Task.checkCancellation()
                let targets = directory.targets(link, from: page)
                guard targets.count == 1, let url = targets.first, changes.contains(url.path),
                    url != page.url, !ReaderMedia.isMermaidFile(url),
                    previous.targets(link, from: old) == targets,
                    old.links.contains(where: {
                        $0.target == link.target && $0.fragment == link.fragment && $0.wiki == link.wiki
                    }),
                    let target = library.pages[url], let former = prior.library.pages[url],
                    !target.partial, !former.partial,
                    let section = target.section(link.fragment), !section.hasBody,
                    former.section(link.fragment)?.hasBody == true,
                    let source = page.lines.first(where: { $0.number == link.line }),
                    seen.insert(url.path + "\0" + (link.fragment ?? "")).inserted
                else { continue }
                // When a single definition was the whole page, the unit
                // question already identifies what disappeared and where.
                if target.bytes.isEmpty, former.lines.count == 1,
                    prior.fixes.contains(where: { fix in
                        fix.evidence.url == url && former.lines.first?.text == fix.evidence.quote
                            && reported.contains {
                                $0.kind == .gap && $0.source.url == fix.source.url
                                    && $0.source.quote == fix.source.quote && $0.source.heading == fix.source.heading
                            }
                    })
                {
                    continue
                }
                let reader = page.excerpt(source)
                review.record(
                    .gap, section.heading?.quote ?? link.target,
                    section.heading ?? reader, section.heading == nil ? [] : [reader])
            }
        }
        return review.issues
    }
}

extension PassageLibrary.Page {
    fileprivate func section(_ fragment: String?) -> (heading: RelatedPassage?, hasBody: Bool, end: Int)? {
        guard let fragment, !fragment.isEmpty else {
            return (nil, !lines.isEmpty, lines.last.map { NSMaxRange($0.range) } ?? 0)
        }
        guard
            let heading = outline.headings.first(where: { $0.id == fragment })
                ?? outline.headings.first(where: { $0.title == fragment }),
            let span = outline.range(for: heading.id),
            let row = excerpt(at: span.location)
        else { return nil }
        let end =
            outline.headings.lazy.compactMap { following -> Int? in
                guard following.level <= heading.level, let next = outline.range(for: following.id),
                    next.location > span.location
                else { return nil }
                return next.location
            }.first ?? Int.max
        let last = lines.last { $0.range.location >= NSMaxRange(span) && $0.range.location < end }
        return (row, last != nil, last.map { NSMaxRange($0.range) } ?? NSMaxRange(span))
    }
}

extension KnowledgeIntegrity {
    /// An exact prior block can be shown as an option, never as the new
    /// authoritative value. Keep adjacent text, including line endings, intact.
    func restoration(for issue: KnowledgeIndex.Issue) -> (source: RelatedPassage, previous: RelatedPassage)? {
        guard issues.contains(where: { $0.fingerprint == issue.fingerprint }) else { return nil }
        if issue.kind == .changedCopy {
            let rows = [issue.source] + issue.related
            let changedRows = rows.filter { changed($0) }
            guard changedRows.count == 1, let current = changedRows.first, let original = previous(for: current),
                rows.contains(where: { $0.quote == original.quote })
            else { return nil }
            return (current, original)
        }
        guard issue.kind == .gap else { return nil }
        if let original = previous(for: issue.source),
            let separator = issue.source.quote.firstIndex(where: { ":：=".contains($0) }),
            original.quote.hasPrefix(issue.source.quote[...separator]),
            !KnowledgeRule.hasMissingValue(original.quote, header: nil)
        {
            return (issue.source, original)
        }

        if let page = index.library.pages[issue.source.url],
            let old = baseline.library.pages[issue.source.url], !page.partial, !old.partial,
            let id = page.outline.headingID(at: issue.source.range.location),
            let heading = page.outline.range(for: id), heading == issue.source.range,
            let current = page.section(id), !current.hasBody,
            let previous = old.section(id), previous.hasBody, previous.heading?.quote == issue.source.quote,
            let priorRange = old.outline.range(for: id),
            let priorText = old.passage(in: NSRange(priorRange.location..<previous.end))
        {
            return (issue.source, priorText)
        }

        // If a supporting page became empty, the finding points at its reader
        // because there is no longer any text to highlight on the page itself.
        // Never pick the first link when the highlighted row contains several.
        if let reader = index.library.pages[issue.source.url],
            let link = reader.links.first(where: { $0.line == issue.source.sourceLine && $0.target == issue.title }),
            reader.links.count(where: { $0.line == link.line }) == 1
        {
            let hits = PassageLibrary.Directory(index.library).targets(link, from: reader)
            guard hits.count == 1, let file = hits.first, let page = index.library.pages[file],
                page.bytes.isEmpty, let old = baseline.library.pages[file], !old.partial, !old.bytes.isEmpty,
                let current = page.passage(in: NSRange(0..<0)),
                let text = String(data: old.bytes, encoding: .utf8),
                let previous = old.passage(in: NSRange(0..<text.utf16.count))
            else { return nil }
            return (current, previous)
        }

        // Only offer the missing declaration if the entire change to its
        // supporting page was that deletion. A competing edit needs a person.
        for prior in baseline.fixes
        where prior.source.url == issue.source.url
            && prior.source.quote == issue.source.quote && prior.source.heading == issue.source.heading
        {
            let evidence = prior.evidence
            guard let page = index.library.pages[evidence.url], !page.partial,
                let text = String(data: evidence.bytes, encoding: .utf8)
            else { continue }
            let original = text as NSString
            let line = original.lineRange(for: evidence.range)
            guard original.replacingCharacters(in: line, with: "").utf8.elementsEqual(page.bytes),
                let old = baseline.library.pages[evidence.url],
                let previous = old.passage(in: line),
                let insertion = page.passage(in: NSRange(location: line.location, length: 0))
            else { continue }
            return (insertion, previous)
        }
        return nil
    }
}

extension PassageLibrary.Page {
    fileprivate func passage(in range: NSRange) -> RelatedPassage? {
        guard let text = String(data: bytes, encoding: .utf8), let span = Range(range, in: text) else { return nil }
        return RelatedPassage(
            url: url, bytes: bytes, range: range, quote: String(text[span]),
            heading: heading(at: range.location), metadata: metadata, reason: .linked, score: 0,
            sourceLine: lines.first { $0.range.location >= range.location }?.number)
    }
}
