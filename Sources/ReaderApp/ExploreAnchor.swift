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
        let paragraph = text.substring(with: line)
        let local = NSRange(location: selection.location - line.location, length: selection.length)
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
        // The citation parser can verify up to 1024 bytes in a single quote.
        guard excerpt.utf8.count <= 1024,
            let match = paragraph.range(of: excerpt, options: .literal, range: sentence)
        else { return selection }
        let range = NSRange(match, in: paragraph)
        return NSRange(location: line.location + range.location, length: range.length)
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
            root.pathComponents.starts(with: grant.pathComponents),
            let document = documentURL, document.pathComponents.starts(with: root.pathComponents),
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
        guard isReadingPassage, let readingSource, readingSource.utf8.count <= 512 * 1024 else { return false }
        if let writer {
            guard writer.draft.fileURL == document,
                writer.editor.string.utf8.count <= 512 * 1024
            else { return false }
        }
        return true
    }

    private var standaloneExploreDocument: Bool {
        #if APP_STORE
            return false
        #else
            return openedProjectRoot == nil && eligibleExploreDocument && availableOriginalURL != nil
        #endif
    }

    var canExploreSelection: Bool {
        window?.attachedSheet == nil && writer?.canPerformCommands != false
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
            guard writer.editor.selectedRanges.count == 1, !writer.editor.hasMarkedText(),
                let captured = PassagePosition.captureEditor(writer.editor)
            else { return nil }
            position = captured
            source = writer.editor.string
            surface = writer.editor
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
            guard window.makeFirstResponder(writer.editor) else { return false }
            anchor.position.restoreEditor(writer.editor)
            return true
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
        needsRanking: Bool = false
    ) -> Bool {
        guard documentURL == item.url, writer == nil, !comparison.isActive,
            let source = readingSource, source.utf8.elementsEqual(item.bytes),
            let span = Range(item.range, in: source), source[span].utf8.elementsEqual(item.quote.utf8)
        else { return false }
        if ReaderMedia.isMermaidFile(item.url) { try? reader.showRawMarkdown(source, at: item.url) }
        if let display = reader.assistantDisplayRange(forSourceRange: item.range)
            ?? reader.displayRange(forSourceRange: item.range)
        {
            reader.textView.setSelectedRange(display)
            reader.revealRange(display)
            window?.makeFirstResponder(reader.textView)
        } else {
            _ = reader.showAssistantHighlights([item.range], selected: 0, scroll: true)
        }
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
