import AppKit
import CryptoKit
import ReaderRendering
import SwiftUI

@MainActor
final class RelatedPassageList: NSViewController, NSTableViewDelegate, NSTableViewDataSource {
    var open: ((RelatedPassage) -> Void)?
    var onExplain: (() -> Void)?
    var offerSetup = false {
        didSet { if isViewLoaded && oldValue != offerSetup { updateActions() } }
    }
    var explainTitle: String? {
        didSet { if isViewLoaded && oldValue != explainTitle { updateActions() } }
    }
    // A conversation keeps its reviewed scope. Until it starts, narrowing stays
    // available even if the current checks are too large to discuss.
    var hasConversation = false {
        didSet { if isViewLoaded && oldValue != hasConversation { updateScopeButton() } }
    }
    var canDiscuss = true {
        didSet {
            guard canDiscuss != oldValue, pinned else { return }
            if !canDiscuss { discussing = false }
            if table.isEnabled && !rows.isEmpty { updateSelectionStatus() }
            let active = table.selectedRow
            table.reloadData()
            if rows.indices.contains(active) {
                table.selectRowIndexes(IndexSet(integer: active), byExtendingSelection: false)
            }
            updateColumns()
        }
    }
    private var canInclude: Bool { canAttach && (!pinned || canDiscuss) }
    var include: (([RelatedPassage]) -> Void)?
    private var previews = [Int: DiscoverExcerpt]()
    private var heights = (width: CGFloat(0), rows: [Int: CGFloat]())
    private(set) var recommended = Set<Int>()
    private var sharedText: String?
    private var wording: DiscoverExcerpt.Wording?
    private var highlight: String?
    private var pinRange: NSRange?
    private var pinRevision: String?
    var presentCanvas: ((EvidencePages) -> Bool)?
    private let evidence = NSHostingView<EvidencePages?>(rootView: nil)
    private weak var conversation: AssistantTranscript?
    /// Assigned together, so the evidence card is rebuilt once per decision.
    struct ReviewActions {
        var primary: EvidenceAction?
        var fix: KnowledgeFix?
        var fixAction: EvidenceAction?
        var openFix: ((KnowledgeFix) -> Void)?
    }
    var review = ReviewActions() {
        didSet { if isViewLoaded { updateWidget() } }
    }
    var primaryAction: EvidenceAction? { review.primary }
    var fixAction: EvidenceAction? { review.fixAction }
    var currentFix: KnowledgeFix? { review.fix }
    private var snapshot = [Bookmark.Row]()
    private var lastSelection = -1
    private var canAttach = false
    private let closeButton = ReaderActionButton()
    private let conflicts = ExploreConflictAction()
    private let disclosure = ReaderActionButton()
    private let introduction = NSTextField(wrappingLabelWithString: "")
    private let activity = NSHostingView<ReviewActivityLine?>(rootView: nil)
    var isChecking: Bool { activity.rootView != nil }

    func showActivity(_ title: String, cancel: @escaping () -> Void) {
        activity.rootView = ReviewActivityLine(title, cancel: cancel)
        activity.isHidden = false
        updateScopeButton()
        if needsRecheck { refresh.isEnabled = false }
        if preparingChat { introduction.isHidden = true }
    }

