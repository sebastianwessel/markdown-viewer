import AppKit
import ReaderRendering
import SwiftUI

/// Give each independent draft its own SwiftUI identity, even when two
/// consecutive drafts happen to have identical Markdown.
struct MarkdownComposer: NSViewRepresentable {
    @Binding var text: String
    let label: String
    var focused: Binding<Bool>? = nil
    var composing: Binding<Bool>? = nil
    var placeholder = ""
    var onMount: ((MarkdownComposerView) -> Void)? = nil
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> MarkdownComposerView {
        let view = MarkdownComposerView(label: label)
        onMount?(view)
        return view
    }

    func updateNSView(_ view: MarkdownComposerView, context: Context) {
        view.textView.setAccessibilityLabel(label)
        view.placeholder = placeholder
        view.onChange = { [binding = $text] in binding.wrappedValue = $0 }
        view.onComposingChange = { [composing] value in composing?.wrappedValue = value }
        view.synchronize(text)
        view.isEnabled = enabled
        view.textView.onFocusChange = { [focused] value in
            if let focused, focused.wrappedValue != value { focused.wrappedValue = value }
        }
        if let focused, focused.wrappedValue, enabled, view.window?.firstResponder !== view.textView {
            DispatchQueue.main.async { [weak view] in
                if focused.wrappedValue { view?.focus() }
            }
        }
    }

    static func dismantleNSView(_ view: MarkdownComposerView, coordinator: ()) {
        view.onChange = nil
        if view.isComposing, let notify = view.onComposingChange {
            DispatchQueue.main.async { notify(false) }
        }
        view.onComposingChange = nil
        view.textView.onFocusChange = nil
    }
}

/// A plain Markdown source buffer with Live and Source presentations.
/// The private undo manager and insertion token never follow the host window.
@MainActor
final class MarkdownComposerView: NSView, NSTextViewDelegate, NSMenuItemValidation {
    let textView = MarkdownWritingTextView(frame: .zero)
    let headingLabel = NSTextField(labelWithString: "")
    let modePicker = NSSegmentedControl()
    let commands = NSPopUpButton(frame: .zero, pullsDown: true)
    private let edits = UndoManager()
    private var labeledWidth: CGFloat = 0
    private var symbolMode = false
    private var revision = UUID()
    private var replacing = false
    private var rewriting = false
    private var published = ""
    weak var forwardingDelegate: NSTextViewDelegate?
    var onChange: ((String) -> Void)?
    var onComposingChange: ((Bool) -> Void)?
    private var wasComposing = false

    var string: String {
        get { textView.string }
        set {
            // An explicit assignment starts a fresh draft. This also handles two
            // different comments with byte-identical text.
            replacing = true
            revision = UUID()
            commitComposition()
            textView.breakUndoCoalescing()
            textView.string = newValue
            textView.setSelectedRange(NSRange())
            edits.removeAllActions()
            published = newValue
            replacing = false
            refresh()
            textView.scrollRangeToVisible(NSRange())
        }
    }

    var heading: String? {
        didSet {
            headingLabel.stringValue = heading ?? ""
            headingLabel.toolTip = heading
            adjustPicker(width: bounds.width)
        }
    }

