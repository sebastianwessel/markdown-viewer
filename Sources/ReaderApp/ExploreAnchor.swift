import AppKit
import NaturalLanguage
import ReaderRendering

/// A pinned question belongs to exact Markdown bytes and a source range. Neither
/// focus changes nor another selection can move it to the other comparison pane.
struct ExploreAnchor: Sendable {
    let document: URL
    // A standalone pin has no search root. Its document's parent is never a grant.
    let root: URL?
    let source: String
    let range: NSRange
    let contextRange: NSRange
    // A rendered range can span hidden Markdown, including a link destination.
    let requiresSourcePreview: Bool

    var highlight: String? {
        guard range != contextRange, let focus = Range(range, in: source) else { return nil }
        return source[focus].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A short prose selection can omit the subject or the condition. Keep
    /// the original source coordinates for navigation and give discovery and
    /// chat the same complete sentence. Never cross a Markdown line or expose
    /// a link destination, HTML, table cells or a neighbouring sentence.
    static func context(for selection: NSRange, in source: String) -> NSRange {
        guard selection.length > 0, Range(selection, in: source) != nil else { return selection }
        let text = source as NSString
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(selection) <= NSMaxRange(line) else { return selection }
        // A task marker is structure. Only consider plain prose after
        // it, retaining the usual exclusions for links and table cells.
        var paragraph = text.substring(with: line)
        var offset = line.location
        if let marker = paragraph.prefixMatch(of: #/\h*(?:[-+*]|[0-9]+[.)])\h+\[[ xX]\]\h+/#) {
            offset += marker.0.utf16.count
            guard selection.location >= offset else { return selection }
            paragraph = String(paragraph[marker.range.upperBound...])
        }
        let local = NSRange(location: selection.location - offset, length: selection.length)
        guard !paragraph.contains(where: { "<>[]|".contains($0) }),
            !paragraph.drop(while: \.isWhitespace).hasPrefix("#"),
            let focus = Range(local, in: paragraph),
            let start = paragraph[focus].firstIndex(where: { !$0.isWhitespace }),
            let last = paragraph[focus].lastIndex(where: { !$0.isWhitespace })
        else { return selection }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        let sentence = tokenizer.tokenRange(at: start)
        guard sentence.contains(start), sentence.contains(last) else { return selection }
        let excerpt = paragraph[sentence].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = paragraph.range(of: excerpt, options: .literal, range: sentence) else { return selection }
        let range = NSRange(match, in: paragraph)
        return NSRange(location: offset + range.location, length: range.length)
    }

    fileprivate let position: PassagePosition
    fileprivate let draft: MarkdownDraft?
    fileprivate let revision: Revision?

    struct Revision: Sendable {
        let id: UUID
        let previous: Bool
        let path: String
        let commit: String?
        let head: String?

        init(id: UUID, snapshot: GitSnapshot, previous: Bool) {
            self.id = id
            self.previous = previous
            path = previous ? snapshot.change.oldPath ?? snapshot.change.path : snapshot.change.path
            commit = previous ? snapshot.baseCommit : snapshot.currentCommit
            head = snapshot.currentCommit
        }

        func matches(_ snapshot: GitSnapshot) -> Bool {
            let other = Self(id: id, snapshot: snapshot, previous: previous)
            return other.commit == commit && other.head == head && other.path == path
        }
    }

    var saved: String? { draft?.text }
    var isDraft: Bool { draft != nil }
    var comparisonID: UUID? { revision?.id }
    var isComparison: Bool { revision != nil }
    var canIncludeFolder: Bool {
        root == nil && !isDraft && !isComparison
            && AssistantProjectSearch.canSuggest(in: document.deletingLastPathComponent())
    }

    /// Only the saved, unchanged document can carry a standalone selection
    /// into a new tab. Keep the original Markdown preview requirement.
    @MainActor func restoringSelection(in target: ReaderWindow) -> ExploreAnchor? {
        guard canIncludeFolder, let root = target.exploreRoot, target.documentURL == document,
            target.readingSource?.utf8.elementsEqual(source.utf8) == true
        else { return nil }
        let pin = ExploreAnchor(
            document: document, root: root, source: source, range: range,
            contextRange: Self.context(for: range, in: source), requiresSourcePreview: requiresSourcePreview,
            position: position, draft: nil, revision: nil)
        return target.restoreExploreAnchor(pin) ? pin : nil
    }

    var previous: Bool { revision?.previous == true }
    var historical: Bool { previous || revision?.head != nil }
    var label: String {
        guard let revision else { return isDraft ? localized("Edit") : guidanceString("Read") }
        let side = localized(previous ? "changes.before" : "changes.current")
        return side + (revision.commit.map { " · " + $0.prefix(8) } ?? "")
    }
}

extension ReaderWindow {
    var exploreRoot: URL? {
        guard window?.attachedSheet == nil, writer?.canPerformCommands != false else { return nil }
        return exploreDocumentRoot
    }

