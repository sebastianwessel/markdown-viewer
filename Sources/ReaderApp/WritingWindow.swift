import AppKit
import ReaderRendering

func writingString(_ key: String) -> String {
    localized(key, table: "Writing")
}

/// Live and Source are two presentations of the same NSTextStorage. The
/// preview is a one-way projection and is never serialized back to Markdown.
@MainActor
final class WritingWindow: NSObject, NSTextViewDelegate {
    private(set) weak var readerOwner: ReaderWindow?
    var host: NSWindow? { readerOwner?.window }
    let draftOutline = DraftOutline()
    private let edits = UndoManager()
    let editor = MarkdownWritingTextView(frame: .zero)
    let preview = ReaderView()
    private lazy var scroll = editor.makeDraftScrollView()
    private let split = NSSplitViewController()
    private let previewHint = NSTextField(wrappingLabelWithString: "")
    private var style = MarkdownWritingStyle()
    private var previewWasVisible = false
    private(set) var largeDocument = false
    private var preferredLive = true
    private var savedLength: Int
    private var rendering: Task<Void, Never>?
    private var styling = false
    private var previewItem: NSSplitViewItem!
    private(set) var live = true
    var showsPreview: Bool { !previewItem.isCollapsed }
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

    var assistantCheckpoint: String?
    var onSave: ((URL) -> Void)?
    var onClose: (() -> Void)?
    var maySave: ((URL) -> Bool)?
    var pendingDestination: URL? { didSet { updateDraftControls() } }
    var isSaving: Bool { pendingDestination != nil }
    var hasChanges: Bool { host?.isDocumentEdited == true }
    var canPerformCommands: Bool { !isSaving && host?.attachedSheet == nil && !editor.hasMarkedText() }
    var textSize: ReaderTextSize {
        didSet {
            preview.textSize = textSize
            applyStyle()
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
        configurePreview()
        let reader = owner.reader
        let surface = split.view
        surface.translatesAutoresizingMaskIntoConstraints = false
        reader.superview?.addSubview(surface, positioned: .above, relativeTo: reader)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: reader.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: reader.trailingAnchor),
            surface.topAnchor.constraint(equalTo: reader.superview?.safeAreaLayoutGuide.topAnchor ?? reader.topAnchor),
            surface.bottomAnchor.constraint(equalTo: reader.bottomAnchor),
        ])
        reader.isHidden = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(splitResized),
            name: NSSplitView.didResizeSubviewsNotification, object: split.splitView)
        host?.contentView?.layoutSubtreeIfNeeded()
        editor.string = draft.text
        editor.delegate = self
        // TextKit can defer its change notification beyond the undo group.
        // Reconcile before Close, Save or Preview can act on the old buffer.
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
        let controller = NSViewController()
        controller.view = scroll
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        let pane = NSSplitViewItem(viewController: controller)
        pane.minimumThickness = 270
        split.addSplitViewItem(pane)
    }

    private func configurePreview() {
        preview.textSize = textSize
        preview.allowsRemoteImages = false
        preview.allowsMediaInspection = false
        preview.textView.setAccessibilityLabel(writingString("preview"))
        let controller = NSViewController()
        let surface = NSView()
        controller.view = surface
        previewHint.font = .preferredFont(forTextStyle: .body)
        previewHint.textColor = .secondaryLabelColor
        previewHint.alignment = .center
        previewHint.isHidden = true
        for child in [preview, previewHint] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
        }
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            preview.topAnchor.constraint(equalTo: surface.topAnchor),
            preview.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            previewHint.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            previewHint.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            previewHint.widthAnchor.constraint(lessThanOrEqualTo: surface.widthAnchor, constant: -44),
        ])
        previewItem = NSSplitViewItem(viewController: controller)
        previewItem.minimumThickness = 240
        previewItem.canCollapse = true
        previewItem.isCollapsed = true
        split.addSplitViewItem(previewItem)
    }

    @objc private func updateMargins() {
        let inset = textSize.columnInsets(for: scroll.contentSize.width)
        if editor.textContainerInset != inset { editor.textContainerInset = inset }
        style.resizeTables(in: editor)
    }

    @objc private func splitResized() {
        updateMargins()
        if showsPreview != previewWasVisible {
            previewWasVisible = showsPreview
            if !showsPreview { readerOwner?.previewDidClose() }
            updateWritingToolbar()
            schedulePreview()
        }
    }

    func textDidChange(_ notification: Notification) {
        guard !styling else { return }
        // Unicode canonical equivalence is insufficient for a source editor.
        host?.isDocumentEdited =
            editor.textStorage?.length != savedLength
            || !editor.string.utf8.elementsEqual(draft.text.utf8)
        applyStyle()
        updateDraftControls()
        readerOwner?.activeAssistant?.sourceChanged()
        draftOutline.textChanged(large: largeDocument)
        schedulePreview()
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
        // Avoid reparsing book-sized documents or rebuilding large previews on a keystroke.
        let large = (editor.textStorage?.length ?? 0) > 262_144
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
        guard !editor.hasMarkedText() else { return }
        guard !largeDocument else {
            updateWritingToolbar()
            return
        }
        preferredLive = enabled
        live = enabled
        applyStyle()
        updateWritingToolbar()
        host?.makeFirstResponder(editor)
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    @objc func togglePreview(_ sender: Any?) {
        if !showsPreview { readerOwner?.prepareForPreview() }
        previewItem.isCollapsed.toggle()
        host?.contentView?.layoutSubtreeIfNeeded()
        if showsPreview {
            let panes = split.splitView
            panes.setPosition(panes.bounds.midX, ofDividerAt: 0)
        }
        splitResized()
        host?.makeFirstResponder(editor)
        editor.scrollRangeToVisible(editor.selectedRange())
        schedulePreview(immediate: true)
    }

    private func schedulePreview(immediate: Bool = false) {
        rendering?.cancel()
        guard showsPreview else { return }
        if immediate {
            renderPreview()
            return
        }
        rendering = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            self?.renderPreview()
        }
    }

    func renderPreview() {
        guard showsPreview, !editor.hasMarkedText() else { return }
        guard !largeDocument else {
            preview.isHidden = true
            previewHint.stringValue = writingString("largePreview")
            previewHint.isHidden = false
            return
        }
        let source = editor.string
        let url =
            draft.fileURL
            ?? (directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Untitled.md")
        do {
            try preview.showDocument(source, at: url)
            preview.isHidden = false
            previewHint.isHidden = !source.isEmpty
            previewHint.stringValue = writingString("emptyPreview")
            let cursor = editor.selectedRange().location
            if cursor > 0, cursor <= (source as NSString).length {
                let paragraph = (source as NSString).paragraphRange(for: NSRange(location: cursor - 1, length: 1))
                if let range = preview.assistantDisplayRange(forSourceRange: paragraph) {
                    preview.textView.scrollRangeToVisible(range)
                } else if cursor == (source as NSString).length {
                    preview.textView.scrollToEndOfDocument(nil)
                }
            }
        } catch {
            preview.isHidden = true
            previewHint.stringValue = writingString("previewFailure")
            previewHint.isHidden = false
        }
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
        if draft.fileURL != saved.fileURL {
            reviewComment = nil
            detachNotes()
        }
        adoptRevertedDraft(saved)
        editor.documentURL = saved.fileURL
        host?.representedURL = saved.fileURL
        host?.title = saved.fileURL?.lastPathComponent ?? writingString("untitled")
        host?.isDocumentEdited = !editor.string.utf8.elementsEqual(saved.text.utf8)
        updateDraftControls()
        schedulePreview(immediate: true)
        if let url = saved.fileURL {
            onSave?(url)
            readerOwner?.writerDidSave(url)
        }
    }

    func detach() {
        detachNotes()
        reviewComment = nil
        NotificationCenter.default.removeObserver(self)
        rendering?.cancel()
        draftOutline.disconnect()
        editor.delegate = nil
        edits.removeAllActions()
        if let owner = readerOwner {
            split.view.removeFromSuperview()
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
