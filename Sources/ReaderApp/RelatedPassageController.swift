import AppKit
import CryptoKit
import ReaderRendering

func passageString(_ key: String) -> String {
    localized(key, table: "RelatedPassages")
}

extension ReaderWindow {
    var canShowRelatedPassages: Bool { relatedPassages.root != nil }
    var canReviewImpact: Bool { canShowRelatedPassages && writer?.hasChanges == true }

    @objc func showRelatedPassages(_ sender: Any?) { relatedPassages.show() }

    @objc func reviewImpact(_ sender: Any?) {
        guard canReviewImpact else { return }
        relatedPassages.show(impact: true)
    }
}

/// One transient, local lookup. Nothing is indexed by opening a file or
/// changing the selection, and a draft is never used as Assistant input here.
@MainActor
final class RelatedPassageController: NSObject, NSPopoverDelegate {
    private weak var owner: ReaderWindow?
    private var worker: Task<Void, Never>?
    private var cache: RelatedPassageIndex?
    private var popover: NSPopover?
    private var revision = UUID()
    private struct ReturnPoint {
        let document: URL
        let selection: NSRange
        let viewport: CGPoint
        let digest: SHA256.Digest
    }
    private var positions = [ReturnPoint]()
    private(set) var list: RelatedPassageList?

    init(owner: ReaderWindow) { self.owner = owner }

    var root: URL? {
        guard let owner, owner.isReadingPassage, owner.window?.attachedSheet == nil,
            let grant = owner.openedProjectRoot, let root = owner.relatedDocumentRoot,
            root.pathComponents.starts(with: grant.pathComponents),
            let document = owner.documentURL, document.pathComponents.starts(with: root.pathComponents),
            ReaderView.isMarkdownFile(document), AssistantProjectSearch.canSuggest(in: root),
            let source = owner.readingSource, source.utf8.count <= 512 * 1024
        else { return nil }
        if let writer = owner.writer {
            guard writer.canPerformCommands, writer.draft.fileURL == document,
                writer.editor.string.utf16.count <= 512 * 1024
            else { return nil }
        }
        return root
    }

    func selectionAction() -> (title: String, perform: () -> Void)? {
        guard let root, let owner, owner.writer == nil, let selection = owner.reader.selectedPassageRange,
            owner.reader.sourceRange(for: selection) != nil
        else { return nil }
        let url = owner.documentURL
        return (
            passageString("related"),
            { [weak self] in
                guard let self, self.root == root, self.owner?.documentURL == url, self.owner?.writer == nil,
                    self.owner?.reader.selectedPassageRange == selection
                else { return }
                self.show()
            }
        )
    }

    func headingAction(id: String) -> (title: String, perform: () -> Void)? {
        guard let root, let owner else { return nil }
        let url = owner.documentURL
        return (
            passageString("related"),
            { [weak self] in
                guard let self, self.root == root, self.owner?.documentURL == url else { return }
                self.show(heading: id)
            }
        )
    }

    func restoreSelection() {
        cancel()
        guard let owner, let document = owner.documentURL, let source = owner.readingSource,
            let index = positions.lastIndex(where: { $0.document == document })
        else { return }
        let point = positions[index]
        positions.removeSubrange(index...)
        guard root != nil, point.digest == SHA256.hash(data: Data(source.utf8)),
            Range(point.selection, in: owner.reader.textView.string) != nil
        else { return }
        owner.reader.textView.setSelectedRange(point.selection)
        owner.reader.restoreScrollPosition(point.viewport)
        owner.window?.makeFirstResponder(owner.reader.textView)
    }

    func cancel() {
        revision = UUID()
        worker?.cancel()
        worker = nil
        list?.reload = nil
        list?.open = nil
        list?.include = nil
        let old = popover
        popover = nil
        old?.close()
        list = nil
        cache = nil
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover, popover === notification.object as? NSPopover else { return }
        let target = owner?.writer?.editor ?? owner?.reader.textView
        cancel()
        if let target { owner?.window?.makeFirstResponder(target) }
    }

    private struct Request: Sendable {
        let root: URL
        let document: URL
        let source: String
        let saved: String?
        let range: NSRange?
        let heading: String?
        let impact: Bool

