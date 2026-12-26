import AppKit
import Combine
import ReaderRendering

/// Keep the action in one place. With the file list collapsed, surface only
/// actionable results in the window, without moving the caret or opening a tab.
@MainActor
final class IntegrityIndicator {
    private(set) weak var session: KnowledgeIntegritySession?
    private weak var owner: ReaderWindow?
    private weak var item: NSSplitViewItem?
    private let button: NSButton
    private var observation: AnyCancellable?
    private var collapse: NSKeyValueObservation?
    private var accessory: NSTitlebarAccessoryViewController?
    private weak var accessoryAction: NSButton?
    private var dismissed = false

    init(session: KnowledgeIntegritySession, owner: ReaderWindow, item: NSSplitViewItem, button: NSButton) {
        self.session = session
        self.owner = owner
        self.item = item
        self.button = button
        collapse = item.observe(\.isCollapsed) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, let state = self.session?.state else { return }
                self.render(state)
            }
        }
        observation = session.$state.sink { [weak self] state in
            if state == .working { self?.dismissed = false }
            self?.render(state)
        }
    }

    func detach() {
        collapse = nil
        observation = nil
        session = nil
        render(.idle)
    }

    private func render(_ state: KnowledgeIntegritySession.State) {
        let symbol: String
        switch state {
        case .working: symbol = "hourglass"
        case .complete: symbol = "checkmark.circle"
        case .failed: symbol = "arrow.clockwise"
        case .attention: symbol = "exclamationmark.triangle"
        case .partial: symbol = "circle.dotted"
        case .idle: symbol = "doc.text.magnifyingglass"
        }
        button.title = state == .complete ? knowledgeString("check") : state.title
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.contentTintColor = state.needsReview ? .controlAccentColor : nil
        button.toolTip = state == .idle ? knowledgeString("purpose") : state.title
        if case .attention = state, session?.report?.partial == true {
            button.toolTip = state.title + " · " + integrityAction("partial")
        }
        button.setAccessibilityLabel(button.title)
        button.setAccessibilityHelp(button.toolTip)
        // A recheck must not move the document twice. Update the existing
        // accessory in place and never open one just to display progress.
        let working = state == .working
        guard state.needsReview || (working && accessory != nil),
            !dismissed, item?.isCollapsed == true, let owner, let window = owner.window,
            owner.relatedPassages.folder == nil
        else {
            removeAccessory()
            return
        }
        let action = accessoryAction ?? NSButton(title: "", target: self, action: #selector(open))
        action.title = state.title
        action.toolTip = button.toolTip
        action.isEnabled = !working
        action.image = button.image
        guard accessory == nil else { return }
        accessoryAction = action
        action.imagePosition = .imageLeading
        action.bezelStyle = .rounded
        action.cell?.lineBreakMode = .byTruncatingTail
        let close = ReaderActionButton()
        ReaderChrome.configureAction(close, title: knowledgeFixString("dismiss"), symbol: "xmark")
        close.target = self
        close.action = #selector(dismiss)
        let row = NSStackView(views: [action, close])
        row.distribution = .gravityAreas
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        row.frame = NSRect(x: 0, y: 0, width: window.frame.width, height: row.fittingSize.height + ReaderChrome.gap)
        row.autoresizingMask = [.width]
        let bar = NSTitlebarAccessoryViewController()
        bar.view = row
        window.addTitlebarAccessoryViewController(bar)
        accessory = bar
    }

    @objc private func dismiss() {
        dismissed = true
        removeAccessory()
    }

    private func removeAccessory() {
        accessoryAction = nil
        accessory?.removeFromParent()
        accessory = nil
    }

    @objc private func open() {
        dismiss()
        owner?.reviewSavedChanges(nil)
    }
}