    var placeholder: String {
        get { textView.emptyHint }
        set { if textView.emptyHint != newValue { textView.emptyHint = newValue } }
    }

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled { commitComposition() }
            textView.isEditable = isEnabled
            textView.isSelectable = true
            refresh()
        }
    }

    init(label: String) {
        super.init(frame: .zero)
        headingLabel.font = ReviewSheetLayout.headingFont
        headingLabel.lineBreakMode = .byTruncatingTail
        headingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headingLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        modePicker.segmentCount = 2
        modePicker.trackingMode = .selectOne
        modePicker.controlSize = .small
        modePicker.setAccessibilityLabel(writingString("mode"))
        for index in 0...1 {
            modePicker.setLabel(writingString(index == 0 ? "live" : "source"), forSegment: index)
            modePicker.setToolTip(writingString(index == 0 ? "liveHelp" : "sourceHelp") + " (⇧⌘R)", forSegment: index)
        }
        labeledWidth = modePicker.intrinsicContentSize.width
        modePicker.target = self
        modePicker.action = #selector(changeWritingStyle)
        configureCommands()

        let row = NSStackView(views: [headingLabel, modePicker, commands])
        row.spacing = ReaderChrome.gap
        row.alignment = .centerY
        row.setVisibilityPriority(.mustHold, for: modePicker)
        row.setVisibilityPriority(.mustHold, for: commands)
        let scroll = textView.makeReviewScrollView()
        textView.configureWriting()
        textView.movesBetweenFields = true
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.setAccessibilityLabel(label)
        textView.onInsert = { [weak self] kind, range in self?.insert(kind, replacing: range) }
        textView.delegate = self
        for child in [row, scroll] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
            child.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            child.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            scroll.topAnchor.constraint(equalTo: row.bottomAnchor, constant: ReaderChrome.gap),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            commands.widthAnchor.constraint(equalToConstant: 36),
        ])
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        for event in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(textDidChange(_:)), name: event, object: edits)
        }
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 152) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        adjustPicker(width: newSize.width)
    }

    private func adjustPicker(width: CGFloat) {
        guard width > 0, labeledWidth > 0 else { return }
        let titleWidth = min(96, max(0, headingLabel.intrinsicContentSize.width))
        let compact = width < labeledWidth + titleWidth + 36 + 2 * ReaderChrome.gap
        guard compact != symbolMode else { return }
        symbolMode = compact
        for index in 0...1 {
            let label = writingString(index == 0 ? "live" : "source")
            let symbol = index == 0 ? "textformat" : "chevron.left.forwardslash.chevron.right"
            let image = compact ? NSImage(systemSymbolName: symbol, accessibilityDescription: label) : nil
            modePicker.setLabel(image == nil ? label : "", forSegment: index)
            modePicker.setImage(image, forSegment: index)
        }
    }

    override func layout() {
        super.layout()
        textView.resizeWritingTables()
    }

    func focus() {
        guard isEnabled else { return }
        window?.makeFirstResponder(textView)
    }

    var isComposing: Bool { rewriting || textView.hasMarkedText() }

    /// Check only editors belonging to the sheet whose action was requested.
    /// A button can take focus before the input method has settled.
    static func readyForAction(in window: NSWindow) -> Bool {
        func ready(_ view: NSView) -> Bool {
            if view.isHidden { return true }
            if let composer = view as? MarkdownComposerView { return !composer.isComposing }
            return view.subviews.allSatisfy(ready)
        }
        return window.contentView.map(ready) ?? false
    }

    func commitComposition() {
        if textView.hasMarkedText() { textView.unmarkText() }
    }

    fileprivate func synchronize(_ value: String) {
        // Binding echoes must never overwrite marked text, reset selection,
        // or turn a local change into an external replacement.
        if !published.utf8.elementsEqual(value.utf8) { string = value }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { edits }

    func textDidChange(_ notification: Notification) {
        guard !replacing, !textView.styling else { return }
        refresh()
        forwardingDelegate?.textDidChange?(notification)
        guard !isComposing, !published.utf8.elementsEqual(string.utf8) else { return }
        published = string
        onChange?(published)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !replacing, !textView.styling else { return }
        refresh()
    }

    func textViewWritingToolsWillBegin(_ textView: NSTextView) {
        rewriting = true
        refresh()
        forwardingDelegate?.textViewWritingToolsWillBegin?(textView)
    }

    func textViewWritingToolsDidEnd(_ textView: NSTextView) {
        rewriting = false
        forwardingDelegate?.textViewWritingToolsDidEnd?(textView)
        textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        forwardingDelegate?.textView?(textView, doCommandBy: selector) ?? false
    }

    private var canAct: Bool {
        isEnabled && !isComposing && window?.attachedSheet == nil
    }

    private func refresh() {
        if !rewriting { textView.applyWritingStyle(.compact) }
        modePicker.selectedSegment = textView.live ? 0 : 1
        modePicker.isEnabled = isEnabled && !isComposing && !textView.largeDocument
        let help = textView.largeDocument ? writingString("largeDocument") : nil
        modePicker.toolTip = help
        modePicker.setAccessibilityHelp(help)
        commands.isEnabled = isEnabled && !isComposing && textView.selectedRanges.count == 1
        if isComposing != wasComposing {
            wasComposing = isComposing
            onComposingChange?(isComposing)
        }
    }

    @objc private func changeWritingStyle() {
        guard canAct, !textView.largeDocument, modePicker.selectedSegment >= 0 else {
            refresh()
            return
        }
        let position = PassagePosition.captureEditor(textView)
        textView.preferredLive = modePicker.selectedSegment == 0
        refresh()
        focus()
        position?.restoreEditor(textView)
    }

    private func configureCommands() {
        let title = writingString("commands")
        commands.isBordered = false
        commands.setAccessibilityLabel(title)
        commands.toolTip = title
        commands.addItem(withTitle: "")
        commands.item(at: 0)?.image = NSImage(systemSymbolName: "textformat", accessibilityDescription: title)
        guard let menu = commands.menu else { return }
        WritingWindow.addCommands(to: menu, target: self)
        // Command-Return belongs to the enclosing form. A task may still
        // be toggled through the menu or edited as ordinary Markdown.
        menu.items.first { $0.action == #selector(toggleTask(_:)) }?.keyEquivalent = ""
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard canAct, textView.selectedRanges.count == 1 else { return false }
        if item.action == #selector(toggleTask(_:)) {
            let task = textView.currentTask
            item.title = writingString(task?.checked == true ? "reopenTask" : "completeTask")
            return task != nil
        }
        guard let command = item.representedObject as? MarkdownWritingChooser.Command else { return false }
        return textView.validate(command, for: item)
    }

    @objc private func toggleTask(_ sender: NSMenuItem) {
        guard validateMenuItem(sender) else { return }
        focus()
        textView.toggleTask()
    }

    @objc func formatMarkdown(_ sender: NSMenuItem) {
        guard validateMenuItem(sender), let command = sender.representedObject as? MarkdownWritingChooser.Command
        else { return }
        focus()
        switch command {
        case .format(let style): textView.format(style)
        case .insert(let kind): insert(kind, replacing: nil)
        }
    }

    private func insert(_ kind: MarkdownInsertController.Kind, replacing range: NSRange?) {
        guard canAct, let window, textView.selectedRanges.count == 1 else { return }
        textView.presentInsert(kind, in: window, replacing: range) { [weak self, revision] in
            self?.revision == revision && self?.canAct == true
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            // A sibling composer can have an identically bound menu. Only
            // dispatch shortcuts to the field that owns the insertion point.
            guard window?.firstResponder === textView, canAct else { return false }
            if event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command, .shift],
                event.charactersIgnoringModifiers?.lowercased() == "r", !textView.largeDocument
            {
                modePicker.selectedSegment = textView.live ? 1 : 0
                changeWritingStyle()
                return true
            }
            if commands.menu?.performKeyEquivalent(with: event) == true { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}