    private var exploreDocumentRoot: URL? {
        guard eligibleExploreDocument, let grant = openedProjectRoot, let root = relatedDocumentRoot,
            root.isWithin(grant),
            let document = documentURL, document.isWithin(root),
            AssistantProjectSearch.canSuggest(in: root)
        else { return nil }
        return root
    }

    private var eligibleExploreDocument: Bool {
        guard !comparison.isLoading, let document = documentURL, ReaderView.isMarkdownFile(document) else {
            return false
        }
        if comparison.isActive {
            // Folder inventory requires a readable working file. In particular,
            // an old blob on the deleted side alone cannot grant file access.
            return comparison.summaryInput != nil && availableOriginalURL == document
        }
        if let writer {
            guard let saved = writer.draft.savedBytes else { return false }
            return writer.draft.fileURL == document && saved.count <= 512 * 1024
                && writer.editor.string.utf8.count <= 512 * 1024
        }
        guard isReadingPassage, let readingSource, readingSource.utf8.count <= 512 * 1024 else { return false }
        return true
    }

    private var standaloneExploreDocument: Bool {
        return openedProjectRoot == nil && eligibleExploreDocument && availableOriginalURL != nil
    }

    var canExploreSelection: Bool {
        window?.attachedSheet == nil && writer?.canPerformCommands != false && writer?.isViewingBaseline != true
            && (standaloneExploreDocument || exploreDocumentRoot != nil)
    }

    func captureExploreAnchor() -> ExploreAnchor? {
        guard let document = documentURL, canExploreSelection else { return nil }
        let root = exploreRoot
        let position: PassagePosition
        let source: String
        let surface: NSTextView
        var revision: ExploreAnchor.Revision?
        if let writer {
            // Read and Compare render projections of the same private buffer.
            // Resolve the visible range before looking at the editor bytes.
            surface = writer.visibleText
            guard surface.selectedRanges.count == 1, !surface.hasMarkedText(),
                let captured = writer.capturePosition()
            else { return nil }
            position = captured
            source = writer.editor.string
        } else if let input = comparison.summaryInput {
            let panes = comparison.reviewContexts
            let last = (window as? ReaderHostWindow)?.lastFocusedReader
            guard
                let pane = panes.first(where: { $0.reader.textView === window?.firstResponder })
                    ?? panes.first(where: { $0.reader === last }) ?? (panes.count == 1 ? panes.first : nil),
                pane.selection != nil
            else { return nil }
            let previous = pane.side == "previous"
            guard let bytes = previous ? input.snapshot.old : input.snapshot.new,
                bytes.count <= 512 * 1024, let text = String(data: bytes, encoding: .utf8)
            else { return nil }
            source = text
            position = .capture(pane.reader)
            surface = pane.reader.textView
            revision = .init(id: input.id, snapshot: input.snapshot, previous: previous)
        } else {
            guard let readingSource, reader.selectedPassageRange != nil else { return nil }
            position = .capture(reader)
            source = readingSource
            surface = reader.textView
        }
        guard let range = position.selection, range.length > 0, let span = Range(range, in: source),
            source[span].contains(where: { !$0.isWhitespace }),
            let visible = Range(surface.selectedRange(), in: surface.string)
        else { return nil }
        return ExploreAnchor(
            document: document, root: root, source: source, range: range,
            contextRange: root == nil ? range : ExploreAnchor.context(for: range, in: source),
            requiresSourcePreview: !surface.string[visible].utf8.elementsEqual(source[span].utf8),
            position: position, draft: writer?.draft,
            revision: revision)
    }

    /// Dock focus and text selection are deliberately irrelevant here. Recheck
    /// the editor buffer as well as the saved baseline, even after undo or Save As.
    func exploreAnchorIsCurrent(_ anchor: ExploreAnchor) -> Bool {
        guard documentURL == anchor.document,
            anchor.root == nil ? standaloneExploreDocument : exploreDocumentRoot == anchor.root
        else { return false }
        if let revision = anchor.revision, let input = comparison.summaryInput {
            return revision.matches(input.snapshot)
                && MarkdownDraft.matches(
                    anchor.previous ? input.snapshot.old : input.snapshot.new, source: anchor.source)
        }
        guard !anchor.historical else { return false }
        if let writer {
            if let draft = anchor.draft {
                return draft.savedBytes == writer.draft.savedBytes
                    && writer.editor.string.utf8.elementsEqual(anchor.source.utf8)
            }
            return writer.editor.string.utf8.elementsEqual(writer.draft.text.utf8)
                && MarkdownDraft.matches(writer.draft.savedBytes, source: anchor.source)
        }
        guard let readingSource else { return false }
        if let draft = anchor.draft {
            return draft.text.utf8.elementsEqual(anchor.source.utf8)
                && MarkdownDraft.matches(draft.savedBytes, source: readingSource)
        }
        return readingSource.utf8.elementsEqual(anchor.source.utf8)
    }

