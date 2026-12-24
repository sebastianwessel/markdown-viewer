import AppKit

/// Presentation and editing of the one shared composer. It never submits a
/// question or changes the chat's provider, source or sharing preferences.
@MainActor
final class AssistantComposer {
    enum StaleSource { case files, unchanged, refresh, exploration, comparison, unavailable }

    private let panel: AssistantPanel
    private let destination: AssistantDestination
    private var provider: AssistantModel? { destination.provider }
    private var copyOnly: Bool { destination.copyOnly }
    var recovery: AssistantFailure.Recovery?
    var notice: String? { didSet { recovery = nil } }

    init(panel: AssistantPanel, destination: AssistantDestination) {
        self.panel = panel
        self.destination = destination
    }

    var oversized: Bool { panel.question.string.utf8.count > 2 * 1024 * 1024 }
    var draft: String { panel.question.string.trimmingCharacters(in: .whitespacesAndNewlines) }
    var editingDraft: Bool {
        if panel.question.isWritingToolsActive { return true }
        return panel.question.hasMarkedText()
    }

    func setDraft(_ text: String) {
        panel.question.resetDraftHistory()
        panel.question.string = text
        panel.question.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        panel.question.scrollRangeToVisible(panel.question.selectedRange())
    }

    func showReply(
        _ replying: AssistantReply?, files: [AssistantProject.File], names: String,
        canIncludeReplyFiles: Bool, pending: Bool, busy: Bool, stale: Bool
    ) {
        panel.replyBanner.isHidden = replying == nil || pending
        guard let replying else { return }
        panel.suggestions.isHidden = true
        let question = replying.pendingQuestion
        panel.replyTitle.stringValue = question
        panel.replyTitle.toolTip = names.isEmpty ? question : question + "\n" + names
        panel.replyFiles.title =
            files.isEmpty ? replyString("files") : String(format: replyString("count"), files.count)
        panel.replyFiles.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)
        panel.replyFiles.imagePosition = files.isEmpty ? .imageOnly : .imageLeading
        panel.replyFiles.setAccessibilityLabel(panel.replyFiles.title)
        panel.replyFiles.toolTip = names.isEmpty ? replyString("filesHelp") : replyString("filesHelp") + "\n" + names
        panel.replyFiles.setAccessibilityHelp(panel.replyFiles.toolTip)
        panel.replyTitle.setAccessibilityLabel(question)
        panel.replyFiles.isHidden = !canIncludeReplyFiles
        panel.replyFiles.isEnabled = !busy && !stale
        panel.replyCancel.isEnabled = !busy
    }

    func showActions(
        title: String, hint: String, offer: Bool, canSuggestEdits: Bool, canReset: Bool, canChangeProvider: Bool
    ) {
        if let primary = panel.suggestions.arrangedSubviews.first as? NSButton {
            primary.title = title
            primary.toolTip = hint
            primary.setAccessibilityLabel(title)
        }
        panel.suggestions.isHidden = !offer
        for case let button as NSButton in panel.suggestions.arrangedSubviews {
            button.isEnabled = offer
        }
        panel.providers.isEnabled = canChangeProvider
        panel.reset.isEnabled = canReset
        panel.reset.isHidden = !canReset
        panel.more.isHidden = !canReset
        panel.suggestEdits.isHidden = !canSuggestEdits
        panel.suggestEdits.imagePosition = provider?.externalProvider == nil ? .imageLeading : .imageOnly
    }

    private func showUnavailable(_ reason: StaleSource) {
        switch reason {
        case .files:
            panel.status.stringValue = assistantString("Some files are no longer available.")
            panel.recovery.title = assistantString("Choose Markdown Files…")
            panel.recovery.isHidden = false
        case .unchanged:
            panel.status.stringValue = assistantString("No changes or content available.")
        case .refresh:
            panel.status.stringValue = assistantString("Source changed.")
            panel.recovery.title = assistantString("Refresh Context")
            panel.recovery.isHidden = false
        case .exploration: panel.status.stringValue = passageString("updated")
        case .comparison: panel.status.stringValue = assistantString("Reopen the comparison to refresh it.")
        case .unavailable: panel.status.stringValue = assistantString("source.unavailable")
        }
    }

    func showSubmission(
        activity: String?, blocked: Bool, stale: StaleSource?, hasRecentContext: @autoclosure () -> Bool
    ) {
        let busy = activity != nil
        panel.recovery.isHidden = true
        if busy {
            panel.submit.title = assistantString("Stop")
        } else if copyOnly {
            panel.submit.title = assistantString("Copy Question and Context")
        } else if provider == .onDevice {
            panel.submit.title = assistantString("Ask")
        } else {
            panel.submit.title =
                provider.map { assistantString("Send to %@").replacingOccurrences(of: "%@", with: $0.title) }
                ?? assistantString("Send")
        }
        let tooLong = oversized
        let canSend = stale == nil && !blocked && !destination.scanning && (provider != nil || copyOnly)
        panel.submit.isEnabled = busy || (canSend && !tooLong && !draft.isEmpty)
        if let stale {
            showUnavailable(stale)
            return
        }
        if let activity {
            panel.status.stringValue = activity
            return
        }
        if tooLong {
            panel.status.stringValue = assistantString("Please shorten your question.")
            return
        }
        if panel.ready && provider == nil
            && !(copyOnly && destination.availability == .unsupported)
        {
            panel.recovery.title = assistantString("Rescan")
            panel.recovery.isHidden = false
        }
        if panel.ready, let recovery, !blocked, provider != nil {
            switch recovery {
            case .setup: panel.recovery.title = assistantString("setup.open")
            case .rescan: panel.recovery.title = assistantString("Rescan")
            case .retry: panel.recovery.title = pullRequestString("retry")
            }
            panel.recovery.isHidden = false
        }
        if provider == nil {
            if copyOnly {
                panel.status.stringValue =
                    notice ?? assistantString("Copy your question and context to use in another app.")
            } else if panel.ready {
                panel.status.stringValue =
                    notice
                    ?? assistantString(
                        !destination.hasModels ? "No assistant available." : "Preferred assistant unavailable.")
            } else {
                panel.status.stringValue = notice ?? ""
            }
            return
        }
        if blocked {
            panel.status.stringValue = assistantString("Sending blocked. Use the lock to change sharing.")
            return
        }
        if !hasRecentContext() {
            panel.status.stringValue =
                notice ?? assistantString("Last exchange too long to include. Ask a standalone question.")
        } else {
            panel.status.stringValue = notice ?? ""
        }
    }
}
