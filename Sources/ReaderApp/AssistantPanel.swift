import AppKit
import ReaderRendering

/// Let both the TextKit transcript and SwiftUI findings run behind the
/// composer. Its measured height changes with replies, notices and context.
private final class AssistantSurface: NSView {
    weak var panel: AssistantPanel?
    weak var body: NSView?
    weak var composer: NSView?

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.width != newSize.width
        super.setFrameSize(newSize)
        // The nested stack still has its previous width during a split resize.
        if changed { panel?.fitContext(in: newSize.width - 2 * (ReaderChrome.inset + ReaderChrome.gap)) }
    }

    override func layout() {
        super.layout()
        guard let body, let composer else { return }
        let bottom = composer.frame.maxY - body.frame.minY + ReaderChrome.gap
        guard bottom > 0, abs(body.additionalSafeAreaInsets.bottom - bottom) > 0.5 else { return }
        body.additionalSafeAreaInsets.bottom = bottom
    }
}

/// Native controls shared by the chat window and docked inspector.
@MainActor
final class AssistantPanel: NSPanel {
    // The owning reader supplies its document surface. Standalone assistants
    // continue to use their own content area.
    var onPresentBrief: ((NSView, @escaping () -> Void) -> Void)?
    var onDismissBrief: ((NSView) -> Void)?
    var onReviewPull: (() -> Void)?
    let source = NSPopUpButton()
    let suggestEdits = ReaderActionButton()
    let transcript = AssistantTranscript(frame: .zero)
    let question = AssistantRelatedDraft()
    let related = AssistantRelatedFiles()
    let reviewDisclosure = ReaderActionButton()
    let status = NSTextField(wrappingLabelWithString: "")
    let submit = ReaderActionButton()
    let suggestions = NSStackView()
    let providers = NSPopUpButton()
    #if !APP_STORE
        let modelPicker = AssistantModelPicker()
        let useLocal = NSButton()
        let setup = NSButton(title: assistantString("setup.button"), target: nil, action: nil)
    #endif
    let sharing = ReaderActionButton()
    let more = NSPopUpButton(frame: .zero, pullsDown: true)
    let reset = NSMenuItem(title: assistantString("New Chat"), action: nil, keyEquivalent: "")
    let recovery = NSButton()
    private let notice = NSStackView()
    private let composerRows = NSStackView()
    private let input = NSStackView()
    private let actions = NSStackView()
    private let contextRow = NSStackView(views: [NSView()])
    private var separatesContext = false
    private let minimumMenuWidth: CGFloat = 55
    private let submitSize: CGFloat = 32
    private let activitySpacer = NSView()
    private let welcomeIcon = NSImageView()
    private var noticeWidth: NSLayoutConstraint!
    private(set) var ready = false

    func setReady(_ value: Bool) { ready = value }
    let replyBanner = NSStackView()
    let replyTitle = NSTextField(wrappingLabelWithString: "")
    let replyFiles = NSButton()
    let replyCancel = ReaderActionButton()
    private let welcomeProgress = NSProgressIndicator.spinner(size: .regular)
    private let noticeProgress = NSProgressIndicator.smallSpinner()

    // Keep progress with the current work. The composer remains available
    // for Stop without moving views between TextKit and AppKit stacks.
    var progress: NSProgressIndicator {
        if transcript.progress.superview != nil { return transcript.progress }
        return welcome.isHidden ? noticeProgress : welcomeProgress
    }
    let body = NSView()
    let modes = NSPopUpButton()
    let scopeMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let previousFinding = ReaderActionButton()
    let nextFinding = ReaderActionButton()
    let progressLabel = NSTextField(labelWithString: "")
    private var detailView: NSView?
    private var pageWidth: NSLayoutConstraint!

    func display(_ view: NSView?) {
        guard view !== detailView else { return }
        detailView?.removeFromSuperview()
        detailView = view
        if let view { pin(view, in: body) }
    }

