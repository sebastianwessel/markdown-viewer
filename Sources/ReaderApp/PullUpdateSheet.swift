import AppKit
import ReaderRendering

func pullUpdateString(_ key: String) -> String {
    localized(key, table: "PullUpdate")
}

@MainActor
final class PullUpdateSheet: NSObject, NSTextFieldDelegate {
    typealias Prepare = @MainActor () async throws -> PullUpdatePreview
    typealias Publish = @MainActor (PullUpdatePreview, String, String?) async throws -> PullUpdateResult

    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 510, height: 145),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let stack = NSStackView()
    private let title = NSTextField(labelWithString: pullUpdateString("title"))
    private let status = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField()
    private let path = NSTextField(labelWithString: "")
    private let singleFile = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var fileList: PullUpdateFileList?
    private var customMessage = false
    private let progress = NSProgressIndicator.smallSpinner()
    private let cancel = NSButton(title: reviewString("Cancel"), target: nil, action: nil)
    private let primary = NSButton(title: pullUpdateString("publish"), target: nil, action: nil)
    private let session: DocumentReviewSession
    private let publish: Publish
    private var loading: Task<Void, Never>?
    private var publishing = false
    private var preview: PullUpdatePreview?
    private var localCommit: String?
    private var pushedCommit: String?

    static func present(
        on parent: NSWindow, prepare: @escaping Prepare, publish: @escaping Publish,
        completion: @escaping (String) -> Void
    ) {
        guard parent.attachedSheet == nil else { return }
        let sheet = PullUpdateSheet(publish: publish)
        parent.beginSheet(sheet.panel) { _ in
            sheet.loading?.cancel()
            if let sha = sheet.pushedCommit { completion(sha) }
        }
        sheet.load(prepare)
    }

    private init(publish: @escaping Publish) {
        self.publish = publish
        let reader = ReaderView()
        reader.allowsRemoteImages = false
        session = DocumentReviewSession(reader: reader)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = panel.contentLayoutRect.size
        panel.title = pullUpdateString("title")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.isSelectable = true
        status.isSelectable = true
        status.preferredMaxLayoutWidth = 470
        summary.placeholderString = pullUpdateString("summary")
        summary.setAccessibilityLabel(pullUpdateString("summary"))
        summary.usesSingleLineMode = true
        summary.delegate = self
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        primary.isHidden = true
        primary.target = self
        primary.action = #selector(confirm)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(frame: panel.contentLayoutRect)
        panel.contentView = content
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        for row in [title, status, NSStackView(views: [progress, NSView(), cancel, primary])] as [NSView] {
            addRow(row)
        }
    }

    private func addRow(_ row: NSView, at index: Int? = nil) {
        stack.insertArrangedSubview(row, at: index ?? stack.arrangedSubviews.count)
        row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func load(_ prepare: @escaping Prepare) {
        status.stringValue = pullUpdateString("checking")
        progress.indicate(status.stringValue)
        loading = Task {
            do {
                let draft = try await prepare()
                guard !Task.isCancelled, let parent = panel.sheetParent else { return }
                progress.indicate(nil)
                show(draft, in: parent)
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func show(_ draft: PullUpdatePreview, in parent: NSWindow) {
        guard !draft.files.isEmpty else { return fail(PullUpdateError.changeRequired) }
        let multiple = draft.files.count > 1
        let size = parent.contentLayoutRect.size
        let minimum: CGFloat = multiple ? 780 : 520
        panel.contentMinSize = NSSize(width: minimum, height: 440)
        panel.setContentSize(
            NSSize(
                width: min(multiple ? 1180 : 960, max(minimum, size.width - 18)),
                height: min(720, max(440, size.height - 30))))
        title.stringValue = "\(draft.repository)  ·  #\(draft.number)  ·  \(draft.branch)"
        title.toolTip = title.stringValue
        let author = NSTextField(labelWithString: String(format: pullUpdateString("author"), draft.login, draft.email))
        for label in [path, author] {
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = label.stringValue
            label.isSelectable = true
        }
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        path.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        author.textColor = .secondaryLabelColor
        summary.stringValue = draft.message
        summary.isEditable = draft.pendingCommit == nil
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let message = NSStackView(views: [NSTextField(labelWithString: pullUpdateString("summary")), summary])
        let row = draft.selection.first ?? 0
        if multiple {
            let list = PullUpdateFileList(draft)
            fileList = list
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.documentView = list
            scroll.borderType = .bezelBorder
            let header = NSStackView(views: [list.controls, path])
            let review = NSStackView(views: [scroll, session.view])
            review.distribution = .fill
            session.view.setContentHuggingPriority(.init(1), for: .horizontal)
            addRow(header, at: 1)
            addRow(review, at: 2)
            NSLayoutConstraint.activate([
                scroll.widthAnchor.constraint(equalToConstant: 242),
                list.controls.widthAnchor.constraint(equalTo: scroll.widthAnchor),
                scroll.heightAnchor.constraint(equalTo: review.heightAnchor),
                session.view.heightAnchor.constraint(equalTo: review.heightAnchor),
            ])
            list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            list.onInspect = { [weak self] in self?.inspect($0) }
            list.onInclude = { [weak self] in self?.include($0) }
        } else {
            singleFile.target = self
            singleFile.action = #selector(toggleSingleFile)
            singleFile.state = draft.selection.isEmpty ? .off : .on
            singleFile.setAccessibilityLabel(draft.files[0].path)
            addRow(NSStackView(views: [singleFile, path]), at: 1)
            addRow(session.view, at: 2)
        }
        addRow(message, at: 3)
        addRow(author, at: 4)
        session.view.setContentHuggingPriority(.init(1), for: .vertical)
        panel.contentView?.layoutSubtreeIfNeeded()
        fileList?.scrollRowToVisible(row)
        preview = draft
        inspect(row)
        guard preview != nil else { return }
        if let commit = draft.pendingCommit {
            freezeSelection()
            offerRetry(commit, key: "pending")
        } else if let fileList {
            panel.makeFirstResponder(fileList)
        } else {
            summary.selectText(nil)
        }
        primary.isHidden = false
        validate()
    }

    private func inspect(_ row: Int) {
        guard let draft = preview, draft.files.indices.contains(row) else { return }
        let file = draft.files[row]
        path.stringValue = file.path
        path.toolTip = file.path
        let committed = (draft.pendingCommit ?? localCommit) != nil && draft.selection.contains(row)
        let current = pullUpdateString(committed ? "local" : "saved")
        session.showCheckpoint(
            root: draft.root, path: file.path, original: file.original, current: file.current, excerpt: "",
            labels: ("#\(draft.number) · \(draft.head.prefix(8))", current),
            rendering: session.isReady ? nil : .rendered)
        if session.reviewContexts.isEmpty && !publishing { finish(pullUpdateString("previewFailure")) }
    }

    @objc private func toggleSingleFile() {
        include(singleFile.state == .on ? [0] : [])
    }

    private func include(_ selection: IndexSet) {
        guard !publishing, localCommit == nil, var draft = preview else { return }
        draft.selection = selection
        preview = draft
        if !customMessage { summary.stringValue = draft.message }
        validate()
    }

    private func freezeSelection() {
        singleFile.isEnabled = false
        fileList?.freeze()
    }

    private var message: String { summary.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    func controlTextDidChange(_ notification: Notification) {
        customMessage = true
        validate()
    }

    private func validate() {
        guard !publishing, let preview else { return }
        primary.isEnabled =
            !preview.selection.isEmpty && (localCommit != nil || PullUpdatePreview.isValidSummary(message))
        if localCommit == nil {
            if !preview.selection.isEmpty && !primary.isEnabled {
                status.stringValue = pullRequestString("invalidSummary")
            } else {
                let key =
                    preview.selection.isEmpty ? "chooseFiles" : (preview.files.count == 1 ? "onlyFile" : "checkedFiles")
                status.stringValue = pullUpdateString(key) + " " + pullUpdateString("eligible")
            }
        }
        // AppKit can clear the Return equivalent when the field editor takes focus.
        if primary.isEnabled {
            primary.keyEquivalent = "\r"
            primary.keyEquivalentModifierMask = [.command]
        }
    }

    @objc private func confirm() {
        guard !publishing, let preview, primary.isEnabled, !primary.isHidden else { return }
        let text = message
        publishing = true
        freezeSelection()
        panel.makeFirstResponder(nil)
        summary.stringValue = text
        summary.isEditable = false
        primary.isEnabled = false
        cancel.isEnabled = false
        status.stringValue = pullUpdateString(localCommit == nil ? "publishing" : "pushing")
        progress.indicate(status.stringValue)
        Task {
            do {
                let result = try await publish(preview, text, localCommit)
                publishing = false
                progress.indicate(nil)
                cancel.isEnabled = true
                switch result {
                case .pushed(let sha):
                    pushedCommit = sha
                    finish(description("pushed", sha))
                case .indexFailure(let sha):
                    finish(description("indexFailure", sha))
                case .committed(let sha):
                    offerRetry(sha, key: "committed")
                case .uncertain(let sha):
                    offerRetry(sha, key: "uncertain")
                }
            } catch { fail(error) }
        }
    }

    private func description(_ key: String, _ sha: String) -> String {
        status.toolTip = sha
        return String(format: pullUpdateString(key), String(sha.prefix(12)))
    }

    private func offerRetry(_ sha: String, key: String) {
        let row = fileList?.selectedRow ?? 0
        let refresh = localCommit == nil && preview?.pendingCommit == nil && preview?.selection.contains(row) == true
        localCommit = sha
        if refresh { inspect(row) }
        report(description(key, sha))
        primary.title = pullUpdateString("retry")
        validate()
    }

    private func fail(_ error: Error) {
        publishing = false
        progress.indicate(nil)
        let errorMessage =
            (error as? LocalizedError)?.errorDescription
            ?? (error as? GitHubReviewError)?.message ?? pullUpdateString("unavailable")
        if let localCommit {
            finish(description("retained", localCommit) + " " + errorMessage)
        } else {
            finish(errorMessage)
        }
    }

    private func report(_ message: String) {
        status.stringValue = message
        NSAccessibility.post(
            element: status, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func finish(_ message: String) {
        freezeSelection()
        fileList?.isEnabled = false
        preview = nil
        cancel.title = gitHubReviewString("Done")
        cancel.isEnabled = true
        report(message)
        primary.isHidden = true
        panel.makeFirstResponder(cancel)
    }

    @objc private func close() {
        guard !publishing else { return }
        loading?.cancel()
        panel.sheetParent?.endSheet(panel)
    }
}

/// The highlighted row chooses the diff. Only checkmarks choose commit contents.
@MainActor
private final class PullUpdateFileList: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    let controls = NSStackView()
    private let count = NSTextField(labelWithString: "")
    private let all = NSButton(title: pullUpdateString("all"), target: nil, action: nil)
    private let none = NSButton(title: pullUpdateString("none"), target: nil, action: nil)
    private let paths: [String]
    private var checked: IndexSet
    private var frozen = false
    var onInspect: ((Int) -> Void)?
    var onInclude: ((IndexSet) -> Void)?

    init(_ draft: PullUpdatePreview) {
        paths = draft.files.map(\.path)
        checked = draft.selection
        super.init(frame: .zero)
        addTableColumn(NSTableColumn(identifier: .init("path")))
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        headerView = nil
        style = .fullWidth
        rowHeight = 28
        allowsEmptySelection = false
        delegate = self
        dataSource = self
        setAccessibilityLabel(pullUpdateString("files"))
        setAccessibilityHelp(pullUpdateString("fileHelp"))
        count.font = .systemFont(ofSize: 12, weight: .medium)
        controls.spacing = 6
        controls.addArrangedSubview(count)
        controls.addArrangedSubview(NSView())
        for button in [all, none] {
            button.controlSize = .small
            button.target = self
            button.action = #selector(changeAll(_:))
            controls.addArrangedSubview(button)
        }
        reloadData()
        updateControls()
    }

    required init?(coder: NSCoder) { nil }

    func freeze() {
        guard !frozen else { return }
        frozen = true
        updateControls()
    }

    private func updateControls(row: Int? = nil) {
        count.stringValue = String(format: pullUpdateString("selected"), checked.count, paths.count)
        all.isEnabled = !frozen && checked.count < paths.count
        none.isEnabled = !frozen && !checked.isEmpty
        // A full reload would move the highlighted file back to the first row.
        let rows = row.map { IndexSet(integer: $0) } ?? IndexSet(paths.indices)
        reloadData(forRowIndexes: rows, columnIndexes: [0])
    }

    @objc private func changeAll(_ button: NSButton) {
        guard !frozen else { return }
        checked = button === all ? IndexSet(integersIn: paths.indices) : []
        updateControls()
        onInclude?(checked)
    }

    @objc private func toggle(_ button: NSButton) {
        toggleRow(row(for: button))
    }

    private func toggleRow(_ row: Int) {
        guard !frozen, paths.indices.contains(row) else { return }
        checked.formSymmetricDifference(IndexSet(integer: row))
        updateControls(row: row)
        onInclude?(checked)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ",
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        {
            if !event.isARepeat { toggleRow(selectedRow) }
        } else {
            super.keyDown(with: event)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { paths.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if paths.indices.contains(selectedRow) { onInspect?(selectedRow) }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let path = paths[row]
        let cell = NSTableCellView()
        let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
        box.setAccessibilityLabel(path)
        box.state = checked.contains(row) ? .on : .off
        box.isEnabled = !frozen
        let label = NSTextField(labelWithString: path)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = NSStackView(views: [box, label])
        line.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(line)
        cell.textField = label
        cell.toolTip = path
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
            line.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5),
            line.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
