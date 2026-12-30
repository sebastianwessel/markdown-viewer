import Foundation
import ReaderRendering

/// A local suggestion binds both immutable passages. A filename, a matching
/// number or a model's proposed wording cannot on its own establish a unit.
struct KnowledgeFix: Sendable {
    let source: RelatedPassage
    let evidence: RelatedPassage
    let replacement: String

    func matches(_ other: KnowledgeFix) -> Bool {
        source.sameSource(as: other.source) && evidence.sameSource(as: other.evidence)
            && source.quote.utf8.elementsEqual(other.source.quote.utf8)
            && evidence.quote.utf8.elementsEqual(other.evidence.quote.utf8)
            && replacement.utf8.elementsEqual(other.replacement.utf8)
    }

    /// Explore already read and validated the pinned origin. Its inventory
    /// excludes that file so the same document never ranks as its own match.
    /// Use the overlay only for a saved, explicitly selected instruction.
    static func selected(
        in library: PassageLibrary, directory: PassageLibrary.Directory? = nil, anchor: ExploreAnchor,
        passages: [RelatedPassage]
    ) throws -> KnowledgeFix? {
        guard !anchor.previous, !anchor.isDraft, anchor.root == library.root, anchor.range.length > 0,
            let page = library.pages[anchor.document], page.bytes.elementsEqual(anchor.source.utf8),
            AssistantClarity.Durations.mayContainInstruction(anchor.source)
        else { return nil }
        let matches = try find(in: library, directory: directory, origin: page).filter { fix in
            NSIntersectionRange(fix.source.range, anchor.range).length > 0
                && passages.contains { passage in
                    passage.reason != .ambiguous && passage.url == fix.evidence.url
                        && passage.bytes == fix.evidence.bytes
                        && NSIntersectionRange(passage.range, fix.evidence.range) == fix.evidence.range
                }
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func find(
        in library: PassageLibrary, directory: PassageLibrary.Directory? = nil, origin: PassageLibrary.Page?,
        missingUnit: ((RelatedPassage) -> Void)? = nil
    ) throws -> [KnowledgeFix] {
        let directory = directory ?? PassageLibrary.Directory(library)
        let admitted = Dictionary(uniqueKeysWithValues: library.documents.map { ($0.file, $0.data) })
        var parsed = [URL: AssistantClarity.Durations]()
        func durations(_ page: PassageLibrary.Page) -> AssistantClarity.Durations {
            if let result = parsed[page.url] { return result }
            let result = AssistantClarity.Durations(page)
            parsed[page.url] = result
            return result
        }
        var fixes = [KnowledgeFix]()
        let pages =
            origin.map { [$0] }
            ?? library.documents.compactMap { document in
                guard let page = library.pages[document.file], page.bytes == document.data,
                    AssistantClarity.Durations.mayContainInstruction(document.text)
                else { return nil }
                return page
            }
        for page in pages {
            try Task.checkCancellation()
            guard !page.isRetired, !LegacyDiscussion.isRecord(page.url, bytes: page.bytes),
                !page.links.isEmpty || missingUnit != nil,
                !page.partial, !ReaderMedia.isMermaidFile(page.url)
            else { continue }
            let source = durations(page)
            guard source.needsUnit else { continue }
            var linked = [URL: Set<String>]()
            var unchecked = false
            for link in page.links where !link.target.isEmpty {
                let targets = directory.targets(link, from: page)
                // A missing or unreadable local instruction may contain a
                // competing definition. Never infer agreement from omission.
                let markdown = ReaderView.isMarkdownFile(URL(fileURLWithPath: link.target, isDirectory: false))
                if targets.count > 1 || (link.wiki && library.coverage.partial)
                    || (targets.isEmpty && (link.wiki || markdown))
                {
                    unchecked = true
                    break
                }
                guard let target = targets.first, target != page.url, !ReaderMedia.isMermaidFile(target) else {
                    continue
                }
                guard let reference = library.pages[target] else {
                    unchecked = true
                    break
                }
                if reference.isRetired || LegacyDiscussion.isRecord(target, bytes: reference.bytes) { continue }
                // A known different scope is irrelevant. An unreadable one
                // might contain a competing definition for the same audience.
                guard let scope = page.ruleScope, let other = reference.ruleScope else {
                    unchecked = true
                    break
                }
                guard scope == other else { continue }
                linked[target, default: []].insert(link.fragment ?? "")
            }
            guard !unchecked else { continue }
            let references = linked.keys.compactMap { url -> AssistantClarity.Durations? in
                guard let page = library.pages[url], !page.partial, admitted[url] == page.bytes
                else { return nil }
                return durations(page)
            }
            guard references.count == linked.count else { continue }
            if let missingUnit {
                for passage in source.unqualified(in: references) { missingUnit(passage) }
            }
            guard !references.isEmpty else { continue }
            for fix in source.fixes(using: references) {
                guard let anchors = linked[fix.evidence.url], let target = library.pages[fix.evidence.url] else {
                    continue
                }
                if !anchors.contains("") {
                    guard let heading = target.outline.headingID(at: fix.evidence.range.location),
                        anchors.contains(heading) || anchors.contains(fix.evidence.heading ?? "")
                    else { continue }
                }
                fixes.append(fix)
            }
        }
        try Task.checkCancellation()
        return fixes
    }
}