    let welcome = NSStackView()
    private let navigation = NSStackView()
    private let boundary = NSBox()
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
        let root = AssistantSurface()
        contentView = root
        configureMenus()
        let composer = makeComposer()
        configureMenu(modes, label: assistantString("Assistant view"))
        modes.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        pageWidth = modes.widthAnchor.constraint(equalToConstant: 120)
        pageWidth.isActive = true
        progressLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.lineBreakMode = .byTruncatingTail
        progressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        symbol(previousFinding, "chevron.left", overviewString("previous"))
        symbol(nextFinding, "chevron.right", overviewString("next"))
        previousFinding.isHidden = true
        nextFinding.isHidden = true
        progressLabel.alignment = .right
        reviewDisclosure.isHidden = true
        reviewDisclosure.imagePosition = .imageLeading
        reviewDisclosure.isBordered = false
        reviewDisclosure.lineBreakMode = .byTruncatingTail
        reviewDisclosure.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        reviewDisclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for item in [modes, reviewDisclosure, NSView(), progressLabel, previousFinding, nextFinding] {
            navigation.addArrangedSubview(item)
        }
        navigation.spacing = 4
        navigation.alignment = .centerY
        boundary.boxType = .separator
        status.font = .preferredFont(forTextStyle: .callout)
        status.textColor = .secondaryLabelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        status.isSelectable = true
        status.isHidden = true
        body.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        pin(transcript, in: body)
        welcome.orientation = .vertical
        welcome.alignment = .centerX
        welcome.spacing = ReaderChrome.gap
        welcomeIcon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        welcomeIcon.symbolConfiguration = .init(pointSize: 30, weight: .regular)
        welcomeIcon.contentTintColor = .controlAccentColor
        heading.font = .preferredFont(forTextStyle: .headline)
        detail.alignment = .center
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = 308
        for view in [welcomeIcon, welcomeProgress, heading, detail] { welcome.addArrangedSubview(view) }
        #if !APP_STORE
            setup.bezelStyle = .rounded
            setup.isHidden = true
            welcome.addArrangedSubview(setup)
        #endif
        welcome.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(welcome)
        NSLayoutConstraint.activate([
            welcome.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            welcome.centerYAnchor.constraint(equalTo: body.safeAreaLayoutGuide.centerYAnchor),
            welcome.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -24),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])
        let chrome = NSStackView(views: [navigation, boundary])
        chrome.orientation = .vertical
        chrome.alignment = .leading
        chrome.spacing = 4
        for row in chrome.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: chrome.widthAnchor).isActive = true
        }
        recovery.bezelStyle = .rounded
        recovery.setContentCompressionResistancePriority(.required, for: .horizontal)
        recovery.isHidden = true
        notice.alignment = .centerY
        notice.spacing = ReaderChrome.gap
        notice.addArrangedSubview(noticeProgress)
        notice.addArrangedSubview(status)
        #if APP_STORE
            notice.addArrangedSubview(recovery)
        #else
            useLocal.bezelStyle = .rounded
            useLocal.isHidden = true
            let remedies = NSStackView(views: [recovery, useLocal])
            remedies.orientation = .vertical
            remedies.alignment = .centerX
            remedies.spacing = 4
            notice.addArrangedSubview(remedies)
        #endif
        notice.isHidden = true
        root.panel = self
        root.body = body
        root.composer = composer
        for area in [chrome, body, composer] {
            area.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(area)
            area.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: ReaderChrome.inset).isActive = true
            area.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -ReaderChrome.inset).isActive = true
        }
        NSLayoutConstraint.activate([
            chrome.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            navigation.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            body.topAnchor.constraint(equalTo: chrome.bottomAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            composer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -ReaderChrome.inset),
        ])
        setContentSize(NSSize(width: 468, height: 600))
        initialFirstResponder = question
    }

    private func configureMenus() {
        configureMenu(providers, label: assistantString("Assistant"))
        configureMenu(source, label: assistantString("Context"))
        source.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        source.setContentHuggingPriority(.required, for: .horizontal)
        source.cell?.alignment = .right
        symbol(sharing, "lock", assistantString("Sharing"))
        sharing.isEnabled = false
        configureMenu(more, label: localized("More"), icon: "ellipsis.circle")
        more.menu?.autoenablesItems = false
        reset.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        more.menu?.addItem(reset)
        providers.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        providers.widthAnchor.constraint(greaterThanOrEqualToConstant: minimumMenuWidth).isActive = true
        source.widthAnchor.constraint(greaterThanOrEqualToConstant: minimumMenuWidth).isActive = true
    }

    private func makeComposer() -> NSView {
        let editor = question.makeDraftScrollView()
        question.related = related
        question.registerForDraggedTypes([.fileURL])
        question.writingToolsBehavior = .limited
        question.isAutomaticTextReplacementEnabled = false
        question.placeholder = assistantString("Ask a question")
        question.setAccessibilityLabel(question.placeholder)
        question.textContainerInset = NSSize(width: 1, height: 4)
        question.drawsBackground = false
        editor.drawsBackground = false
        editor.borderType = .noBorder
        let font = question.font ?? .preferredFont(forTextStyle: .body)
        let line = font.ascender - font.descender + font.leading
        let editorHeight = 2 * ceil(line) + 8
        editor.heightAnchor.constraint(equalToConstant: editorHeight).isActive = true
        replyBanner.isHidden = true
        replyBanner.alignment = .centerY
        replyBanner.spacing = 4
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
        let primary = ReaderActionButton(title: assistantString("Summarize"), target: nil, action: nil)
        primary.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        primary.imagePosition = .imageLeading
        primary.lineBreakMode = .byTruncatingTail
        primary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        primary.bezelStyle = .accessoryBarAction
        primary.showsBorderOnlyWhileMouseInside = true
        primary.contentTintColor = .controlAccentColor
        primary.heightAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
        suggestions.addArrangedSubview(primary)
        submit.isBordered = false
        submit.symbolConfiguration = .init(pointSize: 24, weight: .medium)
        submit.contentTintColor = .controlAccentColor
        submit.widthAnchor.constraint(equalToConstant: submitSize).isActive = true
        submit.heightAnchor.constraint(equalToConstant: submitSize).isActive = true
        suggestEdits.isHidden = true
        suggestEdits.title = replyString("suggest")
        suggestEdits.image = NSImage(systemSymbolName: "pencil.line", accessibilityDescription: nil)
        suggestEdits.imagePosition = .imageLeading
        suggestEdits.toolTip = suggestEdits.title
        suggestEdits.setAccessibilityLabel(suggestEdits.title)
        suggestEdits.lineBreakMode = .byTruncatingTail
        suggestEdits.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        suggestEdits.bezelStyle = .accessoryBarAction
        suggestEdits.showsBorderOnlyWhileMouseInside = true
        suggestEdits.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        suggestEdits.widthAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
        for control in [scopeMenu, providers, sharing, NSView(), source, suggestEdits, more, submit] {
            actions.addArrangedSubview(control)
        }
        #if !APP_STORE
            modelPicker.isHidden = true
            modelPicker.isBordered = false
            modelPicker.compactsInComposer = true
            modelPicker.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
            modelPicker.widthAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
            actions.insertArrangedSubview(modelPicker, at: 2)
        #endif
        actions.alignment = .centerY
        actions.spacing = 4
        contextRow.alignment = .centerY
        contextRow.spacing = actions.spacing
        contextRow.isHidden = true
        input.addArrangedSubview(editor)
        input.addArrangedSubview(suggestions)
        // The text view is two lines high. Keep the action on the first
        // line alongside the placeholder rather than between both lines.
        input.alignment = .top
        input.spacing = 4
        editor.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        suggestions.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        composerRows.orientation = .vertical
        composerRows.spacing = 4
        composerRows.alignment = .leading
        composerRows.addArrangedSubview(notice)
        noticeWidth = notice.widthAnchor.constraint(equalTo: composerRows.widthAnchor)
        noticeWidth.isActive = true
        for row in [replyBanner, related, contextRow, input, actions] {
            composerRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: composerRows.widthAnchor).isActive = true
        }
        let host = NSView()
        pin(composerRows, in: host, inset: ReaderChrome.gap)
        let glass = ReaderChrome.glass(around: host)
        return glass
    }

    /// Once the model picker is a symbol, a long translated scope can still
    /// clip. Keep the scope and Add Context together above the question in
    /// that case. Measure the same one-line layout in both arrangements.
    fileprivate func fitContext(in width: CGFloat) {
        guard width > 0 else { return }
        if actions.isHidden {
            contextRow.isHidden = true
            return
        }
        var symbols: [NSControl] = [scopeMenu, sharing, more, suggestEdits]
        #if !APP_STORE
            symbols.append(modelPicker)
        #endif
        let count = CGFloat(symbols.filter { !$0.isHidden }.count)
        let menus =
            max(minimumMenuWidth, providers.intrinsicContentSize.width)
            + max(minimumMenuWidth, source.intrinsicContentSize.width)
        // Two menus, a flexible gap, the remaining symbols and Send.
        let required = menus + count * ReaderChrome.actionSize + submitSize + (count + 3) * actions.spacing
        let separate = !source.isHidden && required > width
        let focused = source.window?.firstResponder
        if separate == contextRow.isHidden { contextRow.isHidden = !separate }
        guard separate != separatesContext else { return }
        separatesContext = separate
        let from = separate ? actions : contextRow
        let to = separate ? contextRow : actions
        for control in [scopeMenu, source] {
            from.removeArrangedSubview(control)
            control.removeFromSuperview()
        }
        to.insertArrangedSubview(scopeMenu, at: 0)
        let index = separate ? 1 : to.arrangedSubviews.firstIndex(of: suggestEdits) ?? to.arrangedSubviews.count
        to.insertArrangedSubview(source, at: index)
        if focused === scopeMenu || focused === source { source.window?.makeFirstResponder(focused) }
    }

    /// The popup arrow stays in place even when translated titles have very different widths.
    func setPages(_ titles: [String], progress: Bool = false) {
        navigation.isHidden = titles.count < 2 && !progress
        boundary.isHidden = navigation.isHidden
        modes.isHidden = titles.count < 2
        guard modes.itemTitles != titles else { return }
        modes.removeAllItems()
        modes.addItems(withTitles: titles)
        pageWidth.constant = ceil(
            titles.indices.map { index in
                modes.selectItem(at: index)
                return modes.intrinsicContentSize.width
            }.max() ?? 0)
    }

    func showProgress(_ activity: String?) {
        let target = progress
        for spinner in [welcomeProgress, noticeProgress, transcript.progress] {
            let label = spinner === target ? activity : nil
            if spinner.isHidden != (label == nil) || spinner.accessibilityLabel() != label {
                spinner.indicate(label)
            }
        }
        welcomeIcon.isHidden = !welcomeProgress.isHidden
    }

    enum Issue: String {
        case blocked = "lock.slash"
        case stale = "arrow.triangle.2.circlepath"
        case failed = "exclamationmark.triangle.fill"
    }

    private var centeredIssue: Issue?

    /// An empty conversation has room for the reason and its recovery action
    /// instead of an invitation to ask a question that cannot be sent.
    private func presentIssue(_ issue: Issue?) {
        guard issue != centeredIssue else { return }
        let wasCentered = centeredIssue != nil
        centeredIssue = issue
        let centered = issue != nil
        welcomeIcon.image = NSImage(systemSymbolName: issue?.rawValue ?? "sparkles", accessibilityDescription: nil)
        welcomeIcon.contentTintColor =
            switch issue {
            case .failed: .systemOrange
            case .blocked, .stale: .secondaryLabelColor
            case nil: .controlAccentColor
            }
        heading.isHidden = centered
        detail.isHidden = centered
        guard wasCentered != centered else { return }
        noticeWidth.isActive = false
        (wasCentered ? welcome : composerRows).removeArrangedSubview(notice)
        notice.removeFromSuperview()
        notice.orientation = centered ? .vertical : .horizontal
        notice.alignment = centered ? .centerX : .centerY
        status.alignment = centered ? .center : .natural
        status.preferredMaxLayoutWidth = centered ? detail.preferredMaxLayoutWidth : 0
        status.font = .preferredFont(forTextStyle: centered ? .body : .callout)
        status.textColor = centered ? .labelColor : .secondaryLabelColor
        if centered {
            welcome.addArrangedSubview(notice)
        } else {
            composerRows.insertArrangedSubview(notice, at: 0)
            noticeWidth.isActive = true
        }
    }

    /// Once the question has moved to the transcript, put Stop directly
    /// beside the activity. Keep drafts visible during preflight and approval.
    private func showSubmittedQuestion(_ submitted: Bool) {
        guard submitted != input.isHidden else { return }
        let previous = submitted ? actions : notice
        previous.removeArrangedSubview(submit)
        submit.removeFromSuperview()
        if submitted {
            notice.addArrangedSubview(activitySpacer)
            notice.addArrangedSubview(submit)
        } else {
            notice.removeArrangedSubview(activitySpacer)
            activitySpacer.removeFromSuperview()
            actions.addArrangedSubview(submit)
        }
        input.isHidden = submitted
        actions.isHidden = submitted
        status.textColor = submitted ? .labelColor : .secondaryLabelColor
    }

    func updateComposer(exploring: Bool = false, issue: Issue? = nil, submitted: Bool = false) {
        showSubmittedQuestion(submitted)
        let fixedScope = source.numberOfItems <= 1
        source.isHidden = fixedScope && (exploring || source.titleOfSelectedItem == assistantString("Document"))
        (source.cell as? NSPopUpButtonCell)?.arrowPosition = fixedScope ? .noArrow : .arrowAtCenter
        fitContext(in: composerRows.bounds.width)
        status.isHidden = status.stringValue.isEmpty
        notice.isHidden = status.isHidden && recovery.isHidden && noticeProgress.isHidden
        // A reply to a finding can precede the first transcript message.
        // Reuse the empty area for recovery and leave the question, files
        // and editable answer together. Never cover history or a review.
        if !replyBanner.isHidden, !transcript.isHidden, transcript.textView.textStorage?.length == 0 {
            welcome.isHidden = issue == nil
        }
        presentIssue(welcome.isHidden ? nil : issue)
        if status.toolTip != status.stringValue { status.toolTip = status.stringValue }
        guard submit.toolTip != submit.title else { return }
        let icon: String
        switch submit.title {
        case assistantString("Stop"): icon = "stop.circle.fill"
        case assistantString("Copy Question and Context"): icon = "doc.on.doc"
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
        control.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        if let icon {
            control.toolTip = label
            control.addItem(withTitle: "")
            control.item(at: 0)?.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
            control.imagePosition = .imageOnly
            (control.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
            control.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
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
        ReaderChrome.configureAction(button, title: title, symbol: name)
        button.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        button.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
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

extension AssistantPanel {
    enum Welcome {
        case looking, setup, choose
        case project(AssistantProject, paths: String)
        case ask(AssistantConversation.Scope, onDevice: Bool)
    }

    func showWelcome(_ state: Welcome, localHint: String, exploring: Bool) {
        detail.maximumNumberOfLines = 0
        detail.toolTip = nil
        switch state {
        case .looking:
            heading.stringValue = assistantString("Looking for assistants…")
            detail.stringValue = assistantString("You can start writing your question.")
        case .setup:
            heading.stringValue = assistantString("Set up an assistant")
            #if APP_STORE
                detail.stringValue = localHint
            #else
                detail.stringValue = localHint + "\n" + assistantString("setupHelp")
            #endif
        case .choose:
            heading.stringValue = assistantString("Choose an assistant")
            detail.stringValue = assistantString("unavailableHelp")
        case .project(let project, let paths):
            detail.maximumNumberOfLines = 4
            detail.toolTip = paths
            if exploring, let passage = project.firstPassage, !passage.isEmpty {
                heading.stringValue = assistantString("Ask about this passage")
                let preview = passage.count > 180 ? String(passage.prefix(179)) + "…" : passage
                detail.stringValue = preview
                if let highlight = project.highlight {
                    if let span = preview.range(of: highlight, options: .literal),
                        preview.range(of: highlight, options: [.literal, .backwards]) == span
                    {
                        let text = NSMutableAttributedString(attributedString: detail.attributedStringValue)
                        text.addAttribute(
                            .foregroundColor, value: NSColor.labelColor, range: NSRange(span, in: preview))
                        detail.attributedStringValue = text
                    } else {
                        detail.stringValue = highlight
                    }
                }
            } else {
                heading.stringValue =
                    project.excerptsOnly ? proposalReviewString("excerpts") : assistantString("Selected files")
                let names = project.files.prefix(3).map { project.displayName($0) }
                detail.stringValue = (names + (project.files.count > names.count ? ["…"] : [])).joined(separator: "\n")
            }
        case .ask(let scope, let onDevice):
            switch scope {
            case .selection: heading.stringValue = assistantString("Ask about this passage")
            case .diff, .diffExcerpts: heading.stringValue = assistantString("Ask about these changes")
            default: heading.stringValue = assistantString("Ask about this document")
            }
            detail.stringValue = onDevice ? localHint : assistantString("welcome.question")
        }
    }
}
