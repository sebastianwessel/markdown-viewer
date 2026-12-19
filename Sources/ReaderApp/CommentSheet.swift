import AppKit
import ReaderRendering

private func composerString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "Composer")
}

extension ReviewIntent {
    var reviewTitle: String {
        switch self {
        case .note: return reviewString("Private Note")
        case .question: return reviewString("Question")
        case .change: return reviewString("Change")
        case .preserve: return reviewString("Preserve")
        }
    }

    fileprivate var hint: String {
        switch self {
        case .note: return reviewString("For your eyes only. Excluded from reviews.")
        case .question: return reviewString("Ask for clarification in your review.")
        case .change: return reviewString("Describe the change you want to see.")
        case .preserve: return reviewString("Explain what should stay as it is.")
        }
    }

    fileprivate var prompt: String {
        switch self {
        case .note: return composerString("Write a private note…")
        case .question: return composerString("What would you like clarified?")
        case .change: return composerString("What needs to change?")
        case .preserve: return composerString("What should stay the same?")
        }
    }
}

/// Draw the prompt without inserting it into editable text, undo or copied selections.
private final class CommentInput: NSTextView {
    var prompt = "" {
        didSet {
            setAccessibilityPlaceholderValue(prompt)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        let x = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
        let rect = bounds.insetBy(dx: x + 1, dy: textContainerOrigin.y)
        (prompt as NSString).draw(
            in: rect, withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
    }
}

/// One editor, anchored beside the passage when visible. Document-wide and
/// detached notes use the same controls in a sheet when there is no anchor.
@MainActor
final class CommentSheet: NSObject, NSTextViewDelegate, NSPopoverDelegate {
    static let editorID = NSUserInterfaceItemIdentifier("ReaderCommentEditor")
    private let input = CommentInput(frame: NSRect(x: 0, y: 0, width: 360, height: 92))
    private let saveButton = NSButton()
    private let cancelButton = NSButton()
    private let deleteButton = NSButton()
    private let resolveButton = NSButton()
    private let purpose = NSSegmentedControl()
    private let hint = NSTextField(labelWithString: "")
    private let draft: ReviewNote
    private let save: (String, ReviewIntent) -> Bool
    private let panel: NSPanel
    private let popover = NSPopover()
    private weak var host: NSWindow?
    private var didClose: (() -> Void)?
    private var confirming = false
    private var reviewingRewrite = false
    var onDelete: (() -> Bool)? { didSet { deleteButton.isHidden = onDelete == nil } }
    var onToggleResolved: (() -> Bool)? { didSet { resolveButton.isHidden = onToggleResolved == nil } }
    var window: NSWindow? { input.window ?? panel }
    var isPresented: Bool { didClose != nil }

    init(draft: ReviewNote, save: @escaping (String, ReviewIntent) -> Bool) {
        self.draft = draft
        self.save = save
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 398, height: 246),
            styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.title = reviewString(draft.comment.isEmpty ? "Add Comment" : "Edit Comment")
        panel.isReleasedWhenClosed = false
        let root = NSView(frame: panel.contentLayoutRect)
        root.identifier = Self.editorID
        root.setAccessibilityLabel(panel.title)
        panel.contentView = root
        let passage = draft.isDocument ? reviewString("Whole document") : draft.anchor.quote
        let quote = NSTextField(labelWithString: passage)
        quote.font = .systemFont(ofSize: 13, weight: .medium)
        quote.textColor = .secondaryLabelColor
        quote.lineBreakMode = .byTruncatingTail
        quote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        quote.toolTip = passage
        let revision = NSTextField(labelWithString: "")
        if let source = draft.source, source.path != nil || source.commit != nil {
            revision.stringValue = localized(source.side == "previous" ? "changes.before" : "changes.current")
            revision.font = .systemFont(ofSize: 12, weight: .semibold)
            revision.textColor = .secondaryLabelColor
            revision.toolTip = source.commit
        }
        purpose.segmentCount = ReviewIntent.allCases.count
        purpose.trackingMode = .selectOne
        purpose.segmentDistribution = .fillProportionally
        purpose.setAccessibilityLabel(reviewString("Comment type"))
        for (index, intent) in ReviewIntent.allCases.enumerated() {
            purpose.setLabel(intent.reviewTitle, forSegment: index)
            purpose.setToolTip(intent.hint, forSegment: index)
            if draft.intent == intent { purpose.selectedSegment = index }
        }
        purpose.target = self
        purpose.action = #selector(changeIntent)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor

        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        input.isRichText = false
        if #available(macOS 15.0, *) {
            input.writingToolsBehavior = .complete
            input.allowedWritingToolsResultOptions = [.plainText]
        }
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.minSize = .zero
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.textContainerInset = NSSize(width: 6, height: 8)
        input.font = .systemFont(ofSize: 14)
        input.setAccessibilityLabel(reviewString("Comment"))
        input.string = draft.comment
        input.delegate = self
        scroll.documentView = input

        cancelButton.title = reviewString("Cancel")
        cancelButton.bezelStyle = .push
        cancelButton.target = self
        cancelButton.action = #selector(cancelComment)
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.title = reviewString("Save")
        saveButton.bezelStyle = .push
        saveButton.target = self
        saveButton.action = #selector(saveComment)
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = [.command]
        saveButton.toolTip = reviewString("Save Comment") + " (⌘↩)"

        let deletion = reviewString("Delete Annotation")
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: deletion)
        deleteButton.imagePosition = .imageOnly
        deleteButton.bezelStyle = .toolbar
        deleteButton.toolTip = deletion
        deleteButton.setAccessibilityLabel(deletion)
        deleteButton.target = self
        deleteButton.action = #selector(deleteComment)
        deleteButton.isHidden = true

