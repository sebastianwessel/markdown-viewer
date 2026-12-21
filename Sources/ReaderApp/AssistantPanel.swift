import AppKit

/// Native controls shared by the chat window and sandboxed prompt preview.
@MainActor
final class AssistantPanel: NSPanel {
    let source = NSPopUpButton()
    let transcript = AssistantTranscript(frame: .zero)
    let question = ReviewDraftTextView()
    let status = NSTextField(wrappingLabelWithString: "")
    let submit = NSButton()
    let suggestions = NSStackView()
    let providers = NSPopUpButton()
    let sharing = NSButton()
    let more = NSPopUpButton(frame: .zero, pullsDown: true)
    let preview = NSMenuItem(title: assistantString("Preview prompt"), action: nil, keyEquivalent: "")
    let reset = NSMenuItem(title: assistantString("New Chat"), action: nil, keyEquivalent: "")
    let refresh = NSMenuItem(title: assistantString("Rescan"), action: nil, keyEquivalent: "")
    let replyBanner = NSStackView()
    let replyTitle = NSTextField(wrappingLabelWithString: "")
    let replyFiles = NSButton()
    let replyCancel = NSButton()
    private let scopeLabel = NSTextField(labelWithString: "")
    let progress = NSProgressIndicator.smallSpinner()
    let body = NSView()
    let modes = NSPopUpButton()
    let scopeMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let previousFinding = NSButton()
    let nextFinding = NSButton()
    let progressLabel = NSTextField(labelWithString: "")
    private var detailView: NSView?

    func display(_ view: NSView?) {
        guard view !== detailView else { return }
        detailView?.removeFromSuperview()
        detailView = view
        if let view { pin(view, in: body) }
    }

    let welcome = NSStackView()
    let highlights = NSButton(title: assistantString("Browse offline highlights"), target: nil, action: nil)
    let heading = NSTextField(labelWithString: "")
    let detail = NSTextField(wrappingLabelWithString: "")

