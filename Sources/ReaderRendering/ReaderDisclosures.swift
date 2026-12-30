import AppKit

struct ReaderDisclosure {
    let marker: NSTextAttachment
    let summary: NSRange
    let body: NSRange
    let initiallyOpen: Bool

    @MainActor
    static func appendMarker(
        to text: NSMutableAttributedString, attributes: [NSAttributedString.Key: Any],
        open: Bool
    ) -> NSTextAttachment {
        let marker = NSTextAttachment()
        marker.bounds = NSRect(x: 0, y: -1, width: 13, height: 13)
        marker.image = image(open: open)
        var attrs = attributes
        attrs[.attachment] = marker
        text.append(NSAttributedString(string: "\u{fffc}", attributes: attrs))
        text.append(NSAttributedString(string: " ", attributes: attributes))
        return marker
    }

    static func image(open: Bool) -> NSImage? {
        NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
    }
}

/// TextKit can skip entire paragraphs without changing the backing text.
/// Quotes, heading destinations and annotated source ranges remain stable.
@MainActor
final class ReaderDisclosures: NSObject, @MainActor NSTextContentStorageDelegate {
    static let link = URL(string: "mdviewer-disclosure:toggle")!
    private let entries: [ReaderDisclosure]
    private var collapsed: Set<Int>
    private weak var view: NSTextView?

    init(_ entries: [ReaderDisclosure], view: NSTextView, expanded: Bool) {
        self.entries = entries
        self.view = view
        collapsed = Set(entries.indices.filter { !expanded && !entries[$0].initiallyOpen })
        super.init()
        for i in entries.indices { updateSummary(i) }
        updateAccessibility()
    }

    func textContentManager(
        _ textContentManager: NSTextContentManager, shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions = []
    ) -> Bool {
        guard let range = textElement.elementRange else { return true }
        let offset = textContentManager.offset(from: textContentManager.documentRange.location, to: range.location)
        return !collapsed.contains(where: { NSLocationInRange(offset, entries[$0].body) })
    }

    @discardableResult
    func toggle(at offset: Int) -> Bool {
        guard let index = entries.firstIndex(where: { NSLocationInRange(offset, $0.summary) }) else { return false }
        if collapsed.remove(index) == nil { collapsed.insert(index) }
        updateSummary(index)
        invalidate()
        return true
    }

    func reveal(_ range: NSRange) {
        let hidden = collapsed.filter { NSLocationInRange(range.location, entries[$0].body) }
        guard !hidden.isEmpty else { return }
        for index in hidden {
            collapsed.remove(index)
            updateSummary(index)
        }
        invalidate()
    }

    private func updateSummary(_ index: Int) {
        let entry = entries[index]
        let open = !collapsed.contains(index)
        entry.marker.image = ReaderDisclosure.image(open: open)
        view?.textStorage?.addAttribute(
            .toolTip,
            value: NSLocalizedString(
                open ? "Collapse Section" : "Expand Section",
                comment: "Markdown details"), range: entry.summary)
    }

    private func updateAccessibility() {
        guard let view else { return }
        let actions = entries.indices.compactMap { i -> NSAccessibilityCustomAction? in
            let entry = entries[i]
            guard !collapsed.contains(where: { NSLocationInRange(entry.summary.location, entries[$0].body) }) else {
                return nil
            }
            let title = (view.string as NSString).substring(with: entry.summary).dropFirst().trimmingCharacters(
                in: .whitespacesAndNewlines)
            let key = collapsed.contains(i) ? "Expand %@" : "Collapse %@"
            let name = String(
                format: NSLocalizedString(key, comment: "Accessibility action for a details summary"), title)
            return NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.toggle(at: entry.summary.location) == true
            }
        }
        view.setAccessibilityCustomActions(actions)
    }

    private func invalidate() {
        updateAccessibility()
        guard let layout = view?.textLayoutManager, let content = layout.textContentManager else { return }
        content.performEditingTransaction {}
        layout.invalidateLayout(for: content.documentRange)
        view?.needsLayout = true
        view?.needsDisplay = true
        if let view { NSAccessibility.post(element: view, notification: .layoutChanged) }
    }
}