        resolveButton.title = reviewString(draft.resolved ? "Reopen" : "Resolve")
        resolveButton.bezelStyle = .push
        resolveButton.image = NSImage(
            systemSymbolName: draft.resolved ? "arrow.uturn.backward" : "checkmark.circle",
            accessibilityDescription: nil)
        resolveButton.imagePosition = .imageLeading
        resolveButton.target = self
        resolveButton.action = #selector(toggleResolved)
        resolveButton.isHidden = true

        let buttons = NSStackView(views: [deleteButton, resolveButton, NSView(), cancelButton, saveButton])
        buttons.spacing = 8
        for child in [quote, revision, purpose, hint, scroll, buttons] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            quote.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            quote.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            quote.trailingAnchor.constraint(equalTo: revision.leadingAnchor, constant: -8),
            revision.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            revision.firstBaselineAnchor.constraint(equalTo: quote.firstBaselineAnchor),
            purpose.topAnchor.constraint(equalTo: quote.bottomAnchor, constant: 10),
            purpose.leadingAnchor.constraint(equalTo: quote.leadingAnchor),
            purpose.trailingAnchor.constraint(equalTo: revision.trailingAnchor),
            hint.topAnchor.constraint(equalTo: purpose.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: quote.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: purpose.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: quote.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: purpose.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: quote.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: purpose.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        panel.initialFirstResponder = input
        updateControls()
    }

    private var intent: ReviewIntent {
        let options = ReviewIntent.allCases
        return options.indices.contains(purpose.selectedSegment) ? options[purpose.selectedSegment] : .note
    }

