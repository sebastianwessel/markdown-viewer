import AppKit

@MainActor
final class AssistantQuestion: NSTextView {
    var placeholder = assistantString("Ask a question") {
        didSet { if placeholder != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, isEditable else { return }
        let start = NSPoint(
            x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
        (placeholder as NSString).draw(
            at: start,
            withAttributes: [
                .foregroundColor: NSColor.placeholderTextColor, .font: font ?? NSFont.systemFont(ofSize: 14),
            ])
    }
}

/// Native controls shared by the chat window and sandboxed prompt preview.
@MainActor
final class AssistantPanel: NSPanel {
    let source = NSPopUpButton()
    let transcript = AssistantTranscript(frame: .zero)
    let question = AssistantQuestion()
    let status = NSTextField(wrappingLabelWithString: "")
    let submit = NSButton()
    let suggestions = NSStackView()
    #if !APP_STORE
        let providers = NSPopUpButton()
        let forget = NSButton()
        let preview = NSButton()
        let reset = NSButton()
        let refresh = NSButton()
        let progress = NSProgressIndicator()
        let welcome = NSStackView()
        let heading = NSTextField(labelWithString: "")
        let detail = NSTextField(wrappingLabelWithString: "")
    #endif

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
        let header = NSStackView()
        source.setAccessibilityLabel(assistantString("Context"))
        source.controlSize = .small
        let footer = NSStackView()
        #if !APP_STORE
            providers.setAccessibilityLabel(assistantString("Assistant"))
            providers.controlSize = .small
            header.spacing = 4
            forget.bezelStyle = .inline
            forget.controlSize = .small
            forget.image = NSImage(systemSymbolName: "lock.open", accessibilityDescription: nil)
            forget.imagePosition = .imageLeading
            forget.isHidden = true
            symbol(refresh, "arrow.clockwise", "Rescan")
            symbol(preview, "eye", "Preview prompt")
            preview.setButtonType(.toggle)
            symbol(reset, "square.and.pencil", "New Chat")
            for control in [providers, refresh, NSView(), source, preview, reset] {
                header.addArrangedSubview(control)
            }
            progress.style = .spinning
            progress.controlSize = .small
            progress.isDisplayedWhenStopped = false
            footer.addArrangedSubview(progress)
        #else
            header.addArrangedSubview(NSTextField(labelWithString: assistantString("Prompt preview")))
            header.addArrangedSubview(NSView())
            header.addArrangedSubview(source)
        #endif
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .vertical)
        footer.addArrangedSubview(status)
        footer.addArrangedSubview(NSView())
        submit.bezelStyle = .rounded
        submit.bezelColor = .controlAccentColor
        submit.setContentCompressionResistancePriority(.required, for: .horizontal)
        footer.addArrangedSubview(submit)
        let editor = NSScrollView()
        editor.hasVerticalScroller = true
        editor.autohidesScrollers = true
        editor.borderType = .noBorder
        editor.wantsLayer = true
        editor.layer?.cornerRadius = 11
        editor.layer?.borderWidth = 1
        editor.layer?.borderColor = NSColor.gray.withAlphaComponent(0.28).cgColor
        editor.layer?.masksToBounds = true
        question.isRichText = false
        question.isAutomaticQuoteSubstitutionEnabled = false
        question.isAutomaticDashSubstitutionEnabled = false
        question.isAutomaticTextReplacementEnabled = false
        question.font = .systemFont(ofSize: 14)
        question.isVerticallyResizable = true
        question.isHorizontallyResizable = false
        question.autoresizingMask = .width
        question.textContainer?.widthTracksTextView = true
        question.textContainerInset = NSSize(width: 6, height: 7)
        question.setAccessibilityLabel(assistantString("Ask a question"))
        editor.documentView = question
        editor.heightAnchor.constraint(equalToConstant: 72).isActive = true
        for key in ["Summarize", "Review", "Explain"] {
            let item = NSButton(title: assistantString(key), target: nil, action: nil)
            item.controlSize = .small
            item.tag = suggestions.arrangedSubviews.count
            suggestions.addArrangedSubview(item)
        }
        let body = NSView()
        pin(transcript, in: body)
        #if !APP_STORE
            welcome.orientation = .vertical
            welcome.alignment = .centerX
            welcome.spacing = 10
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: "bubble.left.and.text.bubble.right", accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: 30, weight: .regular)
            icon.contentTintColor = .controlAccentColor
            heading.font = .systemFont(ofSize: 17, weight: .semibold)
            detail.alignment = .center
            detail.textColor = .secondaryLabelColor
            detail.preferredMaxLayoutWidth = 308
            for view in [icon, heading, detail] { welcome.addArrangedSubview(view) }
            welcome.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(welcome)
            NSLayoutConstraint.activate([
                welcome.centerXAnchor.constraint(equalTo: body.centerXAnchor),
                welcome.centerYAnchor.constraint(equalTo: body.centerYAnchor),
                welcome.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -24),
                detail.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            ])
        #endif
        let divider = NSBox()
        divider.boxType = .separator
        let stack = NSStackView(views: [header, divider, body, suggestions, editor, footer])
        #if !APP_STORE
            stack.insertArrangedSubview(forget, at: 2)
        #endif
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        pin(stack, in: root, inset: 12)
        for row in [header, divider, body, editor, footer] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        setContentSize(NSSize(width: 468, height: 600))
        initialFirstResponder = question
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

    private func symbol(_ button: NSButton, _ name: String, _ key: String) {
        let title = assistantString(key)
        button.image = NSImage(systemSymbolName: name, accessibilityDescription: title)
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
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
