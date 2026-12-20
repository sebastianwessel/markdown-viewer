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
        let sheet = InsertSheet(kind, url: url, selection: selection)
        window.beginSheet(sheet.panel) { result in
            if result == .OK, let source = sheet.output { insert(source) }
        }
    }
}

@MainActor
final class InsertSheet: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    let kind: MarkdownInsertController.Kind
    let document: URL?
    let form = NSStackView()
    let confirm = NSButton()
    let hint = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator.smallSpinner()
    let address = NSTextField()
    let label = NSTextField()
    let linkTitle = NSTextField()
    private var originalLink: MarkdownInsertLink?
    let preview = NSImageView()
    let code = NSTextView()
    var grid: InsertTableGrid?
    var templates: [String] = []
    var currentTemplate = 0
    var rendering: Task<Void, Never>?
    var output: String?

    init(_ kind: MarkdownInsertController.Kind, url: URL?, selection: String) {
        self.kind = kind
        document = url
        super.init()
        let selected = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = NSTextField(labelWithString: insertString(kind.rawValue))
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        panel.title = title.stringValue
        panel.isReleasedWhenClosed = false
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        let width: CGFloat = kind == .mermaid ? 704 : (kind == .table ? 586 : 486)
        form.widthAnchor.constraint(equalToConstant: width + 40).isActive = true
        form.addArrangedSubview(title)
        let editing: Bool
        switch kind {
        case .table:
            let source = MarkdownInsertTable.selected(selected)
            let table = InsertTableGrid(table: source, selection: selected)
            grid = table
            form.addArrangedSubview(table.controls)
            add(table.scroll)
            panel.initialFirstResponder = table.firstField
            editing = source != nil
        case .mermaid:
            let body = MarkdownInsertDiagram.selected(selected)
            setUpDiagram(body ?? selected)
            editing = body != nil
        case .image, .link:
            let link = MarkdownInsertLink.selected(selected, image: kind == .image)
            setUpLink(link, selection: selected)
            editing = link != nil
        }

        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let feedback = NSStackView(views: [progress, hint])
        feedback.heightAnchor.constraint(equalToConstant: 18).isActive = true
        add(feedback)

        let cancel = NSButton(title: insertString("Cancel"), target: self, action: #selector(dismiss))
        cancel.keyEquivalent = "\u{1b}"
        confirm.title = insertString(editing ? "Apply" : "Insert")
        confirm.bezelStyle = .push
        confirm.target = self
        confirm.action = #selector(submit)
        confirm.keyEquivalent = "\r"
        if kind == .mermaid || kind == .table {
            confirm.keyEquivalentModifierMask = [.command]
            confirm.toolTip = confirm.title + " (⌘↩)"
        }
        let footer = NSStackView(views: [NSView(), cancel, confirm])
        footer.spacing = 8
        add(footer)
        panel.contentView = form
        panel.setContentSize(form.fittingSize)
        update()
    }

    private func add(_ view: NSView) {
        form.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -40).isActive = true
    }

    private func setUpLink(_ link: MarkdownInsertLink?, selection: String) {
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
        form.addArrangedSubview(NSTextField(labelWithString: labelText))
        add(label)
        form.addArrangedSubview(NSTextField(labelWithString: addressText))
        let browse = NSButton(title: insertString("Choose…"), target: self, action: #selector(choose))
        browse.isEnabled = document != nil
        browse.toolTip = insertString(document == nil ? "Save the document to choose a file." : "Choose a local file")
        add(NSStackView(views: [address, browse]))
        form.addArrangedSubview(NSTextField(labelWithString: titleText))
        add(linkTitle)
        if image {
            preview.imageScaling = .scaleProportionallyDown
            preview.heightAnchor.constraint(equalToConstant: 126).isActive = true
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
            guard let path = MarkdownInsertLink.relativePath(of: file, from: document) else {
                hint.stringValue = picker.message
                return
            }
            address.stringValue = path
            update()
            panel.makeFirstResponder(label)
        }
    }

    private func setUpDiagram(_ selection: String) {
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
        let row = NSStackView(views: [NSTextField(labelWithString: insertString("Template")), menu])
        form.addArrangedSubview(row)
        let scroll = code.makeDraftScrollView()
        if #available(macOS 15, *) { code.writingToolsBehavior = .none }
        code.isAutomaticTextReplacementEnabled = false
        code.isContinuousSpellCheckingEnabled = false
        code.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        code.string = templates[0]
        code.delegate = self
        code.setAccessibilityLabel(insertString("Mermaid Source"))
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.setAccessibilityLabel(insertString("Diagram Preview"))
        let split = NSStackView(views: [scroll, preview])
        split.distribution = .fillEqually
        split.spacing = 12
        split.heightAnchor.constraint(equalToConstant: 260).isActive = true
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

    private func update() {
        rendering?.cancel()
        progress.indicate(nil)
        preview.image = nil
        hint.toolTip = nil
        confirm.isEnabled = source != nil
        if kind == .table {
            hint.stringValue = insertString("Tab moves between cells. Press ⌘↩ to finish.")
            return
        }
        if kind == .mermaid {
            guard confirm.isEnabled else {
                hint.stringValue = insertString("Enter Mermaid source without code fences.")
                return
            }
            schedulePreview()
            return
        }
        guard let url = MarkdownInsertLink.destination(address.stringValue, image: kind == .image) else {
            hint.stringValue = insertString(
                !address.stringValue.isEmpty
                    ? "Enter a valid address or relative path."
                    : document == nil ? "Save the document to choose a file." : "Choose a file or enter an address.")
            return
        }
        if kind == .link {
            hint.stringValue = url.absoluteString
        } else if url.scheme != nil {
            hint.stringValue = insertString("Remote images aren’t downloaded for this preview.")
        } else if document != nil {
            schedulePreview(url)
        } else {
            hint.stringValue = insertString("Save the document to preview a relative path.")
        }
    }

    private func schedulePreview(_ url: URL? = nil) {
        hint.stringValue = insertString("Rendering…")
        progress.indicate(hint.stringValue)
        rendering = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            guard let self else { return }
            if let url, let document {
                preview.image = MarkdownInsertPreview.image(url, below: document.deletingLastPathComponent())
                hint.stringValue = insertString(
                    preview.image == nil
                        ? "No local preview. Check the image path." : "Path relative to this document.")
            } else {
                let result = MarkdownInsertPreview.diagram(code.string, appearance: panel.effectiveAppearance)
                preview.image = result.image
                hint.stringValue = result.diagnostic ?? insertString("Press ⌘↩ to finish.")
                hint.toolTip = result.diagnostic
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