    var hasChanges: Bool {
        if draft.comment.isEmpty { return !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return input.string != draft.comment || intent != draft.intent
    }

    private func updateControls() {
        if intent == .note {
            hint.stringValue = intent.hint
        } else if draft.resolved {
            hint.stringValue = composerString("Resolved. Reopen to include it in a review.")
        } else {
            hint.stringValue = composerString("Included in your review. Nothing is sent on save.")
        }
        purpose.setAccessibilityHelp(intent.hint)
        input.prompt = intent.prompt
        input.setAccessibilityHelp(hint.stringValue)
        updateActions()
    }

    private func updateActions() {
        let changed = hasChanges
        saveButton.isEnabled =
            !reviewingRewrite && changed && !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        resolveButton.isEnabled = !reviewingRewrite && !changed
        deleteButton.isEnabled = !reviewingRewrite
        cancelButton.isEnabled = !reviewingRewrite
        purpose.isEnabled = !reviewingRewrite
        resolveButton.toolTip = changed ? composerString("Save your edits first.") : resolveButton.title
    }

    @objc private func changeIntent() {
        updateControls()
        focus()
    }

    func present(on parent: NSWindow, anchor: (view: NSView, rect: NSRect)? = nil, didClose: @escaping () -> Void) {
        guard !isPresented, let root = panel.contentView else { return }
        host = parent
        self.didClose = didClose
        if let anchor, anchor.view.window === parent, parent.isVisible,
            anchor.rect.intersects(anchor.view.visibleRect), !anchor.view.isHiddenOrHasHiddenAncestor
        {
            let controller = NSViewController()
            panel.contentView = nil
            controller.view = root
            controller.preferredContentSize = root.frame.size
            popover.contentViewController = controller
            popover.contentSize = root.frame.size
            popover.behavior = .transient
            popover.delegate = self
            popover.animates = false
            popover.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
            if !popover.isShown {
                popover.contentViewController = nil
                panel.contentView = root
            }
        }
        if !popover.isShown {
            parent.beginSheet(panel) { [weak self] _ in self?.finish() }
        }
        input.setSelectedRange(NSRange(location: input.string.utf16.count, length: 0))
        focus()
    }

    func focus() {
        guard isPresented, !confirming, let editor = input.window else { return }
        editor.makeKey()
        editor.makeFirstResponder(input)
    }

    func textDidChange(_ notification: Notification) {
        input.needsDisplay = true
        updateActions()
    }

    // AppKit inserts provisional suggestions into the live text storage.
    // Wait for the user to finish reviewing them before saving or closing.
    func textViewWritingToolsWillBegin(_ textView: NSTextView) {
        reviewingRewrite = true
        updateActions()
    }

    func textViewWritingToolsDidEnd(_ textView: NSTextView) {
        reviewingRewrite = false
        input.needsDisplay = true
        updateActions()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !reviewingRewrite, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        cancelComment()
        return true
    }

    @objc private func saveComment() {
        guard saveButton.isEnabled, !confirming, save(input.string, intent) else { return }
        dismiss()
    }

    @objc private func toggleResolved() {
        guard !reviewingRewrite, !confirming, !hasChanges, onToggleResolved?() == true else { return }
        dismiss()
    }

    @objc private func deleteComment() {
        guard !reviewingRewrite, let onDelete else { return }
        confirm(Self.deleteAlert(draft), commit: onDelete)
    }

    static func confirmDelete(_ note: ReviewNote, on parent: NSWindow, confirmed: @escaping () -> Void) {
        deleteAlert(note).beginSheetModal(for: parent) { result in
            if result == .alertSecondButtonReturn { confirmed() }
        }
    }

    static func deleteAlert(_ note: ReviewNote) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = composerString(note.comment.isEmpty ? "Delete this highlight?" : "Delete this comment?")
        let selection = note.comment.isEmpty ? note.anchor.quote : note.comment
        alert.informativeText = String(selection.prefix(180)) + (selection.count > 180 ? "…" : "")
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: composerString("Delete")).hasDestructiveAction = true
        return alert
    }

    private func confirm(_ alert: NSAlert, commit: @escaping () -> Bool) {
        guard !confirming, let parent = panel.sheetParent == nil ? host : panel, parent.attachedSheet == nil else {
            return
        }
        confirming = true
        alert.beginSheetModal(for: parent) { [weak self] result in
            guard let self else { return }
            confirming = false
            if result == .alertSecondButtonReturn, commit() { dismiss() } else { focus() }
        }
    }

    @objc private func cancelComment() { _ = requestClose() }

    @discardableResult
    func requestClose() -> Bool {
        guard !reviewingRewrite, !confirming else { return false }
        if hasChanges {
            confirmDiscard()
            return false
        }
        dismiss()
        return true
    }

    private func confirmDiscard() {
        guard !confirming else { return }
        let alert = NSAlert()
        alert.messageText = composerString("Discard your edits?")
        alert.informativeText = composerString("Your changes to this comment haven’t been saved.")
        alert.addButton(withTitle: composerString("Keep Editing")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: composerString("Discard")).hasDestructiveAction = true
        confirm(alert) { true }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        guard !reviewingRewrite, !confirming else { return false }
        if hasChanges {
            confirmDiscard()
            return false
        }
        return true
    }

    func popoverDidClose(_ notification: Notification) { finish() }

    func dismiss() {
        if popover.isShown {
            popover.close()
        } else if let parent = panel.sheetParent {
            parent.endSheet(panel)
        } else {
            finish()
        }
    }

    private func finish() {
        let completion = didClose
        didClose = nil
        completion?()
    }
}