        func search(previous: RelatedPassageIndex?) throws -> (RelatedPassageIndex, RelatedPassage?) {
            try Task.checkCancellation()
            let baseline = saved ?? source
            let bytes = try ReaderFileData.read(document, maximumBytes: 512 * 1024, requireSingleLink: true)
            guard let original = String(data: bytes, encoding: .utf8),
                (saved == nil ? original : MarkdownDraft.normalized(original)).utf8.elementsEqual(baseline.utf8)
            else {
                throw CocoaError(.fileReadUnknown)
            }
            // A stale heading must never fall back to an unrelated text selection.
            let selected: NSRange?
            if let heading {
                guard let headingRange = ReaderDraftOutline(source: source).range(for: heading) else {
                    throw CocoaError(.fileReadUnknown)
                }
                selected = headingRange
            } else {
                selected = range
            }
            let span = selected.flatMap { Range($0, in: source) }
            if selected != nil && span == nil { throw CocoaError(.fileReadUnknown) }
            if impact {
                let change = RelatedPassageIndex.impact(before: baseline, current: source)
                return (
                    try RelatedPassageIndex.scan(
                        root: root, document: document, source: source,
                        focus: change.focus, focusRange: change.anchor, previous: previous), nil
                )
            }
            let subject = span.map { String(source[$0]) } ?? ""
            let result = try RelatedPassageIndex.scan(
                root: root, document: document, source: source,
                focus: subject, focusRange: selected, previous: previous)
            guard saved == nil, let selected, let span, !span.isEmpty else { return (result, nil) }
            return (
                result,
                RelatedPassage(
                    url: document, bytes: bytes, range: selected,
                    quote: String(source[span]), heading: nil, metadata: "", reason: .selection, score: 0)
            )
        }
    }

    private var canAttach: Bool {
        guard let owner, owner.writer == nil, owner.canAsk, owner.allowsProjectSuggestions else { return false }
        return owner.activeAssistant?.canReplaceDraft != false
    }

    func show(heading: String? = nil, impact: Bool = false) {
        guard let owner, let root, let document = owner.documentURL, let original = owner.readingSource else { return }
        let writer = owner.writer
        let text = writer?.editor ?? owner.reader.textView
        guard text.window != nil else { return }
        let selection = text.selectedRange()
        var range: NSRange?
        if !impact && heading == nil && selection.length > 0 {
            if writer != nil {
                range = selection
            } else {
                range = owner.reader.selectedPassageRange.flatMap { owner.reader.sourceRange(for: $0) }
                guard range != nil else { return }
            }
        }
        let request = Request(
            root: root, document: document, source: writer?.editor.string ?? original,
            saved: writer?.draft.text, range: range, heading: heading, impact: impact)
        cancel()
        let content = RelatedPassageList()
        let panel = NSPopover()
        list = content
        popover = panel
        content.configure(root: root, impact: impact, canAttach: canAttach, document: document)
        content.reload = { [weak self] in self?.load(request) }
        content.open = { [weak self] passage in self?.validate(request, chosen: [passage], attach: false) }
        content.include = { [weak self] passages in self?.validate(request, chosen: passages, attach: true) }
        panel.delegate = self
        panel.behavior = .transient
        panel.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.contentViewController = content
        panel.contentSize = NSSize(width: 456, height: 510)
        let visible = text.visibleRect
        let fallback = NSRect(x: visible.midX, y: visible.midY, width: 1, height: 1)
        let anchor = writer == nil && !impact && heading == nil ? owner.reader.selectionAnchorRect(for: selection) : nil
        panel.show(relativeTo: anchor ?? fallback, of: text, preferredEdge: .minY)
        load(request)
    }

    private func valid(_ request: Request) -> Bool {
        guard root == request.root, let owner, owner.documentURL == request.document,
            (owner.writer == nil) == (request.saved == nil),
            let active = owner.writer?.editor.string ?? owner.readingSource
        else { return false }
        guard active.utf8.elementsEqual(request.source.utf8) else { return false }
        guard let range = request.range else { return true }
        if let writer = owner.writer { return writer.editor.selectedRange() == range }
        return owner.reader.selectedPassageRange.flatMap { owner.reader.sourceRange(for: $0) } == range
    }

