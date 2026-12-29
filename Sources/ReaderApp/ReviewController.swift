import AppKit
import ReaderRendering

func reviewString(_ key: String) -> String {
    localized(key, table: "Review")
}

private struct ReviewConflict: LocalizedError {
    var errorDescription: String? { reviewString("This note changed elsewhere. Reopen it to see the latest version.") }
}

@MainActor
final class ReviewController: NSObject, NSMenuItemValidation {
    private let reader: ReaderView
    private weak var window: NSWindow?
    weak var sidebar: ReviewSidebar?
    var readingCopyAvailable = true
    var isHistoryPreview = false {
        didSet { if oldValue != isHistoryPreview { refresh(notes) } }
    }
    var isComparisonActive = false {
        didSet {
            sidebar?.isComparisonActive = isComparisonActive
            if oldValue != isComparisonActive {
                revisionGeneration = UUID()
                refresh(notes)
            }
        }
    }
    var comparisonContexts: [ReviewCaptureContext] = [] {
        didSet {
            revisionGeneration = UUID()
            for context in oldValue {
                let surface = context.reader
                NotificationCenter.default.removeObserver(
                    self, name: NSTextView.didChangeSelectionNotification, object: surface.textView)
                if !comparisonContexts.contains(where: { $0.reader === surface }) {
                    surface.setCommentMarkers([])
                    surface.onCommentMarker = nil
                    surface.dismissSelectionActions()
                    surface.selectionActions = nil
                }
            }
            for context in comparisonContexts { observe(context.reader) }
            if isComparisonActive { refresh(notes) }
        }
    }
    var isSidebarVisible: () -> Bool = { true }
    var showAnnotations: (() -> Void)?
    var askAboutSelection: ((ReaderView) -> (() -> Void)?)?
    var canRevealRevision: ((ReviewNote) -> Bool)?
    var revealRevision: ((ReviewNote) -> Void)?
    var onRevealPassage: ((ReaderView, NSRange) -> Void)?
    var onStateChange: (() -> Void)?
    var guidedIntent: ReviewIntent? {
        didSet {
            for context in contexts { context.reader.dismissSelectionActions() }
            if guidedIntent != nil, detachedSelection != nil {
                sidebar?.deselectNote()
            }
            sidebar?.guidedIntent = guidedIntent
            updateCommentAction()
        }
    }
    var isComposing: Bool { composer != nil }
    var isWaiting = false
    var confirmDeletion: (ReviewNote, NSWindow, @escaping () -> Void) -> Void = { note, parent, commit in
        CommentSheet.confirmDelete(note, on: parent, confirmed: commit)
    }

    var pendingSelectionComment: (() -> Void)? {
        let actions = contexts.compactMap { $0.reader.pendingSelectionComment }
        return actions.count == 1 ? actions.first : nil
    }

    /// Resolve the same passage as ⇧⌘M before Comments takes keyboard focus.
    var selectedPassageComment: (() -> Void)? {
        guard canEditNotes, let passage else { return nil }
        return validatedAction(for: passage) { $0.composePassage(in: $1) }
    }

    func canLeaveDocument() -> Bool { composer?.requestClose() ?? true }
    func dismissComposer() { composer?.dismiss() }
    var prepareReview: (() -> Void)?
    var hasReviewHistory = false
    var checkChanges: (() -> Void)?
    var reviewRoot: URL?
    var reportError: (Error, NSWindow?) -> Void = { ProblemReporter.shared.present($0, during: .notes, in: $1) }
    private var composer: CommentSheet?
    private(set) var notes: [ReviewNote] = []
    private var store: ReviewStore?
    private var documentGeneration = UUID()
    private var revisionGeneration = UUID()
    private var readingContext: ReviewCaptureContext?
    private var placements: [UUID: (reader: ReaderView, range: NSRange)] = [:]
    private var revealable = Set<UUID>()

    /// Keep keyboard reattachment, the Notes link button and guided capture
    /// consistent. A hidden revision is still reachable and must not be moved.
    private var detachedSelection: ReviewNote? {
        guard let note = sidebar?.selectedNote, !note.isDocument, !note.resolved,
            placements[note.id] == nil, !revealable.contains(note.id)
        else { return nil }
        return note
    }

