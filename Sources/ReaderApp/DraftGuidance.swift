import AppKit
import ReaderRendering

extension WritingWindow {
    func guideAppliedEdit(at location: Int, replacement: String, fix: KnowledgeFix? = nil) {
        let span = NSRange(location: location, length: MarkdownDraft.normalized(replacement).utf16.count)
        guard NSMaxRange(span) <= editor.string.utf16.count else { return }
        editor.setSelectedRange(span)
        editor.scrollRangeToVisible(span)
        guard reviewComment == nil, hasChanges else { return }
        guidance?.dismiss()
        guidance = DraftGuidance(writer: self, fix: fix)
        host?.makeFirstResponder(editor)
    }
}

/// A transient next step for a reviewed change. An edit, Undo, Save As or a
/// tab closing must never leave a successful check on different wording.
@MainActor
final class DraftGuidance {
    private weak var writer: WritingWindow?
    private let fix: KnowledgeFix?
    private let bar = NSTitlebarAccessoryViewController()
    private let action = NSButton()
    private let symbol = NSImageView()
    private let message = NSTextField(labelWithString: "")
    private var verification: Task<Void, Never>?
    private let progress = NSProgressIndicator.smallSpinner()
    enum Status: String { case unsaved, checking, verified, recheck, saved, reverted }
    private(set) var status = Status.unsaved
    private(set) var recordedTopic: String?
    private(set) var group: AssistantDraftGroup?
    private var reviewGroup = false

