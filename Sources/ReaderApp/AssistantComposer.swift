import AppKit

/// Presentation and editing of the one shared composer. It never submits a
/// question or changes the chat's provider, source or sharing preferences.
@MainActor
final class AssistantComposer {
    enum StaleSource {
        case files, unchanged, refresh, exploration, comparison, unavailable
        case decision(String)
    }

    private let panel: AssistantPanel
    private let destination: AssistantDestination
    private var provider: AssistantModel? { destination.provider }
    private var copyOnly: Bool { destination.copyOnly }
    var failure: AssistantFailure?
    var recovery: AssistantFailure.Recovery? { failure?.recovery }
    var notice: String? { didSet { failure = nil } }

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

    /// Keep the exact editable text separate from the trimmed question in
    /// the provider request. Stop and Retry must not discard Markdown indentation.
    struct Input {
        let text: String
        let selection: NSRange
    }

    var input: Input { Input(text: panel.question.string, selection: panel.question.selectedRange()) }

    func setDraft(_ text: String, selection: NSRange? = nil) {
        panel.question.resetDraftHistory()
        panel.question.string = text
        panel.question.setSelectedRange(selection ?? NSRange(location: text.utf16.count, length: 0))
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
            primary.setAccessibilityHelp(hint == title ? nil : hint)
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

    private struct Status {
        let message: String
        let action: String?

        init(_ message: String, action: String? = nil) {
            self.message = message
            self.action = action
        }
    }

    private func unavailable(_ reason: StaleSource) -> Status {
        switch reason {
        case .files:
            Status(
                assistantString("Some files are no longer available."),
                action: assistantString("Choose Markdown Files…"))
        case .unchanged: Status(assistantString("No changes or content available."))
        case .refresh: Status(assistantString("Source changed."), action: assistantString("Refresh Context"))
        case .exploration: Status(passageString("updated"))
        case .comparison: Status(assistantString("Reopen the comparison to refresh it."))
        case .unavailable: Status(assistantString("source.unavailable"))
        case .decision(let message): Status(message)
        }
    }

    private func status(
        activity: String?, blocked: Bool, stale: StaleSource?, hasRecentContext: () -> Bool
    ) -> Status {
        if let stale { return unavailable(stale) }
        if let activity { return Status(activity) }
        if oversized { return Status(assistantString("Please shorten your question.")) }
        guard provider != nil else {
            guard panel.ready else { return Status(notice ?? "") }
            let unavailable =
                destination.missingPreferenceTitle.map {
                    $0 + " · " + assistantString("Preferred assistant unavailable.")
                } ?? assistantString("No assistant available.")
            let message =
                copyOnly
                ? unavailable + " " + assistantString("Copy your question and context to use in another app.")
                : unavailable
            return Status(notice ?? message, action: assistantString("Rescan"))
        }
        if blocked { return Status(assistantString("Sending blocked. Use the lock to change sharing.")) }
        if destination.needsModelChoice {
            return Status(assistantString(destination.awaitsFirstModel ? "model.invalid" : "model.rejected"))
        }
        if let notice {
            let action: String? =
                switch recovery {
                case .setup: assistantString("setup.open")
                case .rescan: assistantString("Rescan")
                case .retry: pullRequestString("retry")
                case nil: nil
                }
            return Status(notice, action: panel.ready ? action : nil)
        }
        return Status(
            hasRecentContext() ? "" : assistantString("Last exchange too long to include. Ask a standalone question."))
    }

    private func submitTitle(busy: Bool) -> String {
        if busy { return assistantString("Stop") }
        if copyOnly { return assistantString("Copy Question and Context") }
        if provider == .onDevice { return assistantString("Ask") }
        guard let provider else { return assistantString("Send") }
        return assistantString("Send to %@").replacingOccurrences(of: "%@", with: provider.title)
    }

    func showSubmission(
        activity: String?, submitted: Bool, blocked: Bool, stale: StaleSource?, exploring: Bool,
        hasRecentContext: @autoclosure () -> Bool
    ) {
        let busy = activity != nil
        let title = submitTitle(busy: busy)
        if panel.submit.title != title {
            panel.submit.title = title
            // Stop also applies before a question moves to the transcript,
            // even with focus outside the text view.
            panel.submit.keyEquivalent = busy ? "\u{1B}" : ""
        }
        // During discovery Send waits for the recipient. Copying needs a completed scan.
        let canSend =
            stale == nil && !blocked && !destination.needsModelChoice
            && (destination.scanning ? !copyOnly : provider != nil || copyOnly)
        panel.submit.isEnabled = busy || (canSend && !oversized && !draft.isEmpty)
        let shortcut = !busy && canSend && !copyOnly && !oversized ? assistantString("↩ Send · ⇧↩ New line") : nil
        if panel.question.toolTip != shortcut {
            panel.question.toolTip = shortcut
            panel.question.setAccessibilityHelp(shortcut)
        }
        let state = status(activity: activity, blocked: blocked, stale: stale, hasRecentContext: hasRecentContext)
        let changed = panel.status.stringValue != state.message
        if changed {
            panel.status.stringValue = state.message
            panel.submit.setAccessibilityHelp(activity)
        }
        if let action = state.action, panel.recovery.title != action { panel.recovery.title = action }
        panel.recovery.isHidden = state.action == nil
        let issue: AssistantPanel.Issue?
        if stale != nil {
            issue = .stale
        } else if busy || provider == nil {
            issue = nil
        } else if blocked {
            issue = .blocked
        } else {
            let rejected = destination.needsModelChoice && !destination.awaitsFirstModel
            issue = failure != nil || rejected ? .failed : nil
        }
        panel.updateComposer(exploring: exploring, issue: issue, submitted: submitted)
        if changed && !state.message.isEmpty {
            NSAccessibility.post(element: panel.status, notification: .valueChanged)
        }
    }
}