    init(reader: ReaderView, window: NSWindow) {
        self.reader = reader
        self.window = window
    }

    func load() {
        sidebar?.selectNote = { [weak self] in self?.revealNote($0) }
        sidebar?.editSelected = { [weak self] in self?.editComment() }
        sidebar?.requestDeletion = { [weak self] note in self?.requestDeletion(of: note) }
        sidebar?.resolveSelected = { [weak self] in self?.toggleResolved() }
        sidebar?.attachSelected = { [weak self] in self?.reattach() }
        sidebar?.addDocumentComment = { [weak self] in self?.addDocumentComment() }
        observe(reader)
        let notifications = NotificationCenter.default
        notifications.addObserver(
            self, selector: #selector(updateCommentAction),
            name: NSWindow.willBeginSheetNotification, object: window)
        notifications.addObserver(
            self, selector: #selector(sheetDidEnd),
            name: NSWindow.didEndSheetNotification, object: window)
    }

    /// Only user-initiated navigation may alter a pane's presentation. The
    /// callback updates comparisonContexts synchronously before we jump.
    private func showRevisionIfNeeded(_ note: ReviewNote) {
        guard placements[note.id] == nil, revealable.contains(note.id), isComparisonActive,
            canRevealRevision?(note) == true
        else { return }
        revealRevision?(note)
    }

    func revealNote(_ note: ReviewNote) {
        guard canPresent, notes.contains(note), !note.isDocument else { return }
        let generation = documentGeneration
        showRevisionIfNeeded(note)
        guard generation == documentGeneration, let placement = placements[note.id] else { return }
        placement.reader.textView.setSelectedRange(placement.range)
        placement.reader.revealRange(placement.range)
        onRevealPassage?(placement.reader, placement.range)
    }

