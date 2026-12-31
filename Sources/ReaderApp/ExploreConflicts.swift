import AppKit
import ReaderRendering

/// Local evidence belongs to the source selection, independently of a provider,
/// an answer, or which passages the answer happened to cite.
struct ExploreConflicts: Sendable {
    private let scopes: [Int: [String: String]]

    private let sections: [Int: String]

    init(rows: [RelatedPassage], library: PassageLibrary, includePin: Bool) {
        var scopes = [Int: [String: String]]()
        var sections = [Int: String]()
        for (index, row) in rows.enumerated() {
            guard index != 0 || includePin, !row.isRetired, !row.overlapsComment, row.reason != .ambiguous,
                let page = library.pages[row.url], !page.isRetired,
                let scope = page.instructionScope(at: row.range.location), !scope.historical
            else { continue }
            scopes[index] = scope.values
            sections[index] = page.outline.headingID(at: row.range.location)
        }
        self.scopes = scopes
        self.sections = sections
    }

    @concurrent
    func compare(_ rows: [RelatedPassage], checked: Set<Int>) async -> [PassageConflict] {
        let eligible = ([0] + checked.sorted()).filter { scopes[$0] != nil }
        let groups = Dictionary(grouping: eligible) { scopes[$0] }
        var result = [PassageConflict]()
        for indices in groups.values where indices.count > 1 {
            if Task.isCancelled { return [] }
            let passages = indices.map { rows[$0].quote }
            for match in PassageConflict.detect(in: passages) {
                let first = indices[match.first]
                let second = indices[match.second]
                // Sibling sections may define distinct local contexts (days,
                // tiers, etc.) even when they have no structured metadata.
                guard rows[first].url != rows[second].url || sections[first] == sections[second] else { continue }
                result.append(.init(first: first, second: second, kind: match.kind))
            }
        }
        return result.sorted { ($0.first, $0.second) < ($1.first, $1.second) }
    }
}

/// A single persistent action in Sources and chat. Multiple disagreements
/// share the same control and open only the requested pair in the reader.
@MainActor
final class ExploreConflictAction {
    let button = ReaderActionButton()
    private var review: ExploreConflicts?
    private var checked = Set<Int>()
    private var task: Task<Void, Never>?
    private var matches = [PassageConflict]()
    private var labels = [String]()
    private weak var activeMenu: NSMenu?
    var compare: ((PassageConflict) -> Void)?

    init() {
        let title = passageString("compareConflict")
        ReaderChrome.configureAction(button, title: title, symbol: "exclamationmark.triangle")
        button.identifier = .init("ExploreConflict")
        button.title = title
        button.imagePosition = .imageLeading
        button.contentTintColor = .systemOrange
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.lineBreakMode = .byTruncatingTail
        button.target = self
        button.action = #selector(show)
        button.isHidden = true
    }

    func reset(_ review: ExploreConflicts? = nil) {
        activeMenu?.cancelTracking()
        self.review = review
        task?.cancel()
        task = nil
        checked = []
        matches = []
        labels = []
        button.isHidden = true
    }

    func update(_ rows: [RelatedPassage], checked: Set<Int>, label: @escaping (RelatedPassage) -> String) {
        guard checked != self.checked, let review else { return }
        reset(review)
        self.checked = checked
        guard !checked.isEmpty else { return }
        task = Task { [weak self] in
            let pairs = await review.compare(rows, checked: checked)
            guard !Task.isCancelled, let self, !pairs.isEmpty else { return }
            matches = pairs
            labels = pairs.map { pair in
                "⁨" + label(rows[pair.first]) + "⁩ ↔ ⁨" + label(rows[pair.second]) + "⁩"
            }
            button.toolTip = labels.joined(separator: "\n")
            button.setAccessibilityHelp(button.toolTip)
            button.isHidden = false
            NSAccessibility.post(element: button, notification: .valueChanged)
        }
    }

    @objc private func show() {
        guard let first = matches.first else { return }
        if matches.count == 1 {
            compare?(first)
            return
        }
        let menu = NSMenu()
        activeMenu = menu
        for (index, title) in labels.enumerated() {
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard matches.indices.contains(sender.tag) else { return }
        compare?(matches[sender.tag])
    }
}
