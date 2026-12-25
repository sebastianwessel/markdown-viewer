import AppKit
import ReaderRendering
import UniformTypeIdentifiers

func insertString(_ key: String) -> String {
    localized(key, table: "MarkdownInsert")
}

@MainActor
enum MarkdownInsertController {
    enum Kind: String {
        case table = "Table"
        case mermaid = "Mermaid Diagram"
        case link = "Link"
        case image = "Image"
    }

    static func present(
        _ kind: Kind, in window: NSWindow, url: URL?, selection: String, insert: @escaping (String) -> Void
    ) {
        guard window.attachedSheet == nil else { return }
        let sheet = InsertSheet(kind, url: url, selection: selection, available: window.contentLayoutRect.size)
        window.beginSheet(sheet.panel) { result in
            if result == .OK, let source = sheet.output { insert(source) }
        }
    }
}

@MainActor
final class InsertSheet: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    final class Preview: NSImageView {
        var refreshDiagram: (() -> Void)?

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            // Mermaid uses a theme-specific PDF. Local images retain their
            // original colors, and pending renders use the latest appearance.
            if image != nil { refreshDiagram?() }
        }
    }

    let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    let kind: MarkdownInsertController.Kind
    let document: URL?
    let form = NSStackView()
    let confirm = NSButton()
    let hint = NSTextField(wrappingLabelWithString: "")
    let warningIcon = NSImageView()
    private var submitTitle = ""
    private let progress = NSProgressIndicator.smallSpinner()
    let address = NSTextField()
    let label = NSTextField()
    let linkTitle = NSTextField()
    private var originalLink: MarkdownInsertLink?
    let preview = Preview()
    let code = NSTextView()
    var grid: InsertTableGrid?
    var templates: [String] = []
    var currentTemplate = 0
    var rendering: Task<Void, Never>?
    var output: String?

    init(
        _ kind: MarkdownInsertController.Kind, url: URL?, selection: String,
        available: NSSize = NSSize(width: 800, height: 600)
    ) {
        self.kind = kind
        document = url
        super.init()
        let selected = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = NSTextField(labelWithString: insertString(kind.rawValue))
        title.font = ReviewSheetLayout.headingFont
        panel.title = title.stringValue
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = ReaderChrome.inset
        form.edgeInsets = ReviewSheetLayout.insets
        let preferredWidth: CGFloat = kind == .mermaid ? 744 : (kind == .table ? 626 : 548)
        let width = min(preferredWidth, max(480, available.width - 32))
        form.widthAnchor.constraint(equalToConstant: width).isActive = true
        let heading = NSStackView(views: [title, NSView()])
        heading.spacing = ReaderChrome.gap
        add(heading)
        let bodyHeight = max(136, available.height - 164)
        let editing: Bool
        switch kind {
        case .table:
            let source = MarkdownInsertTable.selected(selected)
            let table = InsertTableGrid(table: source, selection: selected)
            table.onDimensionsChanged = { [weak self] in self?.updateTableHint() }
            grid = table
            heading.addArrangedSubview(table.controls)
            table.scroll.heightAnchor.constraint(equalToConstant: min(table.preferredHeight, bodyHeight)).isActive =
                true
            add(table.scroll)
            panel.initialFirstResponder = table.firstField
            editing = source != nil
        case .mermaid:
            let body = MarkdownInsertDiagram.selected(selected)
            setUpDiagram(body ?? selected, heading: heading, height: min(260, bodyHeight))
            editing = body != nil
        case .image, .link:
            let link = MarkdownInsertLink.selected(selected, image: kind == .image)
            setUpLink(link, selection: selected, height: min(126, max(56, available.height - 262)))
            editing = link != nil
        }

        let hintFont = NSFont.preferredFont(forTextStyle: .callout)
        hint.font = hintFont
        hint.maximumNumberOfLines = 2
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let cancel = NSButton(title: insertString("Cancel"), target: self, action: #selector(dismiss))
        cancel.keyEquivalent = "\u{1b}"
        submitTitle = insertString(editing ? "Apply" : "Insert")
        confirm.title = submitTitle
        confirm.bezelStyle = .push
        confirm.target = self
        confirm.action = #selector(submit)
        confirm.keyEquivalent = "\r"
        if kind == .mermaid || kind == .table {
            confirm.keyEquivalentModifierMask = [.command]
            confirm.toolTip = confirm.title + " (⌘↩)"
        }
        // Reserve room on the row, so one-line messages stay centered beside the buttons.
        warningIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        warningIcon.contentTintColor = .systemOrange
        warningIcon.setAccessibilityElement(false)
        warningIcon.isHidden = true
        let footer = ReviewSheetLayout.footer(leading: [progress, warningIcon, hint], cancel: cancel, primary: confirm)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: hintFont)
        footer.heightAnchor.constraint(greaterThanOrEqualToConstant: lineHeight * CGFloat(hint.maximumNumberOfLines))
            .isActive = true
        add(footer)
        panel.contentView = form
        panel.setContentSize(form.fittingSize)
        update()
    }

    private func add(_ view: NSView) {
        form.addArrangedSubview(view)
        let margin = form.edgeInsets.left + form.edgeInsets.right
        view.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -margin).isActive = true
    }

    private func setUpLink(_ link: MarkdownInsertLink?, selection: String, height: CGFloat) {
        let image = kind == .image
        let isAddress = ["https://", "http://", "mailto:", "#"].contains { selection.hasPrefix($0) }
        originalLink = link
        linkTitle.stringValue = link?.title ?? ""
        let titleText = insertString("Title (optional)")
        address.stringValue = link?.address ?? (isAddress ? selection : "")
        label.stringValue = link?.label ?? (isAddress ? "" : selection)
        let labelText = insertString(image ? "Alternative Text" : "Link Text")
        let addressText = insertString(image ? "Image Location" : "Destination")
        address.placeholderString = insertString(
            image ? "images/photo.png or https://…" : "https://…, #heading or guide.md")
        label.placeholderString = insertString(image ? "Describe the image" : "Use the destination as text")
        for (field, name) in [(label, labelText), (address, addressText), (linkTitle, titleText)] {
            field.setAccessibilityLabel(name)
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingMiddle
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.delegate = self
        }
        let browse = NSButton(title: insertString("Choose…"), target: self, action: #selector(choose))
        browse.isEnabled = document != nil
        browse.toolTip = insertString(document == nil ? "Save the document to choose a file." : "Choose a local file")
        browse.setContentCompressionResistancePriority(.required, for: .horizontal)
        let destination = NSStackView(views: [address, browse])
        destination.spacing = ReaderChrome.gap
        let fields = NSGridView(views: [
            [NSTextField(labelWithString: labelText), label],
            [NSTextField(labelWithString: addressText), destination],
            [NSTextField(labelWithString: titleText), linkTitle],
        ])
        fields.columnSpacing = ReaderChrome.gap
        fields.rowSpacing = ReaderChrome.gap
        fields.column(at: 0).xPlacement = .trailing
        fields.column(at: 1).xPlacement = .fill
        fields.yPlacement = .center
        add(fields)
        if image, document != nil {
            preview.imageScaling = .scaleProportionallyDown
            preview.heightAnchor.constraint(equalToConstant: height).isActive = true
            preview.setAccessibilityLabel(insertString("Image Preview"))
            add(preview)
        }
        panel.initialFirstResponder = isAddress ? label : address
    }

    @objc private func choose() {
        guard let document else { return }
        let picker = NSOpenPanel()
        picker.directoryURL = document.deletingLastPathComponent()
        picker.allowedContentTypes = kind == .image ? [.image] : ReaderView.markdownContentTypes
        picker.message = insertString("Choose a file inside the document folder.")
        picker.beginSheetModal(for: panel) { [weak self] result in
            guard let self, result == .OK, let file = picker.url else { return }
            selectFile(file)
        }
    }

    func selectFile(_ file: URL) {
        guard let document else { return }
        let path = MarkdownInsertLink.relativePath(of: file, from: document)
        address.stringValue = path ?? ""
        update()
        if path == nil {
            showHint(insertString("Choose a file inside the document folder."), warning: true)
        }
        panel.makeFirstResponder(path == nil ? address : label)
    }

    private func setUpDiagram(_ selection: String, heading: NSStackView, height: CGFloat) {
        let menu = NSPopUpButton()
        menu.setAccessibilityLabel(insertString("Template"))
        if !selection.isEmpty {
            menu.addItem(withTitle: insertString("Selection"))
            templates.append(selection)
        }
        for name in ["Flowchart", "Sequence", "State"] {
            menu.addItem(withTitle: insertString(name))
            templates.append(insertString(name + " Example"))
        }
        menu.target = self
        menu.action = #selector(selectTemplate)
        heading.addArrangedSubview(NSTextField(labelWithString: insertString("Template")))
        heading.addArrangedSubview(menu)
        let scroll = code.makeReviewScrollView()
        code.writingToolsBehavior = .none
        code.isAutomaticTextReplacementEnabled = false
        code.isContinuousSpellCheckingEnabled = false
        code.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        code.string = templates[0]
        code.delegate = self
        code.setAccessibilityLabel(insertString("Mermaid Source"))
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.setAccessibilityLabel(insertString("Diagram Preview"))
        preview.refreshDiagram = { [weak self] in self?.update() }
        let split = NSStackView(views: [scroll, preview])
        split.distribution = .fillEqually
        split.spacing = ReaderChrome.inset
        split.heightAnchor.constraint(equalToConstant: height).isActive = true
        scroll.heightAnchor.constraint(equalTo: split.heightAnchor).isActive = true
        preview.heightAnchor.constraint(equalTo: split.heightAnchor).isActive = true
        add(split)
        panel.initialFirstResponder = code
    }

    @objc private func selectTemplate(_ menu: NSPopUpButton) {
        templates[currentTemplate] = code.string
        currentTemplate = menu.indexOfSelectedItem
        code.string = templates[currentTemplate]
        code.undoManager?.removeAllActions()
        panel.makeFirstResponder(code)
        update()
    }

    private var source: String? {
        switch kind {
        case .link, .image:
            var link = originalLink ?? MarkdownInsertLink(label: "", address: "", image: kind == .image)
            link.label = label.stringValue
            link.address = address.stringValue
            link.title = linkTitle.stringValue
            return link.markdown
        case .mermaid: return MarkdownInsertDiagram.markdown(code.string)
        case .table: return grid?.source.markdown
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === address { update() }
    }

    func textDidChange(_ notification: Notification) { update() }

    private func showHint(_ message: String, warning: Bool = false) {
        warningIcon.isHidden = !warning
        hint.stringValue = message
        hint.toolTip = message.isEmpty ? nil : message
        hint.textColor = warning ? .labelColor : .secondaryLabelColor
    }

    private func updateTableHint() {
        let removesContent = grid?.removesContent == true
        if confirm.hasDestructiveAction != removesContent {
            confirm.hasDestructiveAction = removesContent
            if removesContent {
                confirm.attributedTitle = NSAttributedString(
                    string: insertString("Remove Cells"), attributes: [.foregroundColor: NSColor.systemRed])
            } else {
                confirm.title = submitTitle
            }
        }
        confirm.toolTip = confirm.title + " (⌘↩)"
        showHint(
            insertString(
                removesContent ? "Expand the table to keep hidden text." : "Tab for next cell · ⌘↩ to finish"),
            warning: removesContent)
        confirm.setAccessibilityHelp(removesContent ? hint.stringValue : nil)
    }

    private func update() {
        rendering?.cancel()
        progress.indicate(nil)
        preview.image = nil
        confirm.isEnabled = source != nil
        if kind == .table {
            updateTableHint()
            return
        }
        if kind == .mermaid {
            guard confirm.isEnabled else {
                showHint(insertString("Enter Mermaid source without code fences."), warning: true)
                return
            }
            schedulePreview()
            return
        }
        guard let url = MarkdownInsertLink.destination(address.stringValue, image: kind == .image) else {
            let message =
                !address.stringValue.isEmpty
                ? "Enter a valid address or relative path."
                : document == nil ? "Save the document to choose a file." : "Choose a file or enter an address."
            showHint(insertString(message), warning: !address.stringValue.isEmpty)
            return
        }
        if kind == .link {
            if url.absoluteString != address.stringValue {
                showHint(url.absoluteString)
            } else if url.scheme == nil, !url.path.isEmpty {
                showHint(insertString("Path relative to this document."))
            } else {
                showHint("")
            }
        } else if url.scheme != nil {
            showHint(insertString("Remote images aren’t downloaded for this preview."))
        } else if document != nil {
            schedulePreview(url)
        } else {
            showHint(insertString("Save the document to preview a relative path."))
        }
    }

    private func schedulePreview(_ url: URL? = nil) {
        showHint(insertString("Rendering…"))
        progress.indicate(hint.stringValue)
        rendering = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if let url, let document {
                preview.image = MarkdownInsertPreview.image(url, below: document.deletingLastPathComponent())
                let message =
                    preview.image == nil ? "No local preview. Check the image path." : "Path relative to this document."
                showHint(insertString(message), warning: preview.image == nil)
            } else {
                let result = MarkdownInsertPreview.diagram(code.string, appearance: panel.effectiveAppearance)
                preview.image = result.image
                showHint(result.diagnostic ?? insertString("Press ⌘↩ to finish."), warning: result.diagnostic != nil)
            }
            progress.indicate(nil)
        }
    }

    @objc private func dismiss() {
        rendering?.cancel()
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    @objc private func submit() {
        guard panel.makeFirstResponder(nil), let source else { return }
        rendering?.cancel()
        output = source
        panel.sheetParent?.endSheet(panel, returnCode: .OK)
    }
}
