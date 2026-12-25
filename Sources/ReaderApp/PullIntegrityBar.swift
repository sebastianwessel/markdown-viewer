import AppKit
import ReaderRendering
import SwiftUI

func pullIntegrityString(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: localized(key, table: "PullIntegrity"), arguments: arguments)
}

/// Part of the existing approval sheet. A change to the checked material
/// revokes both the previous result and the decision to keep an exception.
@MainActor
final class PullIntegrityBar: NSStackView {
    private let progress = NSProgressIndicator.smallSpinner()
    private let warning = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let details = NSButton(title: "", target: nil, action: nil)
    private let keep = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var selection: PullUpdateIntegrity.Selection?
    private(set) var check: Task<Void, Never>?
    private var result: PullUpdateIntegrity?
    private var popover: NSPopover?

    let scope: ReviewSources.Scope
    var changed = {}
    var review: (KnowledgeIntegrity) -> Void = { _ in }
    var inspect: ((KnowledgeIndex.Issue) -> Void)?
    var include: (Int) -> Void = { _ in }

    init(scope: ReviewSources.Scope) {
        self.scope = scope
        super.init(frame: .zero)
        isHidden = true
        alignment = .centerY
        spacing = ReaderChrome.gap
        warning.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        warning.contentTintColor = .systemOrange
        warning.setAccessibilityElement(false)
        warning.isHidden = true
        label.setAccessibilityIdentifier("Outgoing.Status")
        label.font = .preferredFont(forTextStyle: .callout)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        details.target = self
        details.action = #selector(showDetails)
        keep.target = self
        keep.action = #selector(acknowledge)
        details.setAccessibilityIdentifier("Outgoing.Review")
        keep.setAccessibilityIdentifier("Outgoing.Keep")
        for item in [progress, warning, label, details, keep] as [NSView] { addArrangedSubview(item) }
    }

    required init?(coder: NSCoder) { nil }

    deinit { check?.cancel() }

    func stop() {
        check?.cancel()
        check = nil
        progress.indicate(nil)
        warning.isHidden = true
        popover?.close()
        popover = nil
        selection = nil
        result = nil
        isHidden = true
    }

    /// The caller also checks editor, account, grant and Git identity before
    /// writing. A stopped check can never approve a subsequent selection.
    func permits(_ draft: PullUpdatePreview) -> Bool {
        guard !draft.selection.isEmpty else {
            stop()
            return false
        }
        return permits(.changes(draft.selection, draft.topics.map(\.edits))) { [scope] in
            try PullUpdateIntegrity.check(draft, scope: scope)
        }
    }

    func permits(_ proposal: FileProposal) -> Bool {
        permits(.newPage) { [scope] in try PullUpdateIntegrity.check(proposal, scope: scope) }
    }

    private func permits(
        _ current: PullUpdateIntegrity.Selection, running action: @Sendable @escaping () throws -> PullUpdateIntegrity
    ) -> Bool {
        if selection != current {
            stop()
            selection = current
            keep.state = .off
            keep.isHidden = true
            details.isHidden = true
            isHidden = false
            guard scope.grant != nil else {
                label.stringValue = pullIntegrityString("noFolder")
                label.textColor = .secondaryLabelColor
                return true
            }
            label.textColor = .secondaryLabelColor
            label.stringValue = pullIntegrityString("checking")
            progress.indicate(label.stringValue)
            let task = Task.detached(priority: .userInitiated) { try action() }
            check = Task { [weak self] in
                let response = await withTaskCancellationHandler(
                    operation: { await task.result }, onCancel: { task.cancel() })
                guard !Task.isCancelled, let self else { return }
                self.finish(try? response.get())
                self.changed()
            }
        }
        return check == nil && (keep.isHidden || keep.state == .on)
    }