    private func observe(_ surface: ReaderView) {
        surface.onCommentMarker = { [weak self, weak surface] id in
            guard let self, let surface, canEditNotes, let placement = placements[id], placement.reader === surface,
                let note = notes.first(where: { $0.id == id }), !note.resolved
            else { return }
            sidebar?.selectSilently(id)
            onRevealPassage?(surface, placement.range)
            prompt(note, replacing: note, placement: placement)
        }
        surface.selectionActions = { [weak self, weak surface] in
            guard let self, let surface else { return nil }
            return actions(for: surface)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateCommentAction),
            name: NSTextView.didChangeSelectionNotification, object: surface.textView)
    }

    // Resolve the originating pane again at invocation. Menu tracking and a
    // popover can move focus while both Git revisions retain selected text.
    private func selection(in surface: ReaderView) -> ReviewCaptureContext? {
        guard canEditNotes, let context = contexts.first(where: { $0.reader === surface }),
            let range = context.selection,
            !isComparisonActive || surface.sourceRange(for: range) != nil
        else { return nil }
        return context
    }

    private func validatedAction(
        for context: ReviewCaptureContext, _ perform: @escaping (ReviewController, ReviewCaptureContext) -> Void
    ) -> () -> Void {
        let range = context.selection
        let generation = documentGeneration
        let revision = revisionGeneration
        return { [weak self, weak surface = context.reader] in
            guard let self, generation == documentGeneration, revision == revisionGeneration, let surface,
                let current = selection(in: surface), current.selection == range
            else { return }
            perform(self, current)
        }
    }

    private func actions(for surface: ReaderView) -> ReaderSelectionActions? {
        guard let context = selection(in: surface) else { return nil }
        let detached = isSidebarVisible() && detachedSelection != nil
        let ask = askAboutSelection?(surface).map { action in
            (assistantString("Ask Assistant"), validatedAction(for: context) { _, _ in action() })
        }
        return ReaderSelectionActions(
            commentTitle: reviewString("Comment"),
            autoCompose: guidedIntent != nil && !detached, askAssistant: ask,
            comment: validatedAction(for: context) { $0.composePassage(in: $1) })
    }

    /// Capture the displayed draft revision under its existing file's private
    /// note store. Unsaved text cannot become a GitHub line or a saved-file edit.
    func commentOnDraft(_ surface: ReaderView, file: URL, source: String) {
        guard store?.url == ReviewStore(pinnedDocument: file).url,
            let range = surface.selectedPassageRange, let raw = surface.sourceRange(for: range),
            let span = Range(raw, in: source), !span.isEmpty,
            let note = ReviewCaptureContext(reader: surface, raw: source).capture(),
            note.source?.range == raw
        else { return }
        prompt(note, replacing: nil, placement: (surface, range))
    }

    func openDocument(at url: URL) {
        dismissComposer()
        documentGeneration = UUID()
        let next = ReviewStore(pinnedDocument: url)
        if next.url != store?.url { resetSurfaces() }
        store = next
        readingContext =
            readingCopyAvailable ? reader.rawMarkdown.map { ReviewCaptureContext(reader: reader, raw: $0) } : nil
        reload()
    }

    /// Reuse only a placement the reader already established for this exact reading copy.
    /// This projection is for the draft, never persisted to the private note store.
    func notesForEditing(saved: Data, tracking ids: Set<UUID>) -> [ReviewNote] {
        // A reopened comment must follow edits made while it was resolved.
        // Leave older, already-resolved comments out of a new draft.
        let tracked = notes.filter { !$0.resolved || ids.contains($0.id) }
        guard !tracked.isEmpty, let source = reader.rawMarkdown, source.utf8.elementsEqual(saved) else {
            return tracked
        }
        let digest = PassageAnchor.fingerprint(source)
        return tracked.map { note in
            guard note.source?.commit == nil, note.source?.path == nil, note.source?.digest != digest,
                let placement = placements[note.id], placement.reader === reader,
                let range = reader.sourceRange(for: placement.range),
                reader.displayRange(forSourceRange: range) == placement.range
            else { return note }
            var projected = note
            projected.source = ReviewSource(digest: digest, range: range)
            return projected
        }
    }

    func reload() {
        do {
            refresh(try store?.load() ?? [])
        } catch {
            store = nil
            refresh([])
            reportError(error, window)
        }
    }

    /// Reconcile edits in sibling windows even when the Markdown did not change.
    /// Keep a live editor intact and let its optimistic conflict check run on save.
    func refreshSessionComments() -> Bool {
        guard !isComposing, let store else { return false }
        do {
            let current = try store.load()
            guard current != notes else { return false }
            refresh(current)
        } catch {
            self.store = nil
            refresh([])
        }
        return true
    }

    /// Another window can resolve, edit or remove a comment without changing
    /// the Markdown. Only the current private record can authorize sharing.
    func openComments(for document: URL) -> String? {
        guard let store, store.url == ReviewStore(pinnedDocument: document).url,
            let saved = try? store.load()
        else { return nil }
        let open = saved.filter { !$0.resolved && !$0.comment.isEmpty }
        guard !open.isEmpty else { return nil }
        return open.map { $0.anchor.quote + "\n" + $0.comment }.joined(separator: "\n\n")
    }

    func closeDocument() {
        dismissComposer()
        documentGeneration = UUID()
        resetSurfaces()
        refresh([])
    }

    // A Git comparison can finish loading after the next file opens. Retire
    // all actions and markers tied to the previous file's local note store.
    private func resetSurfaces() {
        store = nil
        readingContext = nil
        reader.dismissSelectionActions()
        reader.setCommentMarkers([])
        if !comparisonContexts.isEmpty { comparisonContexts = [] }
    }

    private var contexts: [ReviewCaptureContext] {
        if isHistoryPreview { return [] }
        if isComparisonActive { return comparisonContexts }
        return readingContext.map { [$0] } ?? []
    }

    private var canPresent: Bool {
        !isHistoryPreview && composer == nil && window?.attachedSheet == nil
            && ((window?.windowController as? ReaderWindow)?.workspaceDestination ?? .work) == .work
    }
    var canEditNotes: Bool { store != nil && !contexts.isEmpty && canPresent }

    private var focusedContext: ReviewCaptureContext? {
        contexts.first { $0.reader.textView === window?.firstResponder }
    }

    private var onlySelectedContext: ReviewCaptureContext? {
        let selected = contexts.filter { $0.reader.textView.selectedRanges.count > 1 || $0.selection != nil }
        return selected.count == 1 ? selected.first : nil
    }

    private var passage: ReviewCaptureContext? {
        // Both panes can retain a selection. Never pick an arbitrary revision.
        guard let context = focusedContext ?? onlySelectedContext,
            let selection = context.selection
        else { return nil }
        // Inline deletions and mixed selections do not map to the current source.
        if isComparisonActive && context.reader.sourceRange(for: selection) == nil { return nil }
        return context
    }

    var hasUnmappableSelection: Bool {
        guard isComparisonActive, let context = focusedContext, let selection = context.selection else { return false }
        return context.reader.sourceRange(for: selection) == nil
    }

    @objc private func updateCommentAction() {
        sidebar?.enableEditing(canEditNotes)
        let enabled = canEditNotes && passage != nil
        sidebar?.enableAttaching(enabled)
        onStateChange?()
    }

    @objc private func sheetDidEnd() {
        // AppKit can post didEndSheet while attachedSheet still points to the closing panel.
        DispatchQueue.main.async { [weak self] in self?.updateCommentAction() }
    }

    func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        appendCommands(to: menu)
    }

    func appendCommands(to menu: NSMenu) {
        func item(_ title: String, _ action: Selector, shortcut: String = "", visible: Bool = true) {
            let item = menu.addItem(withTitle: reviewString(title), action: action, keyEquivalent: shortcut)
            item.target = self
            item.isHidden = !visible
            if !shortcut.isEmpty { item.keyEquivalentModifierMask = [.command, .shift] }
        }
        item("Add Comment…", #selector(addComment), shortcut: "m")
        item("Add Document Comment…", #selector(addDocumentComment))
        let note = sidebar?.selectedNote
        if note != nil { menu.addItem(.separator()) }
        item("Edit Comment…", #selector(editComment), visible: note != nil)
        item("Attach to Selection", #selector(reattach), visible: detachedSelection != nil && passage != nil)
        item(
            "Link to Another Request…", #selector(chooseRelatedRequest),
            visible: reviewRoot != nil && note.map(ReviewDraft.shareable) == true)
        if note?.relatedID != nil { item("Unlink Request", #selector(unlinkRequest)) }
        item(
            note?.resolved == true ? "Reopen" : "Resolve", #selector(toggleResolved),
            visible: note?.comment.isEmpty == false)
        item("Delete Annotation", #selector(deleteNote), visible: note != nil)
        menu.addItem(.separator())
        addReviewActions(to: menu)
        item("Import Earlier Private Notes", #selector(importEarlierNotes), visible: hasEarlierNotes)
        item("Import Companion Notes", #selector(importNotes), visible: hasCompanion)
    }

    private var hasEarlierNotes: Bool {
        store.map { FileManager.default.fileExists(atPath: $0.url.path) } ?? false
    }

    private var hasCompanion: Bool {
        store.map { FileManager.default.fileExists(atPath: $0.companionURL.path) } ?? false
    }

    func addReviewActions(to menu: NSMenu) {
        let title = isWaiting ? sidebarString("Preview feedback…") : reviewString("Prepare Review…")
        menu.addItem(withTitle: title, action: #selector(prepare), keyEquivalent: "").target = self
        if !isWaiting {
            let checkItem = menu.addItem(
                withTitle: reviewString("Check Changes…"), action: #selector(check), keyEquivalent: "")
            checkItem.target = self
            checkItem.isHidden = !hasReviewHistory
        }
    }

    private func commentHelp(enabled: Bool) -> String {
        let tip: String
        if store == nil {
            tip = reviewString("Notes require an available document.")
        } else if enabled {
            tip = reviewString("Comment on the selected passage") + " (⇧⌘M)"
        } else if contexts.contains(where: { $0.reader.textView.selectedRanges.count > 1 }) {
            tip = guidanceString("Select one continuous passage to comment.")
        } else if isComparisonActive {
            tip = reviewString("Select a passage in one revision. Use Side by Side for removed text.")
        } else {
            tip = reviewString("Select a passage to add a comment")
        }
        return tip
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(prepare) { return canPresent && prepareReview != nil }
        if item.action == #selector(check) {
            return hasReviewHistory && !isWaiting && canPresent && checkChanges != nil
        }
        if item.action == #selector(addComment) {
            let enabled = canEditNotes && passage != nil
            item.toolTip = commentHelp(enabled: enabled)
            return enabled
        }
        guard canEditNotes else { return false }
        let note = sidebar?.selectedNote
        switch item.action {
        case #selector(reattach): return passage != nil && detachedSelection != nil
        case #selector(chooseRelatedRequest): return reviewRoot != nil && note.map(ReviewDraft.shareable) == true
        case #selector(unlinkRequest): return note?.relatedID != nil
        case #selector(editComment), #selector(deleteNote): return note != nil
        case #selector(toggleResolved):
            item.title = reviewString(note?.resolved == true ? "Reopen" : "Resolve")
            return note?.comment.isEmpty == false
        case #selector(importEarlierNotes):
            return hasEarlierNotes
        case #selector(importNotes):
            return hasCompanion
        default: return true
        }
    }

    @objc private func prepare() { if canPresent { prepareReview?() } }
    @objc private func check() { if hasReviewHistory && !isWaiting && canPresent { checkChanges?() } }

    @objc private func importEarlierNotes() { mergeImportedNotes { try $0.importEarlierNotes() } }
    @objc private func importNotes() { mergeImportedNotes { try $0.importCompanion() } }

    private func mergeImportedNotes(_ read: (ReviewStore) throws -> [ReviewNote]) {
        guard canEditNotes, let store else { return }
        do {
            let imported = try read(store)
            let firstNew = imported.first { new in !notes.contains { $0.id == new.id } }
            showNotes()
            refresh(imported, reveal: firstNew?.id ?? imported.first?.id)
        } catch {
            reportError(error, window)
        }
    }

    private func showNotes() {
        if let showAnnotations { showAnnotations() } else { sidebar?.showNotes() }
    }

    private func existingReference(in context: ReviewCaptureContext) -> ReviewNote? {
        notes.first { note in
            guard !note.resolved, let placement = placements[note.id], placement.reader === context.reader else {
                return false
            }
            return note.comment.isEmpty && placement.range == context.selection
        }
    }

    typealias StoredComment = (ReviewStore, ReviewNote) -> Void

    /// A finding owns a reference to one local note. Never infer identity
    /// from a shared passage, and never recreate a removed note on edit.
    func editFindingComment(_ link: FindingComment, didClose: @escaping () -> Void) {
        guard canEditNotes, store?.url == link.store.url else { return }
        reload()
        guard let note = notes.first(where: { $0.id == link.note.id }) else {
            didClose()
            return
        }
        prompt(note, replacing: note, didClose: didClose)
    }

    func draftComment(
        in surface: ReaderView, body: String, intent: ReviewIntent? = nil, onStored: StoredComment? = nil
    ) {
        guard let passage = selection(in: surface), let range = passage.selection, var draft = passage.capture() else {
            return
        }
        draft.intent = intent ?? (body.isEmpty ? (guidedIntent ?? .note) : .question)
        onRevealPassage?(surface, range)
        prompt(draft, replacing: nil, placement: (surface, range), proposed: body, onStored: onStored)
    }

    @objc func addComment() {
        guard canEditNotes, let passage else { return }
        composePassage(in: passage)
    }

    private func composePassage(in passage: ReviewCaptureContext) {
        guard let range = passage.selection, let note = passage.capture() else { return }
        let existing = existingReference(in: passage)
        var draft = existing ?? note
        draft.anchor = note.anchor
        draft.source = note.source
        draft.intent = guidedIntent ?? .note
        onRevealPassage?(passage.reader, range)
        prompt(draft, replacing: existing, placement: (passage.reader, range))
    }

    @objc func addDocumentComment() {
        guard canEditNotes,
            let context = focusedContext ?? contexts.first(where: { $0.side == "current" }) ?? contexts.first,
            var draft = context.capture(wholeDocument: true)
        else { return }
        draft.intent = guidedIntent ?? .note
        prompt(draft, replacing: nil)
    }

    func focusComment(_ note: ReviewNote) -> Bool {
        guard canPresent, notes.contains(note) else { return false }
        revealNote(note)
        guard let placement = placements[note.id] else { return false }
        window?.makeFirstResponder(placement.reader.textView)
        return placement.reader.selectedPassageRange == placement.range
    }

    @objc func editComment() {
        guard let note = sidebar?.selectedNote else { return }
        openCommentEditor(note)
    }

    func openCommentEditor(_ note: ReviewNote) {
        guard canPresent, notes.contains(note) else { return }
        let generation = documentGeneration
        showRevisionIfNeeded(note)
        guard generation == documentGeneration, canEditNotes else { return }
        if let placement = placements[note.id] { onRevealPassage?(placement.reader, placement.range) }
        prompt(note, replacing: note, placement: placements[note.id])
    }

    @objc private func chooseRelatedRequest() {
        guard canEditNotes, let window, let root = reviewRoot,
            let note = sidebar?.selectedNote, ReviewDraft.shareable(note)
        else { return }
        let generation = documentGeneration
        ReviewRequestPicker(request: note).present(on: window, root: root) { [weak self] target in
            guard let self, documentGeneration == generation, reviewRoot == root else { return }
            link(note, to: target)
        }
    }

    func link(_ original: ReviewNote, to target: ReviewDraft) {
        guard let reviewRoot, original.id != target.id, ReviewDraft.shareable(original),
            ReviewDraft.shareable(target.note), sidebar?.selectedNote == original
        else { return }
        let root = reviewRoot.standardizedFileURL.resolvingSymlinksInPath()
        guard CheckpointFile.path(of: target.url, in: root) != nil,
            target.url.standardizedFileURL.resolvingSymlinksInPath().path == target.url.path
        else { return }
        // All document records use the same directory lock. Re-check the other
        // request under that lock before writing the one-way reference.
        mutate(reveal: original.id) { latest in
            guard let index = latest.firstIndex(of: original),
                try ReviewStore(document: target.url).load().contains(target.note)
            else { throw ReviewConflict() }
            latest[index].relatedID = target.id
        }
    }

    @objc private func unlinkRequest() {
        guard canEditNotes, let original = sidebar?.selectedNote, original.relatedID != nil else { return }
        var updated = original
        updated.relatedID = nil
        replace(original, with: updated)
    }

    @objc private func reattach() {
        guard canEditNotes, let original = detachedSelection, let passage, let range = passage.selection,
            let capture = passage.capture()
        else { return }
        var updated = original
        updated.anchor = capture.anchor
        updated.source = capture.source
        updated.acceptedSuggestion = nil
        updated.isDocument = false
        if replace(original, with: updated) { onRevealPassage?(passage.reader, range) }
    }

    @objc func toggleResolved() {
        guard canEditNotes, let note = sidebar?.selectedNote, !note.comment.isEmpty else { return }
        var updated = note
        updated.resolved.toggle()
        replace(note, with: updated)
    }

    @objc func deleteNote() {
        guard let note = sidebar?.selectedNote else { return }
        requestDeletion(of: note)
    }

    private func requestDeletion(of note: ReviewNote) {
        guard canEditNotes, let window, notes.contains(note) else { return }
        let generation = documentGeneration
        confirmDeletion(note, window) { [weak self] in
            guard let self, generation == documentGeneration else { return }
            replace(note, with: nil)
        }
    }

    private func anchor(for placement: (reader: ReaderView, range: NSRange)?) -> (view: NSView, rect: NSRect)? {
        if let (surface, range) = placement {
            if surface.selectionAnchorRect(for: range) == nil {
                surface.revealRange(range)
                surface.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            }
            if let rect = surface.selectionAnchorRect(for: range) { return (surface.textView, rect) }
        }
        if let button = sidebar?.selectedNoteAnchor, !button.isHiddenOrHasHiddenAncestor {
            return (button, button.bounds)
        }
        return nil
    }

    private func prompt(
        _ draft: ReviewNote, replacing original: ReviewNote?,
        placement: (reader: ReaderView, range: NSRange)? = nil, proposed: String? = nil,
        onStored: StoredComment? = nil, didClose: (() -> Void)? = nil
    ) {
        guard let window, window.attachedSheet == nil, composer == nil else { return }
        for context in contexts { context.reader.dismissSelectionActions() }
        let position = didClose != nil || (placement == nil && original == nil) ? nil : anchor(for: placement)
        let generation = documentGeneration
        let sheet = CommentSheet(draft: draft, proposed: proposed) { [weak self] comment, intent in
            guard let self, generation == documentGeneration, composer != nil else { return false }
            var updated = draft
            if original == nil || original?.comment != comment {
                updated.author = original == nil && proposed == comment && !comment.isEmpty ? .assistant : .local
            }
            updated.comment = comment
            updated.intent = intent
            if intent == .note { updated.relatedID = nil }
            if let original { return replace(original, with: updated) }
            guard let store, mutate(reveal: updated.id, { $0.append(updated) }) else { return false }
            onStored?(store, updated)
            return true
        }
        if let original {
            sheet.onDelete = { [weak self] in
                guard let self, generation == documentGeneration else { return false }
                return replace(original, with: nil)
            }
            if !original.comment.isEmpty {
                sheet.onToggleResolved = { [weak self] in
                    guard let self, generation == documentGeneration else { return false }
                    var updated = original
                    updated.resolved.toggle()
                    return replace(original, with: updated)
                }
            }
        }
        composer = sheet
        updateCommentAction()
        sheet.present(on: window, anchor: position) { [weak self, weak sheet] in
            guard let self, composer === sheet else { return }
            composer = nil
            didClose?()
            updateCommentAction()
            DispatchQueue.main.async { [weak self] in self?.updateCommentAction() }
        }
    }

    // Compare the entire original inside the coordinated write, including
    // resolution, source and intent. Unrelated notes may change independently.
    @discardableResult
    private func replace(_ original: ReviewNote, with updated: ReviewNote?) -> Bool {
        mutate(reveal: updated?.id) { latest in
            guard let index = latest.firstIndex(of: original) else { throw ReviewConflict() }
            if let updated { latest[index] = updated } else { latest.remove(at: index) }
        }
    }

    @discardableResult
    private func mutate(reveal: UUID? = nil, _ operation: (inout [ReviewNote]) throws -> Void) -> Bool {
        guard let store else { return false }
        do {
            refresh(try store.update(operation), reveal: reveal)
            return true
        } catch {
            if error is ReviewConflict { reload() }
            reportError(error, composer?.window ?? window)
            return false
        }
    }

    private func refresh(_ notes: [ReviewNote], reveal: UUID? = nil) {
        self.notes = notes
        placements.removeAll()
        for context in contexts {
            let surface = context.reader
            var markers: [ReaderCommentMarker] = []
            var highlights: [NSRange] = []
            for note in notes {
                guard let range = context.range(for: note, comparing: isComparisonActive) else { continue }
                placements[note.id] = (surface, range)
                guard !note.resolved else { continue }
                highlights.append(range)
                if !note.comment.isEmpty {
                    markers.append(ReaderCommentMarker(id: note.id, range: range, comment: note.comment))
                }
            }
            surface.setCommentMarkers(markers, highlights: highlights, comparison: isComparisonActive)
        }
        revealable.removeAll()
        if isComparisonActive, let canRevealRevision {
            for note in notes where placements[note.id] == nil && !note.isDocument && note.source?.range != nil {
                if canRevealRevision(note) { revealable.insert(note.id) }
            }
        }
        sidebar?.display(notes, ranges: placements.mapValues { $0.range }, revealable: revealable)
        if let reveal { sidebar?.selectSilently(reveal) }
        updateCommentAction()
    }
}
