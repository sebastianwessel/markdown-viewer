import AppKit
import ReaderRendering

func reviewString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "Review")
}

@MainActor
final class ReviewController: NSObject, NSMenuItemValidation {
    private let reader: ReaderView
    private weak var window: NSWindow?
    weak var sidebar: ReviewSidebar?
    var isComparisonActive = false {
        didSet {
            sidebar?.isComparisonActive = isComparisonActive
            updateCommentAction()
        }
    }
    var showAnnotations: (() -> Void)?
    private var composer: CommentSheet?
    private weak var commentItem: NSToolbarItem?
    private var notes: [ReviewNote] = []
    private var store: ReviewStore?
    private var digest = ""
    private var documentGeneration = UUID()
    private var ranges: [UUID: NSRange] = [:]

    init(reader: ReaderView, window: NSWindow) {
        self.reader = reader
        self.window = window
    }

    func load() {
        sidebar?.selectNote = { [weak self] note in
            guard let self, !isComparisonActive, let range = ranges[note.id] else { return }
            reader.textView.setSelectedRange(range)
            reader.revealRange(range)
        }
        sidebar?.editSelected = { [weak self] in self?.editComment() }
        reader.onCommentMarker = { [weak self] id in
            self?.showAnnotations?()
            self?.sidebar?.revealNote(id)
        }
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(updateCommentAction),
                                  name: NSTextView.didChangeSelectionNotification, object: reader.textView)
        notifications.addObserver(self, selector: #selector(updateCommentAction),
                                  name: NSWindow.willBeginSheetNotification, object: window)
        notifications.addObserver(self, selector: #selector(sheetDidEnd),
                                  name: NSWindow.didEndSheetNotification, object: window)
    }

    func openDocument(at url: URL) {
        documentGeneration = UUID()
        store = ReviewStore(document: url)
        digest = PassageAnchor.fingerprint(reader.textView.string)
        do {
            refresh(try store?.load() ?? [])
        } catch {
            // A companion file that we cannot read must not be overwritten.
            store = nil
            refresh([])
            if let window { window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil) }
            else { NSApp.presentError(error) }
        }
    }

    func closeDocument() {
        documentGeneration = UUID()
        store = nil
        digest = ""
        refresh([])
    }

    func makeCommentItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        let title = reviewString("Add Comment")
        item.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: title)
        item.label = title
        item.paletteLabel = title
        item.target = self
        item.action = #selector(addComment)
        item.autovalidates = false
        commentItem = item
        updateCommentAction()
        return item
    }

    private var canStartMutation: Bool {
        !isComparisonActive && store != nil && composer == nil && window?.attachedSheet == nil
    }

    private var hasPassage: Bool {
        let selection = reader.textView.selectedRange()
        let text = reader.textView.string as NSString
        return selection.location >= 0 && selection.location <= text.length
            && selection.length > 0 && selection.length <= text.length - selection.location
            && !text.substring(with: selection).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc private func updateCommentAction() {
        let enabled = canStartMutation && hasPassage
        let tip: String
        if isComparisonActive { tip = reviewString("Return to reading to edit notes.") }
        else if store == nil { tip = reviewString("Notes require an available document.") }
        else if enabled { tip = reviewString("Comment on the selected passage") + " (⇧⌘M)" }
        else { tip = reviewString("Select a passage to add a comment") }
        commentItem?.isEnabled = enabled
        commentItem?.toolTip = tip
    }

    @objc private func sheetDidEnd() {
        // AppKit can post didEndSheet while attachedSheet still points to the
        // closing panel. Revalidate after the current event has unwound.
        DispatchQueue.main.async { [weak self] in self?.updateCommentAction() }
    }

    func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ action: Selector, shortcut: String = "") {
            let item = menu.addItem(withTitle: reviewString(title), action: action, keyEquivalent: shortcut)
            item.target = self
            if !shortcut.isEmpty { item.keyEquivalentModifierMask = [.command, .shift] }
        }
        item("Highlight Selection", #selector(highlight))
        item("Add Comment…", #selector(addComment), shortcut: "m")
        menu.addItem(.separator())
        item("Edit Comment…", #selector(editComment))
        item("Attach to Selection", #selector(reattach))
        item("Delete Annotation", #selector(deleteNote))
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard canStartMutation else { return false }
        let hasSelection = hasPassage
        let hasNote = sidebar?.selectedNote != nil
        switch item.action {
        case #selector(addComment), #selector(highlight): return hasSelection
        case #selector(reattach): return hasSelection && hasNote
        case #selector(editComment), #selector(deleteNote): return hasNote
        default: return true
        }
    }

    private func selectionAnchor() -> PassageAnchor? {
        guard canStartMutation, hasPassage else { return nil }
        let range = reader.textView.selectedRange()
        return PassageAnchor(text: reader.textView.string, selection: range, sourceRange: reader.sourceRange(for: range),
                             digest: digest)
    }

    @objc private func highlight() {
        guard let anchor = selectionAnchor() else { NSSound.beep(); return }
        // Highlight is idempotent on an already annotated passage.
        if let existing = notes.first(where: { ranges[$0.id] == reader.textView.selectedRange() }) {
            showAnnotations?()
            sidebar?.revealNote(existing.id)
            return
        }
        let note = ReviewNote(anchor: anchor)
        mutate(reveal: note.id) { $0.append(note) }
    }

    @objc func addComment() {
        guard let anchor = selectionAnchor() else { return }
        let selection = reader.textView.selectedRange()
        let existing = notes.first { $0.comment.isEmpty && ranges[$0.id] == selection }
        let generation = documentGeneration
        prompt(title: "Add Comment", passage: anchor.quote, initial: "") { [weak self] comment in
            let note = ReviewNote(anchor: anchor, comment: comment)
            return self?.mutate(reveal: existing?.id ?? note.id, generation: generation) { notes in
                if let existing, let index = notes.firstIndex(where: { $0.id == existing.id }) {
                    notes[index].comment = comment
                } else {
                    notes.append(note)
                }
            } ?? false
        }
    }

    @objc private func editComment() {
        guard canStartMutation, let note = sidebar?.selectedNote else { return }
        let generation = documentGeneration
        prompt(title: note.comment.isEmpty ? "Add Comment" : "Edit Comment",
               passage: note.anchor.quote, initial: note.comment) { [weak self] comment in
            self?.mutate(reveal: note.id, generation: generation) { notes in
                if let index = notes.firstIndex(where: { $0.id == note.id }) { notes[index].comment = comment }
            } ?? false
        }
    }

    @objc private func reattach() {
        guard let id = sidebar?.selectedNote?.id, let anchor = selectionAnchor() else { return }
        mutate(reveal: id) { notes in
            if let index = notes.firstIndex(where: { $0.id == id }) { notes[index].anchor = anchor }
        }
    }

    @objc private func deleteNote() {
        guard canStartMutation, let id = sidebar?.selectedNote?.id else { return }
        mutate { $0.removeAll { $0.id == id } }
    }

    private func prompt(title: String, passage: String, initial: String, save: @escaping (String) -> Bool) {
        guard let window, window.attachedSheet == nil, composer == nil else { return }
        let sheet = CommentSheet(title: reviewString(title), passage: passage, initial: initial, save: save)
        composer = sheet
        updateCommentAction()
        sheet.present(on: window) { [weak self] in
            self?.composer = nil
            self?.updateCommentAction()
            // The completion and didEndSheet notification are not guaranteed
            // to arrive in the same order on every supported macOS version.
            DispatchQueue.main.async { [weak self] in self?.updateCommentAction() }
        }
    }

    @discardableResult
    private func mutate(reveal: UUID? = nil, generation: UUID? = nil, _ operation: (inout [ReviewNote]) -> Void) -> Bool {
        // The captured generation prevents a stale sheet from applying its
        // changes to the store of a subsequently opened document.
        guard let store, !isComparisonActive else { return false }
        if let generation {
            guard generation == documentGeneration, composer != nil else { return false }
        } else {
            guard canStartMutation else { return false }
        }
        do {
            refresh(try store.update(operation), reveal: reveal)
            return true
        } catch {
            if let parent = composer?.window ?? window {
                NSAlert(error: error).beginSheetModal(for: parent)
            } else {
                NSApp.presentError(error)
            }
            return false
        }
    }

    private func refresh(_ notes: [ReviewNote], reveal: UUID? = nil) {
        self.notes = notes
        let text = reader.textView.string
        ranges.removeAll()
        for note in notes {
            ranges[note.id] = note.anchor.resolve(in: text, digest: digest)
        }
        if let layout = reader.textView.textLayoutManager, let content = layout.textContentManager {
            layout.removeRenderingAttribute(.backgroundColor, for: content.documentRange)
            for range in ranges.values {
                guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                      let end = content.location(start, offsetBy: range.length),
                      let span = NSTextRange(location: start, end: end) else { continue }
                layout.addRenderingAttribute(.backgroundColor,
                    value: NSColor.systemYellow.withAlphaComponent(0.42), for: span)
            }
        }
        reader.setCommentMarkers(notes.compactMap { note in
            guard !note.comment.isEmpty, let range = ranges[note.id] else { return nil }
            return ReaderCommentMarker(id: note.id, range: range, comment: note.comment)
        })
        if reveal != nil { showAnnotations?() }
        sidebar?.display(notes, ranges: ranges, reveal: reveal)
        updateCommentAction()
    }
}
