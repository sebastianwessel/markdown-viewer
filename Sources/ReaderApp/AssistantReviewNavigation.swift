import AppKit
import Combine
import CryptoKit
import SwiftUI

/// The conversation can fold its overview while preserving the review position.
/// Git highlights use the comparison's pinned model independently of that overview.
@MainActor
final class AssistantReviewNavigation: NSObject {
    private let panel: AssistantPanel
    var onPageChange: (() -> Void)?
    private var busy = false
    private var pending = false
    private var closed = false
    enum Invalidation {
        case source
        case decision(String)
    }

    private(set) var invalidation: Invalidation?
    var stale: Bool { invalidation != nil }
    private var isPull = false
    private var revision = ""
    private let document: URL

    private enum Page: String {
        case changes = "Highlights"
        case analysis = "Findings"
        case chat = "Conversation"
    }
    private var pages = [Page]()
    private var page: Page = .chat
    private var reviewPage: Page?
    private var changeBrowser: NSView?
    private var analysisView: NSView?
    private var mountedBrief: NSView?
    private var usesBrief: Bool { panel.onPresentBrief != nil }
    var hasBrief: Bool { mountedBrief != nil }
    private var chatVisible = true
    private(set) var analysis = AssistantOverview()
    private var summary: ReviewSummaryModel?
    private var progressObservation: AnyCancellable?
    private var session = AssistantMemory()
    // The same saved files can be reviewed for unrelated comments or PR
    // replies. Their validation callbacks belong to one discussion in this
    // tab. Preserve them on a scope switch, separately from file reviews.
    private var discussionReviews: [AssistantMemory.Key: AssistantOverview]?
    var hasDiscussion: Bool { discussionReviews != nil }
    private(set) var memoryKey: AssistantMemory.Key?

    init(panel: AssistantPanel, document: URL) {
        self.panel = panel
        self.document = document
        super.init()
        panel.modes.target = self
        panel.modes.action = #selector(changePage)
        panel.reviewDisclosure.target = self
        panel.reviewDisclosure.action = #selector(foldReview)
        for button in [panel.previousFinding, panel.nextFinding] {
            button.target = self
            button.action = #selector(stepFinding(_:))
        }
    }

    var comparisonRevision: String? { summary == nil ? nil : revision }
    var showingAnalysis: Bool { page == .analysis }