    private func run(_ request: Request, completion: @escaping (RelatedPassageIndex, RelatedPassage?) -> Void) {
        worker?.cancel()
        let generation = UUID()
        revision = generation
        let previous = cache
        worker = Task { [weak self] in
            let scan = Task.detached(priority: .userInitiated) { try request.search(previous: previous) }
            let result = await withTaskCancellationHandler(
                operation: { await scan.result }, onCancel: { scan.cancel() })
            guard let self, !Task.isCancelled, self.revision == generation else { return }
            guard valid(request) else {
                cancel()
                return
            }
            // The chosen action may dismiss the panel. Its synchronous safety
            // reads must not inherit cancellation from the completed search.
            worker = nil
            switch result {
            case .success(let (index, selection)):
                cache = index
                completion(index, selection)
            case .failure: list?.fail(relatedString("failed"))
            }
        }
    }

    private func load(_ request: Request) {
        list?.wait()
        run(request) { [weak self] index, selection in
            self?.list?.display(index, selection: selection)
        }
    }

    /// Recheck inventory and paths before acting. A new ignore rule, an
    /// ambiguous target or changed bytes invalidate the displayed choice.
    private func validate(_ request: Request, chosen: [RelatedPassage], attach: Bool) {
        guard !chosen.isEmpty else { return }
        list?.wait()
        run(request) { [weak self] index, selection in
            guard let self, let owner = self.owner else { return }
            let fresh = index.matches + [selection].compactMap { $0 }
            guard
                chosen.allSatisfy({ old in
                    fresh.contains {
                        $0.url == old.url && $0.bytes == old.bytes && $0.range == old.range && $0.reason == old.reason
                    }
                })
            else {
                self.list?.fail(passageString("changed"))
                return
            }
            if attach {
                guard self.canAttach else {
                    self.list?.fail(relatedString("changed"))
                    return
                }
                let excerpts = chosen.map { AssistantPassage(url: $0.url, bytes: $0.bytes, range: $0.range) }
                self.cancel()
                owner.openAssistant(automatic: false)
                guard owner.activeAssistant?.includePassages(excerpts) == true else {
                    if let window = owner.window, window.attachedSheet == nil {
                        let alert = NSAlert()
                        alert.messageText = relatedString("changed")
                        alert.beginSheetModal(for: window)
                    }
                    return
                }
            } else if let passage = chosen.first {
                self.open(passage)
            }
        }
    }

    func open(_ item: RelatedPassage) {
        guard let owner, let root, item.url.pathComponents.starts(with: root.pathComponents),
            let document = owner.documentURL, let source = owner.readingSource, item.current
        else {
            list?.fail(passageString("changed"))
            return
        }
        cancel()
        let target: ReaderWindow
        if owner.writer != nil {
            guard let sibling = owner.onOpenSourceTab?(item.url) else { return }
            target = sibling
        } else {
            if item.url != document {
                let point = ReturnPoint(
                    document: document, selection: owner.reader.textView.selectedRange(),
                    viewport: owner.reader.contentView.bounds.origin, digest: SHA256.hash(data: Data(source.utf8)))
                owner.navigate(to: item.url)
                guard owner.documentURL == item.url else { return }
                if positions.count >= 32 { positions.removeFirst() }
                positions.append(point)
            }
            target = owner
        }
        guard let loaded = target.readingSource, MarkdownDraft.matches(item.bytes, source: loaded),
            let span = Range(item.range, in: loaded), loaded[span].utf8.elementsEqual(item.quote.utf8)
        else { return }
        if ReaderMedia.isMermaidFile(item.url) { try? target.reader.showRawMarkdown(loaded, at: item.url) }
        guard
            let display = target.reader.assistantDisplayRange(forSourceRange: item.range)
                ?? target.reader.displayRange(forSourceRange: item.range)
        else { return }
        target.reader.textView.setSelectedRange(display)
        target.reader.revealRange(display)
        target.window?.makeFirstResponder(target.reader.textView)
    }
}
