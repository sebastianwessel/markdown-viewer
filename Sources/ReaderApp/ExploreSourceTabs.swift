import AppKit

extension ReaderWindow {
    func updateExploreTabAppearance() {
        guard let tab = window?.tab else { return }
        // AppKit still owns truncation, selection, hover, drag and close. Clearing
        // the override restores the live document title, including future renames.
        let label = reviewContentTitle ?? (relatedPassages.isExploring ? passageString("related") : nil)
        guard let label else {
            if tab.attributedTitle != nil { tab.attributedTitle = nil }
            return
        }
        let name = documentURL?.lastPathComponent ?? treeRoot?.lastPathComponent ?? window?.title
        let title = label + (name.map { " · ⁨" + $0 + "⁩" } ?? "")
        if tab.attributedTitle?.string != title { tab.attributedTitle = NSAttributedString(string: title) }
    }

    /// Keep a visit inside the originating native tab group. A window in another
    /// group can have an independent grant, review, draft or investigation.
    func exploreSourceTab(for item: RelatedPassage) -> ReaderWindow? {
        guard let root = exploreRoot, item.url.isFileURL,
            item.url.standardizedFileURL.pathComponents.starts(with: root.pathComponents),
            item.range.location >= 0, item.range.length > 0,
            item.range.location <= item.bytes.count - item.range.length,
            item.current
        else { return nil }
        guard let sibling = openExploreFile(item.url, matching: item), sibling.displays(item) else { return nil }
        return sibling
    }

    func openExploreFile(_ url: URL, matching item: RelatedPassage? = nil) -> ReaderWindow? {
        guard let root = exploreRoot,
            url.standardizedFileURL.pathComponents.starts(with: root.pathComponents)
        else { return nil }
        relatedPassages.suspendSourcePopover()
        let target = openReadingTab(for: url) { candidate in
            item.map(candidate.displays) != false
        }
        if target == nil { relatedPassages.resumeSourcePopover() }
        return target
    }

    /// Explore and Assistant both validate a citation before requesting a tab.
    /// Check the displayed revision before switching to an existing reader.
    func openReadingTab(for url: URL, matching matches: (ReaderWindow) -> Bool) -> ReaderWindow? {
        if let candidate = reusableSourceTab(for: url, matching: { $0.isReadingPassage && matches($0) }) {
            return candidate
        }
        guard let sibling = onOpenSourceTab?(url), sibling !== self else { return nil }
        updateExploreTabAppearance()
        return sibling
    }

    func reusableSourceTab(for url: URL, matching matches: (ReaderWindow) -> Bool) -> ReaderWindow? {
        guard let host = window else { return nil }
        for tab in host.tabGroup?.windows ?? [] where tab !== host {
            guard let candidate = tab.windowController as? ReaderWindow,
                candidate.documentURL == url, candidate.treeRoot == treeRoot,
                candidate.openedProjectRoot == openedProjectRoot, candidate.projectIdentity == projectIdentity,
                openedProjectRoot == nil || projectAccessCurrent,
                candidate.reviewContent == nil, candidate.writer == nil,
                candidate.activeAssistant == nil, candidate.activeCommentIntent == nil,
                !candidate.relatedPassages.isExploring, !candidate.relatedPassages.hasWorkspace,
                candidate.relatedPassages.list == nil,
                candidate.canVisitPassage(from: self), matches(candidate)
            else { continue }
            host.tabGroup?.selectedWindow = tab
            tab.makeKeyAndOrderFront(nil)
            return candidate
        }
        return nil
    }

    private func displays(_ item: RelatedPassage) -> Bool {
        guard documentURL == item.url, let readingSource, MarkdownDraft.matches(item.bytes, source: readingSource),
            let span = Range(item.range, in: readingSource)
        else { return false }
        return readingSource[span].utf8.elementsEqual(item.quote.utf8)
    }
}

extension RelatedPassageList {
    /// The chat cites a subrange in the original file. Never search for quoted
    /// words elsewhere, or widen the visit to the entire checked excerpt.
    func exploreCitation(at url: URL, range: NSRange) -> RelatedPassage? {
        guard range.location >= 0, range.location != NSNotFound, range.length > 0 else { return nil }
        for index in selected.sorted() where rows.indices.contains(index) {
            let item = rows[index]
            guard item.url == url, item.reason != .selection, item.reason != .ambiguous,
                range.location >= item.range.location, range.length <= item.range.length
            else { continue }
            let offset = range.location - item.range.location
            // The common open path checks the file revision and shows the
            // stale-source notice. A stale citation must not fall back to preview.
            guard offset <= item.range.length - range.length,
                let span = Range(NSRange(location: offset, length: range.length), in: item.quote)
            else { continue }
            return RelatedPassage(
                url: item.url, bytes: item.bytes, range: range, quote: String(item.quote[span]),
                heading: item.heading, metadata: item.metadata, reason: item.reason, score: item.score,
                evidence: item.evidence)
        }
        return nil
    }
}