    func configure(summary: ReviewSummaryModel?, revision: String, pull: Bool) {
        if self.summary !== summary { changeBrowser = nil }
        self.summary = summary
        self.revision = revision
        isPull = pull
        detach()
        progressObservation = summary?.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
        }
    }

    func close() {
        closed = true
        unmountBrief()
        progressObservation = nil
    }

    func detach() {
        analysis.clearKnowledgeFixes()
        unmountBrief()
        memoryKey = nil
    }

    func replaceSelection() {
        // A new range can have exactly the same wording.
        session.forget(scope: .selection)
        detach()
    }

    func replaceProject(discussion: Bool) {
        discussionReviews = discussion ? [:] : nil
    }

    private func unmountBrief() {
        guard let view = mountedBrief else { return }
        mountedBrief = nil
        panel.onDismissBrief?(view)
    }

    private func closeBrief() {
        guard hasBrief else { return }
        page = .chat
        unmountBrief()
        if !closed { renderPages() }
    }

    func setChatVisible(_ visible: Bool) {
        chatVisible = visible
    }

    /// The caller stores this with the existing Back destination. A new
    /// answer, scope, provider or version must not resurrect the old review.
    func leaveBrief() -> (() -> Void)? {
        guard hasBrief else { return nil }
        let token = analysis.revision
        closeBrief()
        return { [weak self, weak analysis] in
            guard let self, self.analysis === analysis, self.analysis.revision == token,
                !self.closed, !self.stale, !self.busy, self.chatVisible
            else { return }
            self.showAnalysis()
            self.onPageChange?()
        }
    }

    func invalidate(_ reason: Invalidation) {
        invalidation = reason
        if let memoryKey {
            if memoryKey.scope == .project, hasDiscussion {
                discussionReviews?.removeAll()
            } else {
                session.forget(scope: memoryKey.scope)
            }
        }
        analysis.stale = true
    }

    func resetConversation() {
        if let memoryKey {
            if memoryKey.scope == .project, hasDiscussion {
                discussionReviews?[memoryKey] = nil
            } else {
                session.forget(memoryKey)
            }
        }
        detach()
    }

    func resetExploration() {
        session = AssistantMemory()
        detach()
    }

    func showConversation(preservingBrief: Bool = false) {
        if !preservingBrief || !hasBrief { page = .chat }
    }
    func showAnalysis(prepared: Bool = false, behindWorkspace: Bool = false) {
        page = usesBrief && (prepared || (!behindWorkspace && !chatVisible && !hasBrief)) ? .chat : .analysis
    }

    // Git navigation belongs to the pinned comparison. Opening it must not
    // replace a selected passage or broaden the scope of the next question.
    func showChanges() {
        guard !closed, !busy, let summary, summary.input != nil else { return }
        if changeBrowser == nil {
            let view = SummaryHost(rootView: ReviewSummaryPane(model: summary))
            view.sizingOptions = []
            changeBrowser = view
        }
        summary.load()
        page = .changes
        onPageChange?()
    }

    var onRecheck: (() -> Void)?
    var onOpenExistingReview: (() -> Bool)?

    @objc private func foldReview() {
        guard analysis.isAnalysis, !busy, !closed, page != .changes else { return }
        if page != .analysis, onOpenExistingReview?() == true { return }
        page = page == .analysis ? .chat : .analysis
        onPageChange?()
    }

    @objc private func changePage() {
        guard !closed, !busy, pages.indices.contains(panel.modes.indexOfSelectedItem) else { return }
        page = pages[panel.modes.indexOfSelectedItem]
        onPageChange?()
    }

    /// Rebuild the view and callbacks only for a newly selected thread.
    func activate(
        scope: AssistantConversation.Scope, provider: AssistantModel?, project: AssistantProject?,
        source: String, defaults: UserDefaults = .standard, isCurrent: @autoclosure () -> Bool,
        configure: (AssistantOverview) -> Void
    ) {
        #if APP_STORE
            let sessionID: UUID? = nil
            let routedModel: String? = nil
        #else
            let console = provider == .external(.opencode)
            let sessionID = console ? OpenCodeSession.shared.installation?.sessionID : nil
            let routedModel = console ? AssistantModelOptions.load(for: .opencode, defaults: defaults).model : nil
        #endif
        guard
            memoryKey?.scope != scope || memoryKey?.provider != provider
                || memoryKey?.sessionID != sessionID || memoryKey?.routedModel != routedModel
        else { return }
        let revisionKey = scope == .project ? project?.revision : nil
        let key = AssistantMemory.Key(
            document: document, revision: revision, scope: scope, provider: provider,
            digest: revisionKey ?? SHA256.hash(data: Data(source.utf8)), sessionID: sessionID, routedModel: routedModel)

        detach()
        memoryKey = key
        reviewPage = nil
        if scope == .project, hasDiscussion {
            analysis = discussionReviews?[key] ?? AssistantOverview()
            discussionReviews?[key] = analysis
        } else {
            analysis = session.overview(key) { AssistantOverview() }
        }
        invalidation = isCurrent() ? nil : .source
        analysis.stale = stale
        analysis.grouped = usesBrief
        analysis.isDiff = scope == .diff || scope == .diffExcerpts
        configure(analysis)
        let label =
            isPull && [.diff, .diffExcerpts].contains(scope)
            ? briefString("pull") : assistantString(scope.rawValue)
        let context =
            usesBrief
            ? AssistantBriefContext(
                scope: scope == .project ? label : label + " · " + document.lastPathComponent,
                project: scope == .project ? project : nil,
                showFiles: isPull ? panel.onReviewPull : nil,
                close: { [weak self, weak analysis] in
                    guard let self, self.analysis === analysis else { return }
                    self.closeBrief()
                },
                recheck: (scope == .document || (scope == .project && project?.excerptsOnly == false && !hasDiscussion))
                    ? { [weak self, weak analysis] in
                        guard let self, self.analysis === analysis, self.stale, self.hasBrief else { return }
                        self.onRecheck?()
                    } : nil
            ) : nil
        let view = NSHostingView(
            rootView: AssistantOverviewPane(model: analysis, briefContext: context) { [weak self, weak analysis] in
                guard let self, self.analysis === analysis, self.showingAnalysis else { return }
                self.foldReview()
            })
        view.sizingOptions = []
        analysisView = view
        page =
            page == .changes && changeBrowser != nil
            ? .changes : (analysis.isAnalysis && !usesBrief ? .analysis : .chat)
    }

    private var navigationPage: Page? {
        page == .chat ? (analysis.isAnalysis ? .analysis : reviewPage) : page
    }

    private var canStepFinding: Bool {
        !busy && !pending && !stale && !closed && navigationModel?.stale != true
    }

    private var navigationModel: AssistantOverview? {
        switch navigationPage {
        case .analysis: return analysis
        default: return nil
        }
    }

    private var navigationSummary: ReviewSummaryModel? {
        guard navigationPage == .changes, changeBrowser is SummaryHost,
            let summary, summary.available, !summary.showsOverview
        else { return nil }
        return summary
    }

    @objc private func stepFinding(_ sender: NSButton) {
        guard canStepFinding, let destination = navigationPage else { return }
        let delta = sender === panel.previousFinding ? -1 : 1
        if let model = navigationModel, !model.stale {
            model.go(to: model.selection + delta)
        } else if let summary = navigationSummary {
            summary.show((summary.position ?? 0) + delta, comment: false, snapshot: summary.input?.id)
        } else {
            return
        }
        guard !closed else { return }
        if page != destination {
            page = destination
            renderPages()
        }
        updateProgress()
    }

    func updateProgress() {
        let model = navigationModel
        let file = navigationSummary
        let hasCentralReview = usesBrief && model != nil
        let count = hasCentralReview ? 0 : (model?.total ?? file?.brief?.items.count ?? 0)
        let index = model?.selection ?? file?.position ?? 0
        let previous = file == nil ? overviewString("previous") : summaryString("previousHighlight")
        let next = file == nil ? overviewString("next") : summaryString("nextHighlight")
        for (button, title, enabled) in [
            (panel.previousFinding, previous, index > 0),
            (panel.nextFinding, next, index + 1 < count),
        ] {
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.isHidden = count < 2
            button.isEnabled = enabled && canStepFinding
        }
        let progress: String
        if hasCentralReview && hasBrief && model?.stale == true {
            progress = ""
        } else if hasCentralReview, let model, !model.stale, !model.loading {
            let open = hasBrief ? "" : model.openCountLabel
            let coverage = model.findings.partial ? overviewString("partial") : ""
            progress = [open, coverage].filter { !$0.isEmpty }.joined(separator: " · ")
        } else {
            progress = model?.progress ?? file?.progressText ?? ""
        }
        let prefix =
            !hasCentralReview && isPull && (memoryKey?.scope == .diff || memoryKey?.scope == .diffExcerpts)
            ? assistantString("Current file") + " · " : ""
        let label = progress.isEmpty ? "" : prefix + progress
        let position = String(format: overviewString("position"), index + 1, count)
        let hint = count > 1 && !progress.hasPrefix(position) ? position + " · " + label : label
        panel.progressLabel.stringValue = label
        panel.progressLabel.toolTip = hint
        panel.progressLabel.setAccessibilityValue(hint)
        panel.progressLabel.isHidden = label.isEmpty
    }

    func render(busy: Bool, pending: Bool) {
        self.busy = busy
        self.pending = pending
        renderPages()
    }

    private func renderPages() {
        pages = changeBrowser == nil ? [] : [.changes]
        pages.append(.chat)
        if !pages.contains(page) && !(page == .analysis && analysis.isAnalysis) { page = .chat }
        let active: Page = pending && !hasBrief ? .chat : page
        // The inspector can switch to Outline or Notes while the result
        // remains the active document. Don't open new results behind it.
        let central = usesBrief && active == .analysis
        if analysis.briefBusy != busy { analysis.briefBusy = busy }
        if central, let view = analysisView, mountedBrief !== view {
            mountedBrief = view
            panel.onPresentBrief?(view) { [weak self, weak view] in
                guard let self, let view, self.mountedBrief === view else { return }
                self.closeBrief()
            }
        } else if !central {
            unmountBrief()
        }
        let control = panel.modes
        let titles = pages.map { assistantString($0.rawValue) }
        let review = panel.reviewDisclosure
        let expanded = active == .analysis
        review.isHidden = !analysis.isAnalysis || active == .changes
        review.isEnabled = !busy
        let showDocument = usesBrief && memoryKey?.scope == .document
        review.title =
            showDocument
            ? assistantString("Findings") + " · " + document.lastPathComponent : assistantString("Findings")
        let symbol = usesBrief ? "rectangle.split.2x1" : (expanded ? "chevron.down" : "chevron.forward")
        review.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        review.contentTintColor = central ? .controlAccentColor : nil
        review.setAccessibilityExpanded(expanded)
        review.toolTip =
            usesBrief
            ? briefString(central ? "close" : "open")
            : assistantString(expanded ? "Conversation" : "Findings")
        review.setAccessibilityLabel(review.toolTip)
        panel.setPages(titles, progress: !review.isHidden)
        control.selectItem(at: pages.firstIndex(of: expanded ? .chat : active) ?? 0)
        control.isEnabled = !busy && !pending
        control.toolTip = control.titleOfSelectedItem
        if active != .chat { reviewPage = active }
        switch active {
        case .changes: panel.display(changeBrowser)
        case .analysis: panel.display(central ? nil : analysisView)
        case .chat: panel.display(nil)
        }
        if active != .chat && !central {
            panel.welcome.isHidden = true
            panel.transcript.isHidden = true
        }
        panel.scopeMenu.isEnabled = !busy
        updateProgress()
    }

}
