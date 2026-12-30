import AppKit
import ReaderRendering

func writingString(_ key: String) -> String {
    localized(key, table: "Writing")
}

extension MarkdownWritingStyle {
    /// Share the editor’s plain-text fallback with read-only paper inspection.
    static var liveCharacterLimit: Int { 262_144 }
}

/// Live and Source are two presentations of the same NSTextStorage.
@MainActor
final class WritingWindow: NSObject, NSTextViewDelegate {
    private(set) weak var readerOwner: ReaderWindow?
    var host: NSWindow? { readerOwner?.window }
    let draftOutline = DraftOutline()
    private let edits = UndoManager()
    let editor = MarkdownWritingTextView(frame: .zero)
    lazy var scroll = editor.makeDraftScrollView()
    var presentation: DraftPresentation?

    var propertiesExpanded: Bool {
        if mode == .read, let presentation { return presentation.surface.propertiesExpanded }
        return editor.style.expandHeader || (live && editor.style.canFoldHeader && editor.style.headerVisible)
    }

    var largeDocument: Bool { editor.largeDocument }
    var live: Bool { editor.live }
    private var savedLength: Int
    private(set) var draft: MarkdownDraft
    weak var reviewOrigin: ReaderWindow?
    var reviewPull: GitHubReviewClient.Pull?
    var reviewComment: NSTitlebarAccessoryViewController? {
        didSet {
            if let oldValue, let index = host?.titlebarAccessoryViewControllers.firstIndex(of: oldValue) {
                host?.removeTitlebarAccessoryViewController(at: index)
            }
            if let reviewComment {
                host?.addTitlebarAccessoryViewController(reviewComment)
            } else {
                reviewOrigin = nil
                reviewPull = nil
            }
        }
    }
    let directory: URL?
    var writingNotes: WritingNotes?

    func detachNotes() {
        guard let writingNotes else { return }
        writingNotes.disconnect()
        self.writingNotes = nil
        readerOwner?.detachWritingNotes()
    }

    var reviewEdits: ReviewedDraftEdits?
    var guidance: DraftGuidance?
    var assistantCheckpoint: String?
    var onSave: ((URL) -> Void)?
    var onClose: (() -> Void)?
    var maySave: ((URL) -> Bool)?
    var pendingDestination: URL? { didSet { updateDraftControls() } }
    var isSaving: Bool { pendingDestination != nil }
    private(set) var hasChanges: Bool {
        get { host?.isDocumentEdited == true }
        set {
            guard let host, host.isDocumentEdited != newValue else { return }
            host.isDocumentEdited = newValue
            readerOwner?.draftStatusChanged()
        }
    }
    var canPerformCommands: Bool { !isSaving && host?.attachedSheet == nil && !editor.hasMarkedText() }
    var textSize: ReaderTextSize {
        didSet {
            applyStyle()
            presentation?.resize(textSize)
            updateMargins()
        }
    }