    @discardableResult
    func restoreExploreAnchor(_ anchor: ExploreAnchor) -> Bool {
        guard canExploreSelection, exploreAnchorIsCurrent(anchor), let window else { return false }
        if anchor.isComparison, let id = comparison.summaryInput?.id {
            return comparison.restoreExplorePassage(id, position: anchor.position, earlier: anchor.previous)
        }
        if comparison.isActive {
            toggleChanges(nil)
            guard !comparison.isActive, exploreAnchorIsCurrent(anchor) else { return false }
        }
        if writer == nil, let draft = anchor.draft {
            // Opening a writer is asynchronous. Let the usual editor handoff
            // recheck the file again before restoring either selection or scroll.
            guard let readingSource, canBeginEditing(anchor.document) else { return false }
            let position = anchor.position.map { draft.sourceSelection($0, in: readingSource) }
            guard position.selection != nil else { return false }
            pendingEditorPosition = (anchor.document, readingSource, position)
            onEditMarkdown?(anchor.document, position.selection, readingSource)
            return true
        }
        if writer != nil, !anchor.isDraft {
            editMarkdown(nil)
            guard exploreAnchorIsCurrent(anchor) else { return false }
        }
        if let writer, anchor.isDraft {
            guard window.makeFirstResponder(writer.visibleText) else { return false }
            writer.restorePosition(anchor.position)
            if writer.capturePosition()?.selection == anchor.range { return true }
            // Hidden markup or a removed comparison line cannot identify
            // the original selection exactly. Restore it in source instead.
            writer.showEditor()
            guard writer.mode == .edit, exploreAnchorIsCurrent(anchor), window.makeFirstResponder(writer.editor)
            else { return false }
            anchor.position.restoreEditor(writer.editor)
            return writer.editor.selectedRange() == anchor.range
        }
        guard writer == nil, !anchor.isDraft, reader.assistantDisplayRange(forSourceRange: anchor.range) != nil,
            window.makeFirstResponder(reader.textView)
        else { return false }
        anchor.position.restore(in: reader)
        return true
    }
}

extension ReaderWindow {
    /// A chosen folder result is already anchored in source coordinates.
    /// Rendering can collapse markup or display the same phrase more than once.
    func showKnowledgeSource(
        _ item: RelatedPassage, explore: Bool, related: [RelatedPassage], retained: Bool = false,
        needsRanking: Bool = false, exactMatch: Bool = false
    ) -> Bool {
        guard documentURL == item.url, writer == nil, !comparison.isActive,
            let source = readingSource, source.utf8.elementsEqual(item.bytes),
            let span = Range(item.range, in: source), source[span].utf8.elementsEqual(item.quote.utf8)
        else { return false }
        let rendered =
            reader.assistantDisplayRange(forSourceRange: item.range)
            ?? reader.displayRange(forSourceRange: item.range)
        let display: NSRange
        if !ReaderMedia.isMermaidFile(item.url), let rendered,
            !exactMatch
                || (reader.textView.string as NSString).substring(with: rendered).utf8.elementsEqual(item.quote.utf8)
        {
            display = rendered
        } else {
            // Link destinations, front matter and Markdown syntax can have
            // no visible glyphs. Reveal the exact saved hit without editing.
            do { try reader.showRawMarkdown(source, at: item.url) } catch { return false }
            guard reader.textView.string.utf8.elementsEqual(source.utf8) else { return false }
            display = item.range
        }
        reader.textView.setSelectedRange(display)
        reader.revealRange(display)
        window?.makeFirstResponder(reader.textView)
        if explore {
            guard let root = exploreRoot, !relatedPassages.hasWorkspace else { return false }
            var position = PassagePosition.capture(reader)
            position.selection = item.range
            let pin = ExploreAnchor(
                document: item.url, root: root, source: source, range: item.range,
                contextRange: item.range, requiresSourcePreview: false, position: position, draft: nil, revision: nil)
            relatedPassages.startReview(pin, evidence: related, retained: retained, needsRanking: needsRanking)
        }
        return true
    }
}
