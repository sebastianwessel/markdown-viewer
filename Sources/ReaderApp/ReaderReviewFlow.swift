import AppKit
import ReaderRendering

/// Owns the lifetime of a single window's review. Closing the reader cancels
/// its request, and only the waiting session can receive the explicit reply.
@MainActor
final class ReaderReviewFlow {
    private weak var sidebar: ReviewSidebar?
    private weak var window: NSWindow?
    private weak var controller: ReviewController?
    private var request: ReviewBridge?
    private weak var agentSheet: NSWindow?
    private var load: Task<Void, Never>?
    private var inspection: Task<Void, Never>?
    private var root: URL?
    private var document: URL?
    private(set) var hasChanges = false
    var isWaiting: Bool { request != nil }
    var onAgentChange: ((Bool) -> Void)?
    var onRefresh: (() -> Void)?
    var onHandoffStatusChange: (() -> Void)?
    var branchScope: (() -> ReviewBranchScope?)?
    private var grantID: ProjectFolderIdentity?
    private var grant: URL?
    var projectGrant: URL? {
        get { grantID != nil && grant.flatMap(ProjectFolderIdentity.init) == grantID ? grant : nil }
        set {
            grant = newValue
            grantID = newValue.flatMap(ProjectFolderIdentity.init)
        }
    }
    var hasGitHubOrigin: ((URL) -> Bool)?
    var preferredPull: (() -> GitHubReviewClient.Pull?)?

    func bind(window: NSWindow, sidebar: ReviewSidebar, controller: ReviewController) {
        self.window = window
        self.sidebar = sidebar
        self.controller = controller
        controller.prepareReview = { [weak self] in self?.present(checking: false) }
        controller.checkChanges = { [weak self] in self?.present(checking: true) }
        sidebar.actions.onPrepare = controller.prepareReview
        sidebar.actions.onHistory = controller.checkChanges
        sidebar.actions.onCancel = { [weak self] in self?.cancelRequest() }
        sidebar.actions.onNoChanges = { [weak self] in self?.confirmNoRequests() }
    }

    func navigate(root: URL, document: URL?) {
        guard self.root != root || self.document != document else { return }
        load?.cancel()
        load = nil
        self.document = document
        if let request, request.documentURL != document { cancelRequest() }
        controller?.reviewRoot = request == nil ? root : nil
        if self.root != root {
            self.root = root
            reflectChange((exists: false, changed: false))
            inspect()
        }
    }

    func receive(_ bridge: ReviewBridge) {
        guard request == nil, controller?.isComposing != true, window?.attachedSheet == nil,
            bridge.documentURL == document
        else {
            bridge.cancel()
            return
        }
        request = bridge
        controller?.isWaiting = true
        onAgentChange?(true)
        controller?.reviewRoot = nil
        sidebar?.actions.setAgent(bridge.documentURL.lastPathComponent)
        sidebar?.showNotes()
        bridge.onCancel = { [weak self, weak bridge] in
            if self?.request === bridge { self?.cancelRequest() }
        }
    }

    func close() {
        inspection?.cancel()
        load?.cancel()
        cancelRequest()
    }

    private func cancelRequest() {
        guard let bridge = request else { return }
        request = nil
        load?.cancel()
        load = nil
        if let sheet = agentSheet, let parent = sheet.sheetParent {
            parent.endSheet(sheet, returnCode: .cancel)
        }
        agentSheet = nil
        bridge.cancel()
        controller?.isWaiting = false
        controller?.reviewRoot = root
        sidebar?.actions.setAgent(nil)
        onAgentChange?(false)
    }

    private func confirmNoRequests() {
        guard controller?.isComposing != true, let window, window.attachedSheet == nil, let request else { return }
        let alert = NSAlert()
        alert.messageText = sidebarString("Finish without requests?")
        alert.informativeText =
            request.documentURL.lastPathComponent + "\n\n"
            + sidebarString("Return a short acknowledgment. No notes or document content will be sent.")
        alert.addButton(withTitle: sidebarString("Finish Review"))
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        agentSheet = alert.window
        alert.beginSheetModal(for: window) { [weak self, weak request] response in
            guard let self, let request, response == .alertFirstButtonReturn, self.request === request else { return }
            do {
                try request.send("Review complete. No requests were submitted.")
                agentSheet = nil
                cancelRequest()
            } catch { window.presentError(error) }
        }
    }

    func inspect(returning: Bool = false) {
        guard let root else { return }
        inspection?.cancel()
        inspection = Task { [weak self] in
            let check = Task.detached(priority: .utility) { [projectGrant = self?.projectGrant] in
                Self.historyStatus(root: root, projectGrant: projectGrant)
            }
            let status = await withTaskCancellationHandler(
                operation: { await check.value }, onCancel: { check.cancel() })
            guard !Task.isCancelled else { return }
            self?.reflectChange(status)
            if returning && status.changed { self?.onRefresh?() }
        }
    }

    nonisolated static func historyStatus(root: URL, projectGrant: URL? = nil) -> (exists: Bool, changed: Bool) {
        let store = ReviewCheckpointStore(root: root, projectGrant: projectGrant)
        // Keep history reachable for diagnostics even if no saved snapshot could be read.
        var unreadable = false
        do {
            guard let latest = try store.latest(onUnreadable: { unreadable = true }) else { return (unreadable, false) }
            return (true, store.needsReview(latest))
        } catch { return (true, false) }
    }