    private func finish(_ reading: PullUpdateIntegrity?) {
        check = nil
        progress.indicate(nil)
        result = reading
        let issues = reading?.report.issues ?? []
        let partial = reading?.report.partial != false
        let attention = partial || !issues.isEmpty
        warning.isHidden = !attention
        label.textColor = attention ? .labelColor : .secondaryLabelColor
        keep.isHidden = !attention
        keep.title = pullIntegrityString(partial ? "continue" : "keep")
        details.isHidden = !attention
        if let reading {
            let count = reading.report.index.coverage.checked
            var summary = partial ? pullIntegrityString("partial", count) : pullIntegrityString("clear", count)
            if let issue = issues.first {
                let lead = maintenanceString("worthChecking") + " · \(issues.count)"
                let example = issue.source.url.lastPathComponent
                summary = lead + " · " + (partial ? summary : example)
            }
            label.stringValue = summary
            details.title = issues.isEmpty ? pullRequestString("retry") : knowledgeString("reviewOptions")
        } else {
            label.stringValue = pullIntegrityString("failed")
            details.title = pullRequestString("retry")
        }
        // The confirmation may receive keyboard focus long after the one-time announcement.
        keep.setAccessibilityHelp(attention ? label.stringValue : nil)
        details.setAccessibilityHelp(attention ? label.stringValue : nil)
        if attention {
            NSAccessibility.post(
                element: label, notification: .announcementRequested,
                userInfo: [.announcement: label.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    @objc private func acknowledge() { changed() }

    @objc private func showDetails() {
        guard check == nil else { return }
        guard let result, !result.report.issues.isEmpty else {
            stop()
            changed()
            return
        }
        let panel = NSPopover()
        let content = PullIntegrityDetails(
            result: result,
            review: { [weak self, weak panel] in
                panel?.close()
                self?.review(result.report)
            },
            include: { [weak self, weak panel] index in
                panel?.close()
                self?.include(index)
            },
            inspect: inspect.map { action in
                { [weak panel] issue in
                    panel?.close()
                    action(issue)
                }
            })
        panel.contentViewController = NSHostingController(rootView: content)
        panel.behavior = .transient
        popover = panel
        panel.show(relativeTo: details.bounds, of: details, preferredEdge: .maxY)
    }
}

/// Show the exact text that would be published. Never pass a partial-file
/// projection to the writer as though it were a saved source.
private struct PullIntegrityDetails: View {
    let result: PullUpdateIntegrity
    let review: () -> Void
    let include: (Int) -> Void
    let inspect: ((KnowledgeIndex.Issue) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: pullIntegrityString("selection")).font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(result.report.issues) { issue in
                        Text(verbatim: knowledgeString(issue.kind.rawValue)).font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        let passages = [issue.source] + issue.related
                        ForEach(passages.indices, id: \.self) { i in
                            let passage = passages[i]
                            VStack(alignment: .leading, spacing: 3) {
                                let path = CheckpointFile.path(of: passage.url, in: result.report.index.root)
                                Text(verbatim: path ?? passage.url.lastPathComponent)
                                    .font(.callout).foregroundStyle(.secondary)
                                Text(verbatim: passage.quote).textSelection(.enabled)
                            }
                        }
                        if let candidate = result.companion, candidate.issue == issue.id {
                            ReviewPassage(text: candidate.replacement, added: true)
                            Button(pullIntegrityString("include", candidate.path)) { include(candidate.index) }
                        }
                        if let inspect {
                            Button(pullIntegrityString("inspect")) { inspect(issue) }
                                .accessibilityHint(
                                    CheckpointFile.path(of: issue.source.url, in: result.report.index.root)
                                        ?? issue.source.url.lastPathComponent)
                        }
                        Divider()
                    }
                }
            }
            if result.matchesSavedPages {
                Button(pullIntegrityString("fix"), action: review)
                    .help(pullIntegrityString("return"))
            } else if result.companion == nil {
                Text(verbatim: pullIntegrityString("different")).foregroundStyle(.secondary)
            }
        }.padding().frame(width: 375, height: 325)
    }
}
