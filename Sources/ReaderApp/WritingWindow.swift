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

    private var style = MarkdownWritingStyle()
    private(set) var largeDocument = false
    private var preferredLive = true
    private var savedLength: Int
    private var styling = false
    private(set) var live = true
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

    private func detachNotes() {
        guard let writingNotes else { return }
        writingNotes.disconnect()
        self.writingNotes = nil
        readerOwner?.detachWritingNotes()
    }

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
            editor.setSelectedRange(NSRange())
        }
        applyStyle()
        updateMargins()
        host?.makeFirstResponder(editor)
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    func undoManager(for view: NSTextView) -> UndoManager? { edits }

    private func configureEditor() {
        scroll.borderType = .noBorder
        editor.importsGraphics = false
        editor.usesFindBar = true
        editor.usesAdaptiveColorMappingForDarkAppearance = false
        editor.writingToolsBehavior = .limited
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.backgroundColor = .textBackgroundColor
        editor.documentURL = draft.fileURL
        editor.onInsert = { [weak self] kind, trigger in self?.insert(kind, replacing: trigger) }
        editor.setAccessibilityLabel(writingString("document"))
        editor.emptyHint = writingString("hint")
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateMargins), name: NSView.frameDidChangeNotification,
            object: scroll.contentView)
    }

    @objc private func updateMargins() {
        let inset = textSize.columnInsets(for: scroll.contentSize.width)
        if editor.textContainerInset != inset { editor.textContainerInset = inset }
        style.resizeTables(in: editor)
    }

    func textDidChange(_ notification: Notification) {
        guard !styling else { return }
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
        guard !styling, !editor.hasMarkedText() else { return }
        if live { applyStyle() }
        draftOutline.selectionChanged()
    }

    private func applyStyle() {
        guard !editor.hasMarkedText(), !styling else { return }
        styling = true
        defer { styling = false }
        // Avoid reparsing book-sized documents on a keystroke.
        let large = (editor.textStorage?.length ?? 0) > MarkdownWritingStyle.liveCharacterLimit
        let changingMode = large != largeDocument
        if changingMode {
            largeDocument = large
            live = preferredLive && !large
            style = MarkdownWritingStyle()
            updateWritingToolbar()
        }
        if large {
            let font = NSFont.monospacedSystemFont(ofSize: CGFloat(textSize.rawValue), weight: .regular)
            if changingMode || editor.font != font || editor.typingAttributes[.font] as? NSFont != font {
                if changingMode {
                    let range = NSRange(location: 0, length: editor.textStorage?.length ?? 0)
                    editor.textStorage?.setAttributes(
                        [.font: font, .foregroundColor: NSColor.labelColor], range: range)
                }
                editor.font = font
                editor.textColor = .labelColor
                editor.typingAttributes = [.font: font, .foregroundColor: NSColor.labelColor]
            }
            return
        }
        style.apply(
            to: editor, selection: editor.selectedRange(), live: live, textSize: textSize,
            pendingClosingMarker: editor.pendingClosingMarker)
    }

    func setLive(_ enabled: Bool) {
        guard mode == .edit, !editor.hasMarkedText() else { return }
        guard !largeDocument else {
            updateWritingToolbar()
            return
        }
        let position = PassagePosition.captureEditor(editor)
        preferredLive = enabled
        live = enabled
        applyStyle()
        updateWritingToolbar()
        host?.makeFirstResponder(editor)
        position?.restoreEditor(editor)
    }

    func insert(_ kind: MarkdownInsertController.Kind, replacing trigger: NSRange? = nil) {
        guard let window = host, canPerformCommands, editor.selectedRanges.count == 1 else { return }
        let input = MarkdownWritingInput(source: editor.string, selection: editor.selectedRange())
        let range = trigger ?? input.trimmed(input.enclosingObject(kind) ?? input.selection)
        let text = editor.string as NSString
        let selection = trigger == nil ? text.substring(with: range) : ""
        MarkdownInsertController.present(kind, in: window, url: draft.fileURL, selection: selection) {
            [weak self] value in
            guard let self, editor.string.utf8.elementsEqual((text as String).utf8) else { return }
            var markdown = value
            var start = range.location
            switch kind {
            case .table, .mermaid:
                if range.location > 0, text.character(at: range.location - 1) != 10 {
                    markdown = "\n\n" + markdown
                    start += 2
                }
                if range.upperBound < text.length {
                    if text.character(at: range.upperBound) != 10 { markdown += "\n\n" }
                } else if selection.isEmpty {
                    markdown += "\n"
                }
            default: break
            }
            window.makeFirstResponder(editor)
            if editor.insertLiteral(markdown, replacing: range), kind == .table, live {
                MarkdownWritingTable.focusEmptyTable(in: editor, at: start)
            }
        }
    }

    func adoptRevertedDraft(_ saved: MarkdownDraft) {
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
        }
        adoptRevertedDraft(saved)
        editor.documentURL = saved.fileURL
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