    private func reflectChange(_ status: (exists: Bool, changed: Bool)) {
        let changed = status.changed
        let notify = hasChanges != changed
        hasChanges = changed
        controller?.hasReviewHistory = status.exists
        sidebar?.actions.setChanged(changed, historyAvailable: status.exists)
        sidebar?.indicateChanges(changed)
        if notify { onHandoffStatusChange?() }
    }

    func present(checking: Bool) {
        guard !checking || !isWaiting, controller?.isComposing != true, let root, let window,
            window.attachedSheet == nil, load == nil
        else { return }
        let bridge = request
        let file = bridge?.documentURL
        let branch = bridge == nil ? branchScope?() : nil
        load = Task { [weak self, weak window] in
            let read = Task.detached(priority: .userInitiated) {
                try ReviewDraft.collect(root: root, restrictedTo: file, branch: branch)
            }
            let result = await withTaskCancellationHandler(
                operation: { await read.result }, onCancel: { read.cancel() })
            guard let self, !Task.isCancelled, let window else { return }
            load = nil
            guard controller?.isComposing != true, window.attachedSheet == nil, bridge === request,
                bridge != nil || branchScope?() == branch
            else { return }
            do {
                let drafts = try result.get()
                if bridge != nil, drafts.isEmpty {
                    confirmNoRequests()
                    return
                }
                let workspace = makeWorkspace(root: root, drafts: drafts, checking: checking)
                if bridge != nil { agentSheet = workspace.window }
                workspace.present(in: window)
            } catch { window.presentError(error) }
        }
    }

    func makeWorkspace(root: URL, drafts: [ReviewDraft], checking: Bool) -> ReviewWorkspace {
        let branch = request == nil ? branchScope?() : nil
        let pull = branch?.isReady == true ? preferredPull?() : nil
        let workspace = ReviewWorkspace(
            root: root, drafts: drafts, checking: checking,
            store: ReviewCheckpointStore(root: root, projectGrant: projectGrant), branch: branch,
            prefersGitHub: pull != nil)
        workspace.activeDocumentURL = document
        if let request {
            workspace.onReturnFeedback = { [weak self, weak request] text in
                guard let self, let request, self.request === request else { throw CancellationError() }
                try request.send(text)
                // Successful handoff closes its own preview after recording the snapshot.
                agentSheet = nil
                cancelRequest()
            }
        }
        if request == nil, ReaderDistribution.current.supportsExternalTools, hasGitHubOrigin?(root) == true {
            workspace.onGitHub = { parent, selection, completion in
                GitHubReviewSheet.present(
                    on: parent, root: root, drafts: selection, preferredPull: pull, completion: completion)
            }
        }
        workspace.onCompare = { parent, _, evidence in
            let comparison = CheckpointComparisonSheet(root: root, evidence: evidence)
            comparison.present(on: parent)
        }
        workspace.onDecision = { [weak self] item, decision in
            guard decision == .accepted || decision == .reopen else { return }
            let url = root.appendingPathComponent(item.path).standardizedFileURL
            guard CheckpointFile.path(of: url, in: root) == item.path, url.resolvingSymlinksInPath().path == url.path
            else { throw CocoaError(.fileReadNoPermission) }
            try ReviewDraft.setResolved(decision == .accepted, for: item.note, at: url)
            if self?.document == url { self?.controller?.reload() }
        }
        workspace.onClose = { [weak self] in
            self?.controller?.reload()
            self?.onRefresh?()
            self?.inspect()
        }
        return workspace
    }
}

/// Keep the review and its selected request underneath this file comparison.
/// Raw source exposes link targets, front matter and formatting-only changes.
@MainActor
final class CheckpointComparisonSheet: NSWindowController {
    let session = DocumentReviewSession(reader: ReaderView())

    init(root: URL, evidence: ReviewEvidence, sinceVisit: Bool = false) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 490, height: 320)
        panel.title = sinceVisit ? timelineString("sinceVisit") : sidebarString("Since handoff")
        let name = NSTextField(labelWithString: sinceVisit ? panel.title + " · " + evidence.path : evidence.path)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let done = NSButton(title: sidebarString("Done"), target: self, action: #selector(finish))
        done.keyEquivalent = "\u{1b}"
        let view = session.view
        let body = NSView(frame: panel.contentLayoutRect)
        panel.contentView = body
        for element in [name, done, view] as [NSView] {
            element.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(element)
        }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
            name.centerYAnchor.constraint(equalTo: done.centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -12),
            done.topAnchor.constraint(equalTo: body.topAnchor, constant: 12),
            done.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -14),
            view.topAnchor.constraint(equalTo: done.bottomAnchor, constant: 8),
            view.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
        body.layoutSubtreeIfNeeded()
        session.showCheckpoint(
            root: root, path: evidence.path, original: evidence.original,
            current: evidence.current, excerpt: evidence.after,
            labels: sinceVisit ? (timelineString("previousVisit"), timelineString("now")) : nil,
            rendering: sinceVisit ? .rendered : .raw)
    }

    required init?(coder: NSCoder) { nil }

    func present(on parent: NSWindow) {
        guard let window, parent.attachedSheet == nil else { return }
        let size = parent.contentLayoutRect.size
        window.setContentSize(
            NSSize(
                width: min(940, max(490, size.width - 18)),
                height: min(670, max(320, size.height - 30))))
        parent.beginSheet(window) { [self] _ in self.window?.orderOut(nil) }
    }

    @objc private func finish() {
        if let window { window.sheetParent?.endSheet(window) }
    }
}