    init(writer: WritingWindow, fix: KnowledgeFix?) {
        self.writer = writer
        self.fix = fix
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        action.target = self
        action.action = #selector(advance)
        action.identifier = .init("DraftGuidanceAction")
        action.bezelStyle = .rounded
        let close = ReaderActionButton()
        ReaderChrome.configureAction(close, title: knowledgeFixString("dismiss"), symbol: "xmark")
        close.target = self
        close.action = #selector(dismiss)
        close.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        close.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize).isActive = true
        progress.sizeToFit()
        symbol.setAccessibilityElement(false)
        symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
        action.setContentHuggingPriority(.required, for: .horizontal)
        action.setContentCompressionResistancePriority(.required, for: .horizontal)
        // Keep the action with the message. Only the space before Dismiss grows.
        message.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let stack = NSStackView(views: [progress, symbol, message, action, NSView(), close])
        stack.spacing = ReaderChrome.gap
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 12)
        stack.distribution = .fill
        stack.alignment = .centerY
        stack.frame = NSRect(x: 0, y: 0, width: writer.host?.frame.width ?? 0, height: 36)
        stack.autoresizingMask = [.width]
        bar.view = stack
        show(.unsaved)
        updateVisibility()
    }

    func recorded(in topic: String) {
        recordedTopic = topic
        if status == .unsaved { show(status) }
    }

    func join(_ group: AssistantDraftGroup) {
        guard let writer, writer.guidance === self, fix == nil else { return }
        self.group = group
        group.register(writer)
    }

    func showGroup(_ notice: String, action title: String?, busy: Bool, review: Bool) {
        guard let writer else { return }
        reviewGroup = review
        let reverted = status == .reverted && !writer.hasChanges
        if !reverted { show(busy ? .checking : writer.hasChanges ? .unsaved : .saved) }
        message.stringValue = notice
        message.toolTip = notice
        message.setAccessibilityLabel(notice)
        action.title = title ?? ""
        action.isHidden = title == nil
        updateVisibility()
    }

    private func show(_ state: Status) {
        status = state
        let text = knowledgeFixString(state.rawValue)
        message.stringValue = text
        message.toolTip = text
        message.setAccessibilityLabel(text)
        message.setAccessibilityHelp(nil)
        if state == .unsaved, let recordedTopic {
            // A comment's topic can quote the original, now superseded, instruction.
            let origin = String(format: suggestionString("recorded"), "⁨" + recordedTopic + "⁩")
            message.toolTip = text + "\n" + origin
            message.setAccessibilityHelp(origin)
        }
        let icon: String
        let title: String?
        switch state {
        case .unsaved:
            icon = "pencil"
            title = writingString("save")
        case .checking, .reverted:
            icon = "doc"
            title = nil
        case .recheck:
            icon = "exclamationmark.triangle"
            title = decisionString("retry")
        case .verified, .saved:
            icon = "checkmark.circle"
            title =
                writer?.reviewPull != nil && writer?.readerOwner?.canUpdatePullRequest == true
                ? proposalReviewString("title") : nil
        }
        symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        symbol.contentTintColor =
            state == .recheck ? .systemOrange : state == .verified ? .systemGreen : .secondaryLabelColor
        action.title = title ?? ""
        action.isHidden = title == nil
        updateProgress()
    }

    func updateProgress() {
        let saving = writer?.isSaving == true
        let checking = status == .checking
        let active = saving || checking
        action.isEnabled = !active
        symbol.isHidden = active || group != nil
        progress.indicate(saving ? writingString("save") : checking ? knowledgeFixString("checking") : nil)
    }

    @objc private func advance() {
        guard let writer, writer.canPerformCommands, writer.guidance === self, writer.readerOwner?.reviewContent == nil
        else { return }
        if let group {
            group.advance(from: writer, review: reviewGroup)
        } else if status == .recheck {
            saved()
        } else if writer.hasChanges {
            writer.save(asCopy: false) { _ in }
        } else if writer.reviewPull != nil, let reader = writer.readerOwner, reader.canUpdatePullRequest {
            reader.updatePullRequest()
        }
    }

    func edited() {
        verification?.cancel()
        guard let writer else { return }
        if let group, group.isApprovedSave(writer) {
            status = .checking
            group.recheckSaved()
            return
        }
        if writer.hasChanges { show(.unsaved) } else { status = .reverted }
        group?.refresh()
        updateVisibility()
    }

    /// Keep the check alive while a person reads a discussion, but only
    /// offer a document action alongside the document it affects.
    func updateVisibility() {
        guard let writer, let host = writer.host else { return }
        let visible = status != .reverted && writer.readerOwner?.reviewContent == nil
        if let index = host.titlebarAccessoryViewControllers.firstIndex(of: bar) {
            if !visible { host.removeTitlebarAccessoryViewController(at: index) }
        } else if visible {
            host.addTitlebarAccessoryViewController(bar)
        }
    }

    func revalidateSavedFiles() {
        if let group { return group.revalidateOnFocus() }
        guard status == .verified, let fix, let saved = writer?.draft.savedBytes else { return }
        if !fix.evidence.current || !ReaderFileData.matchesSingleLink(fix.source.url, bytes: saved) {
            show(.recheck)
        }
    }

    func saved() {
        verification?.cancel()
        guard let writer, !writer.hasChanges else { return }
        if let group { return group.saved(writer) }
        guard let fix else {
            if writer.reviewPull == nil { dismiss() } else { show(.saved) }
            return
        }
        guard let owner = writer.readerOwner, let root = owner.knowledgeRoot,
            let identity = ProjectFolderIdentity(root), let saved = writer.draft.savedBytes
        else { return show(.recheck) }
        show(.checking)
        let session = owner.knowledgeSession
        verification = Task { [weak self, weak writer] in
            let index = try? await session.reconcile(root, authorizedBy: identity)
            guard !Task.isCancelled, let self, let writer, writer.guidance === self, !writer.hasChanges else { return }
            verification = nil
            let verified =
                writer.readerOwner?.knowledgeRoot == root && writer.readerOwner?.knowledgeSession === session
                && index?.confirms(fix) == true && fix.evidence.current && writer.draft.savedBytes == saved
                && ReaderFileData.matchesSingleLink(fix.source.url, bytes: saved)
            show(verified ? .verified : .recheck)
        }
    }

    @objc func dismiss() {
        verification?.cancel()
        let previous = group
        group = nil
        previous?.refresh()
        if let host = writer?.host, let index = host.titlebarAccessoryViewControllers.firstIndex(of: bar) {
            host.removeTitlebarAccessoryViewController(at: index)
        }
        if writer?.guidance === self { writer?.guidance = nil }
    }
}