    init(document: URL) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: 600),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = assistantString("Ask Assistant") + " — " + document.lastPathComponent
        isReleasedWhenClosed = false
        isRestorable = false
        hidesOnDeactivate = false
        collectionBehavior = [.fullScreenAuxiliary]
        contentMinSize = NSSize(width: 428, height: 450)
        let root = NSView()
        contentView = root
        let header = makeHeader()
        let composer = makeComposer()
        configureMenu(modes, label: assistantString("Assistant"))
        modes.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        progressLabel.font = .preferredFont(forTextStyle: .callout)
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.lineBreakMode = .byTruncatingTail
        progressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        symbol(previousFinding, "chevron.left", overviewString("previous"))
        symbol(nextFinding, "chevron.right", overviewString("next"))
        previousFinding.isHidden = true
        nextFinding.isHidden = true
        let navigation = NSStackView(views: [modes, NSView(), progressLabel, previousFinding, nextFinding])
        navigation.spacing = 4
        status.font = .preferredFont(forTextStyle: .callout)
        status.textColor = .secondaryLabelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .vertical)
        status.isHidden = true
        body.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        pin(transcript, in: body)
        welcome.orientation = .vertical
        welcome.alignment = .centerX
        welcome.spacing = 10
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 30, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        detail.alignment = .center
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = 308
        highlights.bezelStyle = .accessoryBarAction
        highlights.isBordered = false
        highlights.contentTintColor = .controlAccentColor
        highlights.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        for view in [icon, heading, detail, highlights] { welcome.addArrangedSubview(view) }
        welcome.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(welcome)
        NSLayoutConstraint.activate([
            welcome.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            welcome.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            welcome.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -24),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])
        let stack = NSStackView(views: [header, navigation, body, composer, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        pin(stack, in: root, inset: 12)
        for row in stack.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        setContentSize(NSSize(width: 468, height: 600))
        initialFirstResponder = question
    }

    private func makeHeader() -> NSStackView {
        configureMenu(providers, label: assistantString("Assistant"))
        configureMenu(source, label: assistantString("Context"))
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        scopeLabel.textColor = .secondaryLabelColor
        scopeLabel.lineBreakMode = .byTruncatingTail
        scopeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        symbol(sharing, "lock", assistantString("Sharing"))
        sharing.isEnabled = false
        configureMenu(more, label: localized("More"), icon: "ellipsis.circle")
        more.menu?.autoenablesItems = false
        for (command, image) in [(preview, "eye"), (reset, "square.and.pencil"), (refresh, "arrow.clockwise")] {
            command.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
            more.menu?.addItem(command)
        }
        let header = NSStackView(views: [providers, sharing, NSView(), source, scopeLabel, more])
        header.spacing = 6
        return header
    }

    private func makeComposer() -> NSView {
        let editor = question.makeDraftScrollView()
        if #available(macOS 15, *) { question.writingToolsBehavior = .limited }
        question.isAutomaticTextReplacementEnabled = false
        question.placeholder = assistantString("Ask a question")
        question.setAccessibilityLabel(question.placeholder)
        question.textContainerInset = NSSize(width: 1, height: 4)
        question.drawsBackground = false
        editor.drawsBackground = false
        editor.borderType = .noBorder
        let font = question.font ?? .preferredFont(forTextStyle: .body)
        let line = font.ascender - font.descender + font.leading
        editor.heightAnchor.constraint(equalToConstant: 2 * ceil(line) + 8).isActive = true
        replyBanner.isHidden = true
        replyTitle.maximumNumberOfLines = 2
        replyTitle.cell?.truncatesLastVisibleLine = true
        replyTitle.font = .preferredFont(forTextStyle: .callout)
        replyTitle.textColor = .secondaryLabelColor
        replyTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        replyTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        replyFiles.bezelStyle = .rounded
        replyFiles.setContentCompressionResistancePriority(.required, for: .horizontal)
        symbol(replyCancel, "xmark.circle.fill", assistantString("Cancel"))
        for component in [replyTitle, replyFiles, replyCancel] { replyBanner.addArrangedSubview(component) }
        configureMenu(scopeMenu, label: assistantString("Add context"), icon: "plus.circle")
        scopeMenu.isHidden = true
        let primary = NSButton(title: assistantString("Summarize"), target: nil, action: nil)
        primary.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        primary.imagePosition = .imageLeading
        primary.lineBreakMode = .byTruncatingTail
        primary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        primary.isBordered = false
        primary.contentTintColor = .controlAccentColor
        primary.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        suggestions.addArrangedSubview(primary)
        submit.isBordered = false
        submit.symbolConfiguration = .init(pointSize: 24, weight: .medium)
        submit.contentTintColor = .controlAccentColor
        submit.widthAnchor.constraint(equalToConstant: 32).isActive = true
        submit.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let actions = NSStackView(views: [scopeMenu, suggestions, NSView(), progress, submit])
        actions.spacing = 6
        let contents = NSStackView(views: [replyBanner, editor, actions])
        contents.orientation = .vertical
        contents.spacing = 4
        contents.alignment = .leading
        for row in contents.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: contents.widthAnchor).isActive = true
        }
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 20
            let host = NSView()
            pin(contents, in: host, inset: 8)
            glass.contentView = host
            return glass
        }
        let material = NSVisualEffectView()
        material.blendingMode = .withinWindow
        material.material = .contentBackground
        material.wantsLayer = true
        material.layer?.cornerRadius = 16
        material.layer?.masksToBounds = true
        pin(contents, in: material, inset: 8)
        return material
    }

    func updateComposer() {
        let fixedScope = source.numberOfItems == 1
        source.isHidden = fixedScope
        scopeLabel.isHidden = !fixedScope
        scopeLabel.stringValue = source.titleOfSelectedItem ?? ""
        scopeLabel.toolTip = source.titleOfSelectedItem
        scopeLabel.setAccessibilityLabel(assistantString("Context"))
        status.isHidden = status.stringValue.isEmpty
        let icon: String
        switch submit.title {
        case assistantString("Stop"): icon = "stop.circle.fill"
        case assistantString("Copy Prompt"): icon = "doc.on.doc"
        default: icon = "arrow.up.circle.fill"
        }
        submit.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        submit.imagePosition = .imageOnly
        submit.toolTip = submit.title
        submit.setAccessibilityLabel(submit.title)
    }

    private func configureMenu(_ control: NSPopUpButton, label: String, icon: String? = nil) {
        control.isBordered = false
        control.setAccessibilityLabel(label)
        control.cell?.lineBreakMode = .byTruncatingTail
        control.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        if let icon {
            control.toolTip = label
            control.addItem(withTitle: "")
            control.item(at: 0)?.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
            control.imagePosition = .imageOnly
            (control.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
            control.widthAnchor.constraint(equalToConstant: 28).isActive = true
        }
    }

    private func pin(_ view: NSView, in parent: NSView, inset: CGFloat = 0) {
        view.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            view.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
        ])
    }

    private func symbol(_ button: NSButton, _ name: String, _ title: String) {
        button.image = NSImage(systemSymbolName: name, accessibilityDescription: title)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }

    func reveal(beside reader: NSWindow) {
        if parent == nil {
            if let screen = reader.screen?.visibleFrame {
                let left = reader.frame.minX - frame.width - 8
                let right = reader.frame.maxX + 8
                let x =
                    right + frame.width <= screen.maxX
                    ? right : (left >= screen.minX ? left : min(screen.maxX, reader.frame.maxX) - frame.width - 12)
                let y = min(screen.maxY, max(screen.minY + frame.height, reader.frame.maxY - 12))
                setFrameTopLeftPoint(NSPoint(x: max(screen.minX, x), y: y))
            }
            reader.addChildWindow(self, ordered: .above)
        }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(question)
    }
}
