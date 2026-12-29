import AppKit
import SwiftUI

/// One content surface per tab. Cover the document without moving it or
/// interrupting its editor, selection, comparison, or conversation.
@MainActor
extension ReaderWindow {
    var reviewContent: NSView? { reviewSurface?.content }
    var reviewContentTitle: String? { reviewSurface?.title }
    var evidenceContent: NSHostingView<EvidencePages>? { reviewSurface?.papers }
    var visibleReviewTitle: String? { evidenceContent?.rootView.title ?? reviewContentTitle }

    func presentEvidence(
        _ pages: EvidencePages, returningTo destination: String, onClose: @escaping () -> Void = {}
    ) -> NSView? {
        guard let window, window.attachedSheet == nil else { return nil }
        let host = NSHostingView(rootView: pages)
        host.sizingOptions = []
        host.identifier = .init("ExplorePaperCanvas")
        let report = reviewSurface.flatMap { $0.content === $0.papers ? nil : $0 }
        host.rootView = pages.canvas(
            returningTo: report?.title ?? destination,
            onNavigation: { [weak self] in self?.updateReturnTitle() },
            close: { [weak self, weak host] in
                if let host { self?.dismissEvidence(host) }
            },
            open: pages.onOpen)
        if let report {
            report.showPapers(host, onClose: onClose)
            updateTabTitle()
            updateReturnTitle()
        } else {
            presentReviewBrief(host, title: pages.title, onClose: onClose)
        }
        return host
    }

    func dismissEvidence(_ host: NSView) {
        if let saved = suspendedBrief, saved.papers === host {
            if saved.content === host { discardSuspendedBrief() } else { saved.closePapers() }
            return
        }
        guard let current = reviewSurface, current.papers === host else { return }
        if current.content === host {
            dismissCurrentContent()
        } else {
            current.closePapers()
            updateTabTitle()
            updateReturnTitle()
        }
    }

    /// A response arriving during a workspace visit belongs to Work. It must
    /// never replace an open discussion or steal focus from a reply.
    func presentAnalysis(_ view: NSView, pairSource: Bool, onClose: @escaping () -> Void) {
        if workspaceDestination == .work {
            if pairSource { keepDocumentBesideFindings() }
            presentReviewBrief(view, onClose: onClose)
        } else {
            discardSuspendedBrief()
            let report = ReviewContentSurface(content: view, title: assistantString("Findings"), onClose: onClose)
            report.needsSourceTab = pairSource
            suspendedBrief = report
        }
    }

    func presentReviewBrief(
        _ view: NSView, title: String = assistantString("Findings"),
        destination: ReaderWorkspaceDestination = .work, onClose: @escaping () -> Void
    ) {
        guard reviewContent !== view else { return }
        // Suspend the entire surface, including any open papers and zoom.
        // A visit to Comments must not close the underlying decision.
        if destination != .work, workspaceDestination == .work, let previous = reviewSurface {
            suspendedBrief = previous
            unmount(previous)
        } else {
            if destination == .work { discardSuspendedBrief() }
            dismissCurrentContent()
        }
        mount(ReviewContentSurface(content: view, title: title, onClose: onClose), destination: destination)
    }

    private func mount(_ surface: ReviewContentSurface, destination: ReaderWorkspaceDestination) {
        let pane = comparison.view
        surface.frame = pane.bounds
        surface.priorFocus = window?.firstResponder as? NSView
        workspaceDestination = destination
        if destination != .work {
            if destination == .comments || activePull == nil { coverDocumentInspector(true) }
            refreshWorkspaceToolbar()
        }
        reviewSurface = surface
        if destination == .work { activeAssistant?.analysis.refreshComments() }
        updateTabTitle()
        updateReturnTitle()
        if destination == .work { showDocumentTabs() }
        comparison.coverForReview(true)
        pane.addSubview(surface)
        if let focus = surface.priorFocus, focus.isDescendant(of: pane) {
            window?.makeFirstResponder(surface)
        }
    }

    func dismissReviewBrief(_ view: NSView) {
        if let saved = suspendedBrief, saved.content === view {
            suspendedBrief = nil
            saved.closePapers()
            return
        }
        guard let surface = reviewSurface, surface.content === view else { return }
        unmount(surface)
        surface.closePapers()
    }

    private func unmount(_ surface: ReviewContentSurface) {
        let focus = window?.firstResponder as? NSView
        let restore = focus?.isDescendant(of: surface) == true
        reviewSurface = nil
        if workspaceDestination != .work {
            workspaceDestination = .work
            coverDocumentInspector(false)
            refreshWorkspaceToolbar()
        }
        updateTabTitle()
        updateReturnTitle()
        surface.removeFromSuperview()
        comparison.coverForReview(false)
        if restore {
            if let prior = surface.priorFocus, prior.window === window, !prior.isHiddenOrHasHiddenAncestor {
                window?.makeFirstResponder(prior)
            } else if let writer {
                window?.makeFirstResponder(writer.visibleText)
            }
        }
    }

    func restoreWork() {
        let saved = suspendedBrief
        suspendedBrief = nil
        dismissCurrentContent()
        if let saved {
            if saved.needsSourceTab {
                saved.needsSourceTab = false
                keepDocumentBesideFindings()
            }
            mount(saved, destination: .work)
            activeAssistant?.revalidateSources()
            findingsSource?.refreshSummaryButton()
        }
    }

    private func discardSuspendedBrief() {
        let saved = suspendedBrief
        suspendedBrief = nil
        saved?.closePapers()
        saved?.onClose()
    }

    func closeReviewBrief() {
        discardSuspendedBrief()
        dismissCurrentContent()
    }

    private func dismissCurrentContent() {
        guard let surface = reviewSurface else { return }
        dismissReviewBrief(surface.content)
        surface.onClose()
    }
}

/// Keep a report mounted underneath its papers. Its selection, prepared
/// answers and scroll position belong to the same visit, including when
/// the reader opens an original in a neighbouring tab.
final class ReviewContentSurface: NSView {
    let content: NSView
    let title: String
    let onClose: () -> Void
    var needsSourceTab = false
    weak var priorFocus: NSView?
    private weak var reportFocus: NSView?
    private var nestedPapers: NSHostingView<EvidencePages>?
    private var onReturn: (() -> Void)?
    var papers: NSHostingView<EvidencePages>? { nestedPapers ?? (content as? NSHostingView<EvidencePages>) }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    init(content: NSView, title: String, onClose: @escaping () -> Void) {
        self.content = content
        self.title = title
        self.onClose = onClose
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        install(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showPapers(_ host: NSHostingView<EvidencePages>, onClose: @escaping () -> Void) {
        closePapers()
        reportFocus = window?.firstResponder as? NSView
        nestedPapers = host
        onReturn = onClose
        install(host)
        content.isHidden = true
        window?.makeFirstResponder(self)
    }

    func closePapers() {
        guard let nestedPapers else { return }
        self.nestedPapers = nil
        nestedPapers.removeFromSuperview()
        content.isHidden = false
        if let window, let focus = reportFocus, focus.window === window, !focus.isHiddenOrHasHiddenAncestor {
            window.makeFirstResponder(focus)
        }
        reportFocus = nil
        let notify = onReturn
        onReturn = nil
        notify?()
    }

    private func install(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: guide.topAnchor),
            view.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}