    init(
        draft: MarkdownDraft, directory: URL? = nil, selection: NSRange? = nil,
        textSize: ReaderTextSize = .standard, owner: ReaderWindow
    ) {
        self.readerOwner = owner
        self.draft = draft
        savedLength = draft.text.utf16.count
        self.directory = directory
        self.textSize = textSize
        super.init()
        if draft.fileURL == owner.documentURL { editor.style.expandHeader = owner.reader.propertiesExpanded }
        configureEditor()
        let reader = owner.reader
        mount(scroll, above: reader)
        reader.isHidden = true
        host?.contentView?.layoutSubtreeIfNeeded()
        editor.string = draft.text
        editor.delegate = self
        // TextKit can defer its change notification beyond the undo group.
        // Reconcile before Close or Save can act on the old buffer.
        for event in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(textDidChange(_:)), name: event, object: edits)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateDraftControls), name: .NSUndoManagerDidCloseUndoGroup, object: edits)
        // NSTextView moves the caret to EOF when assigned a string.
        if let selection, selection.location != NSNotFound, NSMaxRange(selection) <= savedLength {
            editor.setSelectedRange(selection)
        } else {
            applyStyle()
            editor.setSelectedRange(NSRange(location: editor.live ? editor.style.bodyStart : 0, length: 0))
        }
        applyStyle()
        updateMargins()
        host?.makeFirstResponder(editor)
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    func undoManager(for view: NSTextView) -> UndoManager? { edits }

    private func configureEditor() {
        scroll.borderType = .noBorder
        editor.configureWriting()
        editor.configureProperties()
        editor.documentURL = draft.fileURL
        editor.mediaReader = readerOwner?.reader
        editor.onInsert = { [weak self] kind, trigger in self?.insert(kind, replacing: trigger) }
        editor.setAccessibilityLabel(writingString("document"))
        editor.emptyHint = writingString("hint")
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateMargins), name: NSView.frameDidChangeNotification,
            object: scroll.contentView)
    }

    @objc private func updateMargins() {
        let inset = textSize.columnInsets(for: scroll.contentSize.width, minimumMargin: ReaderView.commentMarginWidth)
        if editor.textContainerInset != inset { editor.textContainerInset = inset }
        editor.resizeWritingTables()
    }

    func textDidChange(_ notification: Notification) {
        guard !editor.styling else { return }
        if presentation != nil { showEditor() }
        // Unicode canonical equivalence is insufficient for a source editor.
        hasChanges =
            editor.textStorage?.length != savedLength
            || !editor.string.utf8.elementsEqual(draft.text.utf8)
        applyStyle()
        guidance?.edited()
        updateDraftControls()
        readerOwner?.activeAssistant?.sourceChanged()
        draftOutline.textChanged(large: largeDocument)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !editor.styling, !editor.hasMarkedText() else { return }
        if live { applyStyle() }
        draftOutline.selectionChanged()
    }

    private func applyStyle() {
        let wasLarge = largeDocument
        editor.applyWritingStyle(textSize)
        if largeDocument != wasLarge { updateWritingToolbar() }
    }

    func setLive(_ enabled: Bool) {
        guard mode == .edit, !editor.hasMarkedText() else { return }
        guard !largeDocument else {
            updateWritingToolbar()
            return
        }
        let position = PassagePosition.captureEditor(editor)
        editor.preferredLive = enabled
        applyStyle()
        updateWritingToolbar()
        host?.makeFirstResponder(editor)
        position?.restoreEditor(editor)
    }

    func insert(_ kind: MarkdownInsertController.Kind, replacing trigger: NSRange? = nil) {
        guard let window = host, canPerformCommands, editor.selectedRanges.count == 1 else { return }
        editor.presentInsert(kind, in: window, replacing: trigger) { [weak self] in
            self?.mode == .edit
        }
    }

    func adoptRevertedDraft(_ saved: MarkdownDraft) {
        reviewEdits = nil
        draft = saved
        savedLength = saved.text.utf16.count
    }

    func didSave(_ saved: MarkdownDraft) {
        // An explicit save invalidates the old comparison baseline. Resume
        // the same editor so Undo and the pending review step remain available.
        readerOwner?.prepareForSavedDraft(self)
        if draft.fileURL != saved.fileURL {
            guidance?.dismiss()
            reviewComment = nil
            detachNotes()
            editor.documentURL = saved.fileURL
            applyStyle()
        }
        adoptRevertedDraft(saved)
        host?.representedURL = saved.fileURL
        host?.title = saved.fileURL?.lastPathComponent ?? writingString("untitled")
        hasChanges = !editor.string.utf8.elementsEqual(saved.text.utf8)
        updateDraftControls()
        if let url = saved.fileURL {
            onSave?(url)
            readerOwner?.writerDidSave(url)
            guidance?.saved()
        }
    }

    func detach() {
        guidance?.dismiss()
        detachNotes()
        reviewComment = nil
        NotificationCenter.default.removeObserver(self)
        draftOutline.disconnect()
        editor.delegate = nil
        edits.removeAllActions()
        if let owner = readerOwner {
            presentation?.view.removeFromSuperview()
            presentation = nil
            scroll.removeFromSuperview()
            owner.reader.isHidden = false
            owner.window?.isDocumentEdited = false
            owner.window?.subtitle = ""
            owner.window?.makeFirstResponder(owner.reader.textView)
            readerOwner = nil
        }
        onClose?()
        onClose = nil
    }
}