    func finishActivity() {
        activity.rootView = nil
        activity.isHidden = true
        updateScopeButton()
        if needsRecheck { refresh.isEnabled = true }
    }
    private var documentChat = false
    private var docked = false
    private lazy var excerptHeight = excerpt.heightAnchor.constraint(equalToConstant: 0)
    private let separator = NSBox()
    private lazy var mapPreview = excerpt.heightAnchor.constraint(greaterThanOrEqualToConstant: 94)
    private lazy var mapHeight = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 0)
    private lazy var compactPreview: NSLayoutConstraint = {
        let fit = excerpt.heightAnchor.constraint(equalToConstant: 94)
        fit.priority = .init(50)
        return fit
    }()
    private var previewRow: Int?
    weak var initialFocus: NSResponder?
    var dismiss: (() -> Void)? {
        didSet { closeButton.isHidden = docked || dismiss == nil }
    }
    var reload: (() -> Void)?
    var returnToPin: (() -> Void)?
    var expand: (() -> Void)?
    var end: (() -> Void)?
    var switchSurface: ((Bool) -> Void)?
    private let enlarge = NSButton()
    private let body = NSView()
    private let transcript = NSView()
    private let columns = NSView()
    private var actionsHeight: NSLayoutConstraint?
    private lazy var singleColumn = [
        body.trailingAnchor.constraint(equalTo: columns.trailingAnchor, constant: -ReaderChrome.inset),
        transcript.leadingAnchor.constraint(equalTo: columns.leadingAnchor),
    ]
    private lazy var gap = transcript.leadingAnchor.constraint(
        equalTo: body.trailingAnchor, constant: ReaderChrome.inset)
    var scopeChanged: (([RelatedPassage]) -> Void)?
    private lazy var equalWidths: NSLayoutConstraint = {
        let widths = body.widthAnchor.constraint(equalTo: transcript.widthAnchor)
        // The split view can still be applying its new divider position. Allow
        // the composer to keep its minimum width until the columns settle.
        widths.priority = .init(999)
        return widths
    }()
    private lazy var ask = NSButton(title: passageString("ask"), target: self, action: #selector(startChat))
    private var pinned = false
    private var pinTitle = ""
    private var historical = false
    private var discussing = false
    // A pin resolves its local sources before the provider scan completes.
    // Keep one progress message in place until the first surface is known.
    var preparingChat = false {
        didSet { if preparingChat != oldValue { updateColumns() } }
    }
    var sourcesReady: Bool { table.isEnabled && !rows.isEmpty }
    private(set) var needsRecheck = false {
        didSet {
            guard oldValue != needsRecheck else { return }
            refresh.title = needsRecheck ? passageString("refresh") : ""
            refresh.imagePosition = needsRecheck ? .imageLeading : .imageOnly
            refresh.showsBorderOnlyWhileMouseInside = !needsRecheck
        }
    }
    var allowsExpansion = false { didSet { enlarge.isHidden = !allowsExpansion } }
    var expanded = false {
        didSet {
            ReaderChrome.configureAction(
                enlarge, title: passageString(expanded ? "collapse" : "expand"),
                symbol: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            updateColumns()
        }
    }

    func pin(_ anchor: ExploreAnchor) {
        pinned = true
        historical = anchor.historical && anchor.root != nil
        highlight = anchor.highlight
        pinRange = anchor.range
        pinRevision = anchor.isDraft || anchor.isComparison ? anchor.label : nil
        pinTitle =
            "⁨" + anchor.document.lastPathComponent + "⁩"
            + (anchor.isDraft || anchor.isComparison ? " · " + anchor.label : "")
        titleField.stringValue = pinTitle
        titleField.toolTip = pinTitle
        let menu = NSMenu()
        menu.addItem(withTitle: passageString("pin"), action: #selector(revealPin), keyEquivalent: "").target = self
        menu.addItem(withTitle: passageString("reset"), action: #selector(endWorkspace), keyEquivalent: "").target =
            self
        closeButton.menu = menu
        view.menu = menu
        expanded = false
    }

    @objc private func revealPin() { returnToPin?() }
    @objc private func endWorkspace() { end?() }
    @objc private func toggleExpansion() { expand?() }
    @objc private func startChat() {
        guard ask.isEnabled, !ask.isHidden else { return }
        if compactExplanation != nil || offerSetup { onExplain?() } else { switchSurface?(true) }
    }

    // The shared tab strip and the window toolbar handle leaving Explore.
    // A standalone popover still needs its own dismiss action.
    func didDock() {
        docked = true
        closeButton.isHidden = true
    }

    override func cancelOperation(_ sender: Any?) {
        if let stop = activity.rootView?.cancel { return stop() }
        if let dismiss { dismiss() } else { super.cancelOperation(sender) }
    }

    /// Keep the ordinary document conversation attached while viewing local
    /// matches. No text from those matches is added to the conversation here.
    func installDocumentChat(_ content: NSView) {
        guard !pinned else { return }
        documentChat = true
        mount(content, discussing: true)
    }

    @objc private func toggleSources() {
        let showChat = !body.isHidden
        if documentChat {
            discussing = showChat
            updateColumns()
        } else {
            switchSurface?(showChat)
        }
        if !body.isHidden { view.window?.makeFirstResponder(table) }
    }

    func notice(_ message: String) {
        preparingChat = false
        if !pinned && rows.isEmpty {
            emptyHint.stringValue = message
            emptyHint.isHidden = false
            status.stringValue = partial ? coverageText : ""
            NSAccessibility.post(element: emptyHint, notification: .valueChanged)
            return
        }
        // The source column is hidden in compact chat. Keep a failed
        // passage action or stale-source warning visible where it happened.
        if pinned && body.isHidden {
            introduction.stringValue = historical ? passageString("historical") + " " + message : message
            introduction.isHidden = false
            NSAccessibility.post(element: introduction, notification: .valueChanged)
        } else {
            status.stringValue = message
            NSAccessibility.post(element: status, notification: .valueChanged)
        }
    }

    func mount(_ chat: NSView, discussing: Bool, conversation: AssistantTranscript? = nil) {
        if self.conversation !== conversation {
            self.conversation?.setEvidence(nil)
            self.conversation = conversation
        }
        if chat.superview !== transcript {
            chat.translatesAutoresizingMaskIntoConstraints = false
            transcript.addSubview(chat)
            NSLayoutConstraint.activate([
                chat.leadingAnchor.constraint(equalTo: transcript.leadingAnchor),
                chat.trailingAnchor.constraint(equalTo: transcript.trailingAnchor),
                chat.topAnchor.constraint(equalTo: transcript.topAnchor),
                chat.bottomAnchor.constraint(equalTo: transcript.bottomAnchor),
            ])
        }
        self.discussing = discussing
        if preparingChat { preparingChat = false } else { updateColumns() }
    }

    func unmount() {
        conversation?.setEvidence(nil)
        conversation = nil
        for child in transcript.subviews { child.removeFromSuperview() }
        discussing = false
        updateColumns()
    }

    private func updateColumns() {
        let hasChat = canDiscuss && !transcript.subviews.isEmpty
        let both = expanded && hasChat && !needsRecheck
        if both != gap.isActive {
            if both {
                NSLayoutConstraint.deactivate(singleColumn)
                NSLayoutConstraint.activate([gap, equalWidths])
            } else {
                NSLayoutConstraint.deactivate([gap, equalWidths])
                NSLayoutConstraint.activate(singleColumn)
            }
        }
        body.isHidden = preparingChat || (hasChat && discussing && !both)
        transcript.isHidden = !hasChat || (!discussing && !both)
        disclosure.isHidden = !hasChat || both || needsRecheck
        titleField.isHidden = !disclosure.isHidden
        refresh.isHidden = body.isHidden && !needsRecheck
        folderButton.isHidden = checkFolder == nil || (pinned ? preparingChat || needsRecheck : body.isHidden)
        switchView.isHidden = body.isHidden || !mapAvailable
        updateActions()
    }

    func preview(_ url: URL, _ range: NSRange) {
        guard let row = rows.firstIndex(where: { $0.url == url && NSIntersectionRange($0.range, range) == range })
        else {
            notice(passageString("updated"))
            return
        }
        if !showsMap && mapAvailable { toggleMap() }
        if !showsMap {
            excerpt.isHidden = false
            separator.isHidden = false
            excerptHeight.constant = 84
        }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        if let text = excerpt.documentView as? NSTextView {
            // Citation offsets refer to original Markdown, never to the styled excerpt.
            text.textStorage?.setAttributedString(
                NSAttributedString(
                    string: rows[row].quote,
                    attributes: [
                        .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
                    ]))
            text.setAccessibilityLabel(sourceLabel(rows[row]))
            let local = NSRange(location: range.location - rows[row].range.location, length: range.length)
            if Range(local, in: text.string) != nil {
                text.setSelectedRange(local)
                text.scrollRangeToVisible(local)
            }
        }
        view.window?.makeFirstResponder(table)
        NSAccessibility.post(element: table, notification: .selectedRowsChanged)
    }

    private var mapAvailable: Bool {
        let selection = rows.first?.reason == .selection
        return rows.count - (selection ? 1 : 0) >= 2 && (selection || document != nil)
    }
    private let titleField = NSTextField(labelWithString: "")
    private let scopeButton = ReaderActionButton()
    private var previousChecks = Set<Int>()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let emptyHint = NSTextField(wrappingLabelWithString: "")
    private let table = SidebarTableView()
    private let scroll = NSScrollView()
    private let excerpt = NSTextView.scrollableTextView()
    private let refresh = NSButton()
    private let folderButton = ReaderActionButton()
    var checkFolder: (() -> Void)? { didSet { folderButton.isHidden = checkFolder == nil } }
    func offerFolder(_ action: @escaping () -> Void) {
        guard pinned, folder == nil else { return }
        checkFolder = action
        let title = passageString("includeFolder")
        ReaderChrome.configureAction(folderButton, title: title, symbol: "folder.badge.plus")
        folderButton.identifier = .init("ExploreIncludeFolder")
        folderButton.title = title
        folderButton.imagePosition = .imageLeading
        folderButton.lineBreakMode = .byTruncatingTail
        folderButton.contentTintColor = .controlAccentColor
        folderButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }
    @objc private func inspectFolder() { checkFolder?() }
    private let switchView = NSButton()
    private let origin = NSView()
    private lazy var originHeight = origin.heightAnchor.constraint(equalToConstant: 0)
    private var document: URL?
    private var showsMap = false
    private lazy var attach = NSButton(title: passageString("attach"), target: self, action: #selector(add))
    private lazy var show = NSButton(title: passageString("open"), target: self, action: #selector(openSource))
    private var folder: URL?
    private(set) var selected = Set<Int>()
    private var statusHint: String {
        var messages = [String]()
        if historical { messages.append(passageString("historical")) }
        if partial {
            messages.append(coverageText)
        } else if pinned && folder == nil {
            messages.append(passageString("selectionOnlyHelp"))
        } else if pinned && rows.count == 1 {
            messages.append(passageString("empty"))
        } else if !pinned {
            messages.append(passageString(canAttach ? "local" : "localImpact"))
        } else if canInclude && rows.indices.contains(where: { eligible($0) }) {
            messages.append(passageString("local"))
        }
        return messages.joined(separator: " ")
    }
    private var partial = false
    private var coverageText = ""
    private(set) var rows = [RelatedPassage]()
    private var repeatedFiles = Set<URL>()

    func configure(root: URL?, impact: Bool, canAttach: Bool, document: URL? = nil) {
        self.document = document
        folder = root
        _ = view
        let title = passageString(impact ? "impact" : "related")
        titleField.stringValue = title + ((root ?? document).map { " · ⁨" + $0.lastPathComponent + "⁩" } ?? "")
        table.setAccessibilityLabel(titleField.stringValue)
        self.canAttach = canAttach
        attach.isHidden = true
        show.isHidden = true
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 456, height: 510))
        view = root
        titleField.font = .preferredFont(forTextStyle: .headline)
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        ReaderChrome.configureAction(refresh, title: passageString("refresh"), symbol: "arrow.clockwise")
        ReaderChrome.configureAction(folderButton, title: knowledgeString("check"), symbol: "folder.badge.questionmark")
        folderButton.target = self
        folderButton.action = #selector(inspectFolder)
        folderButton.isHidden = true
        refresh.target = self
        refresh.action = #selector(refreshList)
        switchView.isHidden = true
        switchView.target = self
        switchView.action = #selector(toggleMap)
        switchView.identifier = .init("RelatedPassageMapToggle")
        ReaderChrome.configureAction(closeButton, title: passageString("close"), symbol: "xmark")
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.target = self
        closeButton.action = #selector(dismissPane)
        closeButton.isHidden = true
        status.font = .preferredFont(forTextStyle: .caption1)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 3
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        scopeButton.identifier = .init("ExploreNarrowScope")
        scopeButton.target = self
        scopeButton.action = #selector(toggleScope)
        scopeButton.bezelStyle = .accessoryBarAction
        scopeButton.showsBorderOnlyWhileMouseInside = true
        scopeButton.contentTintColor = .controlAccentColor
        scopeButton.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        scopeButton.isHidden = true
        let scope = NSStackView(views: [status, NSView(), scopeButton])
        scope.alignment = .centerY
        scope.spacing = 4
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = table
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        table.style = .fullWidth
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 64
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("passage"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openSource)
        table.activateSelection = { [weak self] in self?.openSource() }
        table.toggleSelection = { [weak self] in
            guard let self, table.isEnabled, eligible(table.selectedRow) else { return }
            let row = table.selectedRow
            setIncluded(!selected.contains(row), row: row)
            notifyScope()
            table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        }
        excerpt.drawsBackground = false
        excerpt.hasVerticalScroller = true
        excerpt.borderType = .noBorder
        if let text = excerpt.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.drawsBackground = false
            text.font = .preferredFont(forTextStyle: .body)
            text.textContainerInset = NSSize(width: 0, height: 8)
            text.setAccessibilityLabel(passageString("excerpt"))
        }
        ask.isHidden = true
        disclosure.identifier = .init("ExploreSources")
        disclosure.target = self
        disclosure.action = #selector(toggleSources)
        disclosure.isHidden = true
        disclosure.contentTintColor = .controlAccentColor
        disclosure.lineBreakMode = .byTruncatingTail
        disclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        disclosure.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        introduction.font = .preferredFont(forTextStyle: .callout)
        introduction.textColor = .secondaryLabelColor
        introduction.isHidden = true
        ReaderChrome.configureAction(show, title: passageString("open"), symbol: "arrow.up.forward.square")
        for button in [ask, attach] {
            button.bezelStyle = .push
            button.bezelColor = .controlAccentColor
            button.imagePosition = .imageLeading
            button.lineBreakMode = .byTruncatingTail
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        enlarge.target = self
        enlarge.action = #selector(toggleExpansion)
        enlarge.isHidden = true
        enlarge.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        enlarge.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        evidence.identifier = .init("ExploreEvidence")
        evidence.sizingOptions = []
        evidence.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        evidence.isHidden = true
        let actions = NSStackView(views: [show, NSView(), attach, ask])
        actionsHeight = actions.heightAnchor.constraint(equalToConstant: 30)
        // AppKit detaches hidden arranged views on its next layout pass.
        // Collapsing this row cannot require a 28-point button to be zero high.
        actionsHeight?.priority = .defaultHigh
        actionsHeight?.isActive = true
        let heading = NSStackView(views: [
            disclosure, titleField, NSView(), folderButton, switchView, refresh, enlarge, closeButton,
        ])
        heading.spacing = 4
        for child in [body, transcript] {
            child.translatesAutoresizingMaskIntoConstraints = false
            columns.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: columns.topAnchor),
                child.bottomAnchor.constraint(
                    equalTo: columns.bottomAnchor, constant: child === body ? -ReaderChrome.inset : 0),
            ])
        }
        NSLayoutConstraint.activate(singleColumn)
        // The shared Assistant already insets its own composer. Only the
        // source column and the disclosure need an additional margin.
        body.leadingAnchor.constraint(equalTo: columns.leadingAnchor, constant: ReaderChrome.inset).isActive = true
        transcript.trailingAnchor.constraint(equalTo: columns.trailingAnchor).isActive = true
        transcript.isHidden = true
        // The split item sets the width, even when the hosted line is empty.
        activity.sizingOptions = [.intrinsicContentSize]
        activity.isHidden = !isChecking
        conflicts.compare = { [weak self] pair in self?.compareConflict(pair) }
        let header = NSStackView(views: [heading, activity, introduction, conflicts.button, evidence])
        conflicts.button.widthAnchor.constraint(lessThanOrEqualTo: header.widthAnchor).isActive = true
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4
        heading.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        activity.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        evidence.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        introduction.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        for item in [header, columns] {
            item.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(item)
            let inset: CGFloat = item === header ? ReaderChrome.inset : 0
            NSLayoutConstraint.activate([
                item.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
                item.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            ])
        }
        for item in [scope, origin, scroll, excerpt, actions] {
            item.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(item)
            NSLayoutConstraint.activate([
                item.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                item.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            ])
        }
        separator.boxType = .separator
        separator.isHidden = true
        separator.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(separator)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: excerpt.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: excerpt.trailingAnchor),
            separator.topAnchor.constraint(equalTo: excerpt.topAnchor),
        ])
        emptyHint.translatesAutoresizingMaskIntoConstraints = false
        emptyHint.font = .preferredFont(forTextStyle: .body)
        emptyHint.alignment = .center
        emptyHint.textColor = .labelColor
        emptyHint.isHidden = true
        body.addSubview(emptyHint)
        let preferredWidth = emptyHint.widthAnchor.constraint(equalToConstant: 300)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            emptyHint.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyHint.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyHint.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32),
            preferredWidth,
            closeButton.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            closeButton.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            columns.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            columns.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            switchView.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            switchView.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            refresh.widthAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize),
            refresh.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            scope.topAnchor.constraint(equalTo: body.topAnchor),
            origin.topAnchor.constraint(equalTo: scope.bottomAnchor, constant: 6),
            originHeight,
            scroll.topAnchor.constraint(equalTo: origin.bottomAnchor),
            excerpt.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            excerptHeight,
            actions.topAnchor.constraint(equalTo: excerpt.bottomAnchor, constant: 8),
            actions.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
    }

    // Keep a lightweight navigation bookmark, never the source files or a live view.
    struct Bookmark {
        struct Row: Equatable {
            let url: URL
            let range: NSRange
            let reason: RelatedPassage.Reason
            let digest: SHA256.Digest

            init(_ item: RelatedPassage, digest: SHA256.Digest) {
                url = item.url
                range = item.range
                reason = item.reason
                self.digest = digest
            }
        }

        let rows: [Row]
        let map: Bool
        let position: CGPoint
        let row: Int
        let included: Set<Int>
        var previous = Set<Int>()
    }

    private func identities() -> [Bookmark.Row] {
        if snapshot.count != rows.count {
            // All rows for one file in a scan share its immutable source.
            var hashes = [URL: SHA256.Digest]()
            snapshot = rows.map { row in
                let digest = hashes[row.url] ?? SHA256.hash(data: row.bytes)
                hashes[row.url] = digest
                return Bookmark.Row(row, digest: digest)
            }
        }
        return snapshot
    }

    func bookmark() -> Bookmark {
        Bookmark(
            rows: identities(), map: showsMap, position: scroll.contentView.bounds.origin,
            row: table.selectedRow, included: selected, previous: previousChecks)
    }

    @discardableResult
    func restore(_ bookmark: Bookmark) -> Bool {
        guard !rows.isEmpty else { return false }
        let current = identities()
        let unchanged = current == bookmark.rows
        func restored(_ index: Int) -> Int? {
            guard bookmark.rows.indices.contains(index) else { return nil }
            let item = bookmark.rows[index]
            guard bookmark.rows.firstIndex(of: item) == index, bookmark.rows.lastIndex(of: item) == index,
                let hit = current.firstIndex(of: item), current.lastIndex(of: item) == hit
            else { return nil }
            return hit
        }
        // A new match in another file must not erase the reader's decisions.
        // Never carry permissions across a changed pin or an ambiguous remap.
        guard !pinned || restored(0) == 0 else { return false }
        if showsMap != bookmark.map && mapAvailable {
            showsMap = bookmark.map
            updatePresentation()
            table.reloadData()
        }
        previousChecks = unchanged ? Set(bookmark.previous.compactMap(restored)) : []
        let checks = Set(bookmark.included.compactMap(restored))
        suggest(checks)
        if let row = restored(bookmark.row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if !unchanged { table.scrollRowToVisible(row) }
        }
        if unchanged {
            view.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: bookmark.position)
        }
        updateActions()
        return checks.count == bookmark.included.count
    }

    /// Preset checks without treating them as a user change of conversation scope.
    func suggest(_ included: Set<Int>) {
        guard table.isEnabled, !rows.isEmpty else { return }
        let next = included.filter { eligible($0) }
        let changed = selected.symmetricDifference(next)
        selected = next
        updateSelectionStatus()
        updateActions()
        if !changed.isEmpty {
            table.reloadData(forRowIndexes: IndexSet(changed), columnIndexes: IndexSet(integer: 0))
        }
    }

    /// Keep the approved ranges available for rechecking without offering
    /// navigation, comparison or edits against an obsolete snapshot.
    func showChangedSources(_ chat: NSView) {
        wait()
        needsRecheck = true
        canDiscuss = true
        // The composer already explains why the original thread is read-only.
        introduction.isHidden = true
        mount(chat, discussing: true)
        refresh.isEnabled = !isChecking
    }

    func wait() {
        conflicts.reset()
        emptyHint.isHidden = true
        partial = false
        status.stringValue = ""
        table.isEnabled = false
        // Do not tear down the list while refreshing the same evidence.
        table.enumerateAvailableRowViews { row, _ in
            for case let button as NSButton in row.subviews.flatMap(\.subviews) { button.isEnabled = false }
        }
        refresh.isEnabled = false
        switchView.isEnabled = false
        updateActions()
    }

    func fail(_ message: String) {
        conflicts.reset()
        preparingChat = false
        previewRow = nil
        emptyHint.isHidden = true
        selected.removeAll()
        rows = []
        repeatedFiles.removeAll()
        previews.removeAll()
        heights.rows.removeAll()
        recommended.removeAll()
        snapshot.removeAll()
        sharedText = nil
        updatePresentation()
        table.reloadData()
        refresh.isEnabled = true
        status.stringValue = message
        (excerpt.documentView as? NSTextView)?.string = ""
        updateActions()
    }

    func display(_ index: RelatedPassageIndex?, selection: RelatedPassage?) {
        needsRecheck = false
        emptyHint.isHidden = true
        let matches = index?.matches ?? []
        partial = index.map { $0.partial || $0.sampled } ?? false
        coverageText = index.map { $0.coverage.summary(sampled: $0.sampled) } ?? passageString("selectionOnlyHelp")
        status.toolTip = coverageText
        status.setAccessibilityHelp(coverageText)
        guard !matches.isEmpty || (selection != nil && pinned) else {
            fail(partial ? coverageText : passageString("empty"))
            return
        }
        let candidates = [selection].compactMap { $0 } + matches
        snapshot.removeAll()
        previews.removeAll(keepingCapacity: true)
        heights.rows.removeAll(keepingCapacity: true)
        recommended.removeAll()
        sharedText = nil
        wording = nil
        if pinned, let selection {
            let wording = DiscoverExcerpt.Wording(selection.quote)
            self.wording = wording
            // Group strong matches first. Display and disclosure use exactly
            // the same ordered rows. A manual check never moves its target.
            let choices = index?.suggestions ?? RelatedPassageIndex.exploreRows(in: candidates)
            let first = choices.sorted().map { candidates[$0] }
            rows = [selection] + first
            rows += candidates.indices.dropFirst().filter { !choices.contains($0) }.map { candidates[$0] }
            recommended = Set(rows.indices.dropFirst().prefix(first.count))
            sharedText =
                highlight
                ?? first.lazy.compactMap {
                    wording.shared(with: $0.quote)
                }.first
        } else {
            rows = candidates
        }
        // A filename alone cannot identify the target of an Open or Include
        // action in a list of multiple passages from the same document.
        var seen = Set<URL>()
        repeatedFiles = Set(rows.compactMap { seen.insert($0.url).inserted ? nil : $0.url })
        if pinned, let index {
            conflicts.reset(
                ExploreConflicts(rows: rows, library: index.library, includePin: !historical && pinRevision == nil))
        } else {
            conflicts.reset()
        }
        selected = []
        previousChecks.removeAll()
        table.isEnabled = true
        updatePresentation()
        refresh.isEnabled = true
        status.stringValue = statusHint
        table.reloadData()
        table.selectRowIndexes(
            IndexSet(integer: selection == nil || matches.isEmpty ? 0 : 1), byExtendingSelection: false)
        updateActions()
        if !body.isHiddenOrHasHiddenAncestor,
            dismiss == nil || (initialFocus != nil && view.window?.firstResponder === initialFocus)
        {
            view.window?.makeFirstResponder(table)
        }
        initialFocus = nil
        if !body.isHiddenOrHasHiddenAncestor { NSAccessibility.post(element: table, notification: .layoutChanged) }
    }

    private func relativePath(_ url: URL) -> String {
        guard let folder else { return url.lastPathComponent }
        return url.path(below: folder)
    }

    private func updatePresentation() {
        let hasSelection = rows.first?.reason == .selection
        let available = mapAvailable
        switchView.isHidden = body.isHidden || !available
        switchView.isEnabled = available
        if !available { showsMap = false }
        ReaderChrome.configureAction(
            switchView, title: passageString(showsMap ? "showList" : "showMap"),
            symbol: showsMap ? "list.bullet" : "point.3.connected.trianglepath.dotted")
        table.setAccessibilityLabel(showsMap ? passageString("map") : titleField.stringValue)
        table.selectionHighlightStyle = showsMap ? .regular : .none
        excerpt.isHidden = !showsMap
        separator.isHidden = !showsMap
        // Keep the selected source directly under short maps. On a longer
        // map the nodes scroll independently and the quotation stays visible.
        excerptHeight.isActive = false
        mapHeight.constant = CGFloat(rows.count) * 64 + 8
        mapHeight.isActive = showsMap
        mapPreview.isActive = showsMap
        compactPreview.isActive = showsMap
        previewRow = nil
        if !showsMap {
            excerptHeight.constant = 0
            excerptHeight.isActive = true
        }
        show.isHidden = !showsMap
        table.intercellSpacing = NSSize(width: 0, height: 0)
        for item in origin.subviews { item.removeFromSuperview() }
        originHeight.constant = 0
        if showsMap, !hasSelection, let document {
            let source = RelatedPassageMap(
                path: relativePath(document), edge: "", reason: .selection, last: false, checkbox: nil)
            originHeight.constant = 38
            source.frame = NSRect(x: 0, y: 0, width: origin.bounds.width, height: 38)
            source.autoresizingMask = [.width, .height]
            origin.addSubview(source)
        }
    }

    @objc private func toggleMap() {
        guard switchView.isEnabled, !switchView.isHidden else { return }
        let row =
            rows.indices.contains(table.selectedRow)
            ? table.selectedRow : (selected.min() ?? (pinned && rows.count > 1 ? 1 : 0))
        let first = scroll.contentView.bounds.origin
        let quotePosition = excerpt.contentView.bounds.origin
        let wasVisible = rows.indices.contains(row) && table.visibleRect.intersects(table.rect(ofRow: row))
        showsMap.toggle()
        if !selected.isEmpty { updateSelectionStatus() }
        updatePresentation()
        table.reloadData()
        view.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: first)
        if rows.indices.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if wasVisible { table.scrollRowToVisible(row) }
        }
        updateActions()
        excerpt.contentView.scroll(to: quotePosition)
        view.window?.makeFirstResponder(table)
        NSAccessibility.post(element: table, notification: .layoutChanged)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    private func sourceLabel(_ item: RelatedPassage, compact: Bool = false) -> String {
        var path = compact ? item.url.lastPathComponent : relativePath(item.url)
        if item.isRetired { path += " · " + passageString("retiredSource") }
        guard repeatedFiles.contains(item.url), let line = item.sourceLine else { return path }
        return path + " · " + proposalReviewString("line", line)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let path = sourceLabel(item)
        let reason = passageString(item.reason.rawValue)
        let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
        box.tag = row
        box.state = selected.contains(row) ? .on : .off
        box.isEnabled = table.isEnabled
        box.isHidden = !eligible(row)
        box.setAccessibilityLabel(passageString(pinned ? "excerpt" : "attach") + " · " + path)
        if showsMap {
            let evidence =
                item.reason == .selection ? String(item.quote.prefix(100)) : previewForRow(row).shared ?? item.evidence
            let edge = [reason, evidence.map { "⁨" + $0 + "⁩" }, item.metadata]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return RelatedPassageMap(
                path: path, edge: edge, reason: item.reason, last: row == rows.count - 1, checkbox: box,
                heading: item.heading)
        }
        return DiscoverPassageCell(previewForRow(row), check: box) { [weak self] in
            guard let self, table.isEnabled else { return }
            open?(item)
        }
    }

    private func previewForRow(_ row: Int) -> DiscoverExcerpt {
        if let preview = previews[row] { return preview }
        let item = rows[row]
        let shared =
            row == 0
            ? sharedText
            : recommended.contains(row)
                ? wording?.shared(with: item.quote) : nil
        let preview = DiscoverExcerpt(
            item, path: sourceLabel(item), shared: shared,
            startsMore: pinned && !recommended.isEmpty && row == recommended.count + 1)
        previews[row] = preview
        return preview
    }

    private var lastWidth: CGFloat = 0

    @objc private func clipResized(_ notification: Notification) {
        if scroll.contentSize.width != lastWidth { view.needsLayout = true }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = scroll.contentSize.width
        guard width > 0, lastWidth != width else { return }
        lastWidth = width
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.setFrameSize(NSSize(width: width, height: table.frame.height))
            table.sizeLastColumnToFit()
            if !showsMap { table.noteHeightOfRows(withIndexesChanged: IndexSet(rows.indices)) }
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard !showsMap, rows.indices.contains(row) else { return 64 }
        let width = tableView.tableColumns.first?.width ?? tableView.bounds.width
        if heights.width != width { heights = (width, [:]) }
        if let height = heights.rows[row] { return height }
        let height = previewForRow(row).height(width: width)
        heights.rows[row] = height
        return height
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        for row in [lastSelection, table.selectedRow] where rows.indices.contains(row) {
            table.view(atColumn: 0, row: row, makeIfNecessary: false)?.needsDisplay = true
        }
        lastSelection = table.selectedRow
        updateActions()
    }

    @objc private func dismissPane() { dismiss?() }

    private var compactExplanation: String? {
        pinned && canDiscuss && !expanded && !transcript.subviews.isEmpty ? explainTitle : nil
    }

    private func compareConflict(_ pair: PassageConflict) {
        guard sourcesReady, !needsRecheck, let folder,
            let presentCanvas
        else { return }
        let source = rows[pair.first]
        let other = rows[pair.second]
        let current = { [weak self] in
            guard let self, sourcesReady, !needsRecheck, rows.indices.contains(pair.second),
                rows[pair.first].sameSource(as: source), rows[pair.second].sameSource(as: other)
            else { return false }
            return selected.contains(pair.second) && (pair.first == 0 || selected.contains(pair.first))
        }
        Task { [weak self] in
            async let firstValid = source.admitted(in: folder)
            async let secondValid = other.admitted(in: folder)
            let valid = await (firstValid, secondValid)
            guard let self, current() else { return }
            guard valid.0 && valid.1 else { return notice(passageString("changed")) }
            let pages = EvidencePages(
                source: source, related: [other],
                path: { [weak self] in self?.relativePath($0.url) ?? $0.url.lastPathComponent },
                onOpen: { [weak self] item in
                    guard current(), item.sameSource(as: source) || item.sameSource(as: other) else { return }
                    self?.open?(item)
                })
            if !presentCanvas(pages) { NSSound.beep() }
        }
    }

    private func updateActions() {
        conflicts.update(rows, checked: selected) { [weak self] item in
            self?.sourceLabel(item) ?? item.url.lastPathComponent
        }
        updateScopeTitle()
        updateScopeButton()
        updateWidget()
        let row = table.selectedRow
        show.isEnabled = rows.indices.contains(row) && table.isEnabled
        let mounted = !transcript.subviews.isEmpty
        let visible =
            canInclude && !body.isHidden && !(expanded && mounted) && !rows.isEmpty
            && (!pinned || !mounted || compactExplanation != nil)
        let title = compactExplanation
        let ready = visible && table.isEnabled && fits(selected)
        ask.isHidden = !visible || !pinned || !selected.isEmpty
        ask.isEnabled = ready
        ask.title = !ask.isHidden ? title ?? passageString(mounted ? "continue" : "ask") : passageString("ask")
        if offerSetup && pinned && !canDiscuss && !body.isHidden {
            ask.title = assistantString("setup.button")
            ask.isHidden = false
            ask.isEnabled = table.isEnabled
        }
        attach.isHidden = !visible || selected.isEmpty
        let attachTitle = passageString(pinned ? "discussPassages" : "attach")
        attach.title = !attach.isHidden ? title ?? attachTitle : attachTitle
        attach.isEnabled = ready
        for button in [ask, attach] where !button.isHidden && button.toolTip != button.title {
            let symbol =
                if title != nil { "sparkles" } else if offerSetup && !canDiscuss { "gearshape" } else {
                    pinned ? "bubble.left" : "paperclip"
                }
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.toolTip = button.title
        }

        updateEvidence(row)
        actionsHeight?.constant = attach.isHidden && ask.isHidden && show.isHidden ? 0 : 30
        guard !excerpt.isHidden else { return }
        guard previewRow != row, let text = excerpt.documentView as? NSTextView else { return }
        previewRow = row
        guard rows.indices.contains(row) else {
            text.string = ""
            return
        }
        let preview = previewForRow(row)
        text.setAccessibilityLabel(preview.path)
        text.textStorage?.setAttributedString(preview.body)
        text.scrollToBeginningOfDocument(nil)
    }

    /// The local launcher in Sources includes all matches. Only checked
    /// passages can accompany a cited reply, including in the wide layout.
    private func updateWidget() {
        guard let conversation else { return }
        guard pinned, canDiscuss, !preparingChat, table.isEnabled,
            let source = rows.first, source.reason == .selection
        else { return conversation.setEvidence(nil) }
        let matches = selected.sorted().compactMap { rows.indices.contains($0) ? rows[$0] : nil }
        let proposal = currentFix.flatMap { fix in
            (fixAction != nil || self.review.openFix != nil) && source.overlaps(fix.source)
                && matches.contains(where: { $0.overlaps(fix.evidence) }) ? fix : nil
        }
        let openDraft = proposal.map { fix in
            { [weak self] in
                guard let self, table.isEnabled, currentFix?.matches(fix) == true else { return }
                review.openFix?(fix)
            }
        }
        let action = proposal == nil ? primaryAction : fixAction
        let pages = EvidencePages(
            source: proposal?.source ?? source, related: proposal.map { [$0.evidence] } ?? matches,
            path: { [weak self] item in self?.relativePath(item.url) ?? item.url.lastPathComponent },
            focus: proposal == nil ? pinRange : nil, revision: pinRevision,
            suppliesDefinition: proposal != nil, fix: proposal,
            next: proposal == nil ? action : nil, widget: true, embedded: true, openDraft: openDraft,
            fixAction: proposal == nil ? nil : action, presentCanvas: presentCanvas,
            onOpen: { [weak self] item in
                guard let self, table.isEnabled else { return }
                guard let match = rows.first(where: { $0.overlaps(item) }) else { return }
                open?(match)
            })
        conversation.setEvidence(pages)
    }

    private func updateEvidence(_ row: Int) {
        guard !body.isHidden, table.isEnabled, rows.indices.contains(row) else {
            evidence.rootView = nil
            evidence.isHidden = true
            return
        }
        let selection = rows.first?.reason == .selection
        let source = selection ? rows[0] : rows[row]
        evidence.rootView = EvidencePages(
            source: source, related: selection ? Array(rows.dropFirst()) : [],
            path: { [weak self] item in self?.relativePath(item.url) ?? item.url.lastPathComponent },
            focus: selection ? pinRange : nil, revision: selection ? pinRevision : nil,
            launcherOnly: true, initialIndex: selection && rows.count > 2 && row > 0 ? row - 1 : nil,
            presentCanvas: presentCanvas,
            onOpen: { [weak self] item in
                guard let self, table.isEnabled, rows.contains(where: { $0.sameSource(as: item) }) else { return }
                open?(item)
            })
        evidence.isHidden = false
    }

    @objc private func toggle(_ button: NSButton) {
        guard table.isEnabled, eligible(button.tag) else { return }
        setIncluded(button.state == .on, row: button.tag)
        notifyScope()
    }

    private func notifyScope() {
        scopeChanged?(selected.sorted().map { rows[$0] })
    }

    // Narrowing is reversible only for this exact list. A manual change or
    // different evidence invalidates the old checks, even at the same size.
    private var canToggleScope: Bool {
        pinned && folder != nil && canAttach && !hasConversation && !body.isHidden
            && sourcesReady && !needsRecheck && !isChecking && (!selected.isEmpty || !previousChecks.isEmpty)
    }

    private func updateScopeButton() {
        scopeButton.isHidden = !canToggleScope
        if canToggleScope {
            scopeButton.title = passageString(selected.isEmpty ? "restoreSources" : "selectionOnly")
        }
    }

    @objc private func toggleScope() {
        guard canToggleScope else { return }
        let restore = previousChecks
        previousChecks = selected
        suggest(restore)
        notifyScope()
        NSAccessibility.post(element: status, notification: .valueChanged)
    }

    private func fits(_ chosen: Set<Int>) -> Bool {
        let scope = pinned && !rows.isEmpty ? chosen.union([0]) : chosen
        var seen = Set<URL>()
        return scope.reduce(0) { $0 + (seen.insert(rows[$1].url).inserted ? rows[$1].bytes.count : 0) }
            <= AssistantProject.maxBytes
    }

    // A single, labelled disclosure keeps evidence discoverable without
    // displacing the shared composer or opening a second conversation.
    private func updateScopeTitle() {
        guard !needsRecheck else { return }
        guard !disclosure.isHidden else {
            if preparingChat { introduction.stringValue = relatedString("searching") }
            introduction.isHidden = !preparingChat || isChecking
            return
        }
        let showSources = body.isHidden
        let title: String
        var hint = ""
        if showSources {
            if documentChat {
                title = passageString("sources") + (rows.isEmpty ? "" : " (\(rows.count))")
                hint = passageString("choosePassage")
            } else {
                let scope: String
                if selected.count == 1, let row = selected.first, rows.indices.contains(row) {
                    scope = sourceLabel(rows[row], compact: true)
                } else if selected.isEmpty {
                    scope = passageString("selection")
                } else {
                    scope = String.localizedStringWithFormat(passageString("includedPassages"), selected.count + 1)
                }
                title = folder == nil && checkFolder != nil ? scope : passageString("sources") + " · " + scope
                if historical {
                    hint = passageString("historical")
                } else if selected.isEmpty,
                    rows.dropFirst().contains(where: { $0.url == rows.first?.url || $0.isRetired })
                {
                    hint = passageString("manualContext")
                }
            }
        } else {
            title = passageString("backToChat")
        }
        introduction.stringValue = hint
        introduction.isHidden = hint.isEmpty
        ReaderChrome.configureAction(
            disclosure, title: title, symbol: showSources ? "doc.on.doc" : "chevron.backward")
        disclosure.title = title
        disclosure.imagePosition = .imageLeading
        if showSources, pinned {
            let paths =
                [pinTitle]
                + selected.sorted().compactMap {
                    rows.indices.contains($0) ? sourceLabel(rows[$0]) : nil
                }
            let context = passageString(
                folder == nil ? "selectionOnlyHelp" : selected.isEmpty ? "explainPinHint" : "explainHint")
            disclosure.toolTip = ([context] + paths).joined(separator: "\n")
        }
        disclosure.setAccessibilityHelp(disclosure.toolTip)
    }

    private func updateSelectionStatus() {
        if canInclude && !fits(selected) {
            status.stringValue = passageString("capacity")
        } else if pinned && folder != nil && rows.count > 1 && canAttach && selected.isEmpty && !partial
            && !historical
        {
            status.stringValue = passageString("selection")
        } else if !canAttach || selected.isEmpty {
            status.stringValue = statusHint
        } else {
            var hint: String
            if pinned, selected.count == 1, let row = selected.first {
                hint = passageString("selection") + " + ⁨" + sourceLabel(rows[row], compact: true) + "⁩"
            } else {
                hint =
                    pinned
                    ? String.localizedStringWithFormat(passageString("includedPassages"), selected.count + 1)
                    : proposalReviewString("selected", selected.count)
            }
            status.stringValue = (historical || partial) ? hint + "\n" + statusHint : hint
        }
    }

    private func eligible(_ row: Int) -> Bool {
        canAttach && rows.indices.contains(row) && rows[row].reason != .ambiguous && (!pinned || row != 0)
    }

    private func setIncluded(_ include: Bool, row: Int) {
        previousChecks.removeAll()
        if include { selected.insert(row) } else { selected.remove(row) }
        updateSelectionStatus()
        // Selecting another row already updates the actions.
        if table.selectedRow == row { return updateActions() }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    @objc private func add() {
        guard attach.isEnabled, !attach.isHidden else { return }
        if compactExplanation != nil {
            onExplain?()
            return
        }
        include?(selected.sorted().map { rows[$0] })
    }

    @objc private func refreshList() { reload?() }

    @objc private func openSource() {
        guard show.isEnabled, rows.indices.contains(table.selectedRow) else { return }
        open?(rows[table.selectedRow])
    }
}

extension RelatedPassage {
    fileprivate func overlaps(_ item: RelatedPassage) -> Bool {
        reason != .ambiguous && url == item.url && bytes == item.bytes
            && NSIntersectionRange(range, item.range).length > 0
    }
}
