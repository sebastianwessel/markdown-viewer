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
        let size = parent.contentLayoutRect.size
        panel.contentMinSize = NSSize(width: 520, height: 420)
        panel.setContentSize(
            NSSize(width: min(960, max(520, size.width - 18)), height: min(690, max(420, size.height - 30))))
        title.stringValue = "\(draft.repository)  ·  #\(draft.number)  ·  \(draft.branch)"
        title.toolTip = title.stringValue
        let path = NSTextField(labelWithString: draft.path)
        let author = NSTextField(labelWithString: String(format: pullUpdateString("author"), draft.login, draft.email))
        for label in [path, author] {
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = label.stringValue
            label.isSelectable = true
        }
        path.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        author.textColor = .secondaryLabelColor
        summary.stringValue = draft.message
        summary.isEditable = draft.pendingCommit == nil
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let message = NSStackView(views: [NSTextField(labelWithString: pullUpdateString("summary")), summary])
        addRow(path, at: 1)
        addRow(session.view, at: 2)
        addRow(message, at: 3)
        addRow(author, at: 4)
        session.view.setContentHuggingPriority(.init(1), for: .vertical)
        panel.contentView?.layoutSubtreeIfNeeded()
        let current = pullUpdateString(draft.pendingCommit == nil ? "saved" : "local")
        session.showCheckpoint(
            root: draft.root, path: draft.path, original: draft.original, current: draft.current, excerpt: "",
            labels: ("#\(draft.number) · \(draft.head.prefix(8))", current), rendering: .rendered)
        guard session.isReady, session.reviewContexts.count == 2 else {
            finish(pullUpdateString("previewFailure"))
            return
        }
        preview = draft
        if let commit = draft.pendingCommit {
            offerRetry(commit, key: "pending")
        } else {
            summary.selectText(nil)
        }
        primary.isHidden = false
        validate()
    }

    private var message: String { summary.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    func controlTextDidChange(_ notification: Notification) { validate() }

    private func validate() {
        guard !publishing, preview != nil else { return }
        primary.isEnabled = localCommit != nil || PullUpdatePreview.isValidSummary(message)
        if localCommit == nil {
            status.stringValue = primary.isEnabled ? pullUpdateString("onlyFile") : pullRequestString("invalidSummary")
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
        localCommit = sha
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
