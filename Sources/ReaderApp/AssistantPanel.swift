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
    let preview = NSButton()
    let reset = NSButton()
    let refresh = NSButton()
    let progress = NSProgressIndicator.smallSpinner()
    let body = NSView()
    let modes = NSSegmentedControl()
    let scopeMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let progressLabel = NSTextField(labelWithString: "")
    private var detailView: NSView?

    func display(_ view: NSView?) {
        guard view !== detailView else { return }
        detailView?.removeFromSuperview()
        detailView = view
        if let view { pin(view, in: body) }
    }

    let welcome = NSStackView()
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
        let header = NSStackView()
        source.setAccessibilityLabel(assistantString("Context"))
        source.controlSize = .small
        // A long context title must not displace the provider or the inspector divider.
        source.cell?.lineBreakMode = .byTruncatingTail
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let footer = NSStackView()
        providers.setAccessibilityLabel(assistantString("Assistant"))
        providers.controlSize = .small
        header.spacing = 4
        symbol(sharing, "lock", "Sharing")
        sharing.isEnabled = false
        symbol(refresh, "arrow.clockwise", "Rescan")
        symbol(preview, "eye", "Preview prompt")
        preview.setButtonType(.toggle)
        symbol(reset, "square.and.pencil", "New Chat")
        for control in [providers, sharing, refresh, NSView(), source, preview, reset] {
            header.addArrangedSubview(control)
        }
        footer.addArrangedSubview(progress)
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
        let editor = question.makeDraftScrollView()
        if #available(macOS 15, *) { question.writingToolsBehavior = .limited }
        question.isAutomaticTextReplacementEnabled = false
        question.placeholder = assistantString("Ask a question")
        question.setAccessibilityLabel(question.placeholder)
        editor.heightAnchor.constraint(equalToConstant: 58).isActive = true
        for key in ["Summarize", "Find Issues", "Explain"] {
            let item = NSButton(title: assistantString(key), target: nil, action: nil)
            item.controlSize = .small
            item.tag = suggestions.arrangedSubviews.count
            if item.tag == 0 { item.bezelColor = .controlAccentColor }
            item.lineBreakMode = .byTruncatingTail
            item.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            suggestions.addArrangedSubview(item)
        }
        scopeMenu.controlSize = .small
        scopeMenu.bezelStyle = .accessoryBarAction
        scopeMenu.setAccessibilityLabel(assistantString("Add context"))
        scopeMenu.toolTip = assistantString("Add context")
        scopeMenu.addItem(withTitle: "")
        scopeMenu.item(at: 0)?.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
        scopeMenu.isHidden = true
        modes.trackingMode = .selectOne
        modes.controlSize = .small
        modes.segmentDistribution = .fillEqually
        modes.setAccessibilityLabel(assistantString("Assistant"))
        modes.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let navigation = NSStackView(views: [modes, scopeMenu])
        navigation.spacing = 4
        progressLabel.font = .systemFont(ofSize: 11, weight: .medium)
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.lineBreakMode = .byTruncatingTail
        progressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        for view in [icon, heading, detail] { welcome.addArrangedSubview(view) }
        welcome.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(welcome)
        NSLayoutConstraint.activate([
            welcome.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            welcome.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            welcome.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -24),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])
        let divider = NSBox()
        divider.boxType = .separator
        let stack = NSStackView(views: [header, divider, navigation, progressLabel, body, suggestions, editor, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        pin(stack, in: root, inset: 12)
        for row in [header, divider, navigation, progressLabel, body, editor, footer] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        suggestions.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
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
        button.controlSize = .small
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
