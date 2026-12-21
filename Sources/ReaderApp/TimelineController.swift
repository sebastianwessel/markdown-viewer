import AppKit

/// Owns the bottom strip for a single working-tree comparison. History is
/// read-only. File badges, branch selection and publication stay on the checkout.
@MainActor
final class TimelineController {
    struct Focus: Sendable {
        let source: String
        let range: NSRange
        let question: Bool
    }

    private struct History: Sendable {
        let document: DocumentTimeline
        let working: GitSnapshot
        let passage: TimelinePassage?
        let question: Bool

        func indices(focused: Bool) -> [Int] {
            if focused, let passage { return passage.matches.map(\.index) }
            return Array(document.entries.indices)
        }

        func snapshot(at index: Int) throws -> GitSnapshot {
            let item = document.entries[index]
            guard item.commit != nil else {
                guard document.isCurrent() else { throw GitInspectionError.failed }
                return working
            }
            let change = GitChange(
                root: working.change.root, path: item.path, oldPath: item.oldPath,
                status: item.isAddition
                    ? .added : item.isDeletion ? .deleted : item.oldPath == nil ? .modified : .renamed)
            return GitSnapshot(
                change: change, changes: [change], baseCommit: item.parent, currentCommit: item.commit,
                old: item.isAddition ? nil : Data(item.before.utf8), new: item.isDeletion ? nil : Data(item.after.utf8),
                diff: try document.patch(for: index))
        }
    }

    let container = NSView()
    let bar = TimelineBar()
    var onDisplay: ((GitSnapshot, NSRange?) -> Void)?
    var canChange: (() -> Bool)?
    var onClose: (() -> Void)?
    private var collapsed: NSLayoutConstraint!
    private var history: History?
    private var request: Task<Void, Never>?
    private(set) var focused = false
    private(set) var selectedIndex = 0
    var count: Int { history?.indices(focused: focused).count ?? 0 }

    var dates: (before: Date?, after: Date)? {
        guard let history else { return nil }
        let indices = history.indices(focused: focused)
        guard indices.indices.contains(selectedIndex) else { return nil }
        let index = indices[selectedIndex]
        let entries = history.document.entries
        guard entries[index].commit != nil else { return nil }
        return (index > 0 ? entries[index - 1].date : nil, entries[index].date)
    }

    func mount(in parent: NSView) {
        container.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(container)
        collapsed = container.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            container.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: parent.trailingAnchor), collapsed,
        ])
        bar.onClose = { [weak self] in self?.onClose?() }
        bar.onSelect = { [weak self] index in self?.select(index) }
        bar.onFocus = { [weak self] focus in
            guard let self, let indices = history?.indices(focused: focus) else { return }
            select(indices.count - 1, focus: focus)
        }
    }

    func reset() {
        request?.cancel()
        request = nil
        history = nil
        focused = false
        selectedIndex = 0
        bar.removeFromSuperview()
        collapsed?.isActive = true
    }

    private func show() {
        guard let history else { return }
        let items = history.indices(focused: focused).map { index in
            let entry = history.document.entries[index]
            return TimelineBar.Item(date: entry.date, title: entry.title, author: entry.author, commit: entry.commit)
        }
        let scope = history.passage == nil ? nil : timelineString(history.question ? "question" : "paragraph")
        bar.update(
            items: items, selected: selectedIndex, scope: scope, focused: focused,
            partial: history.document.partial || (focused && history.passage?.partial == true))
        guard bar.superview == nil else { return }
        collapsed.isActive = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            bar.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            bar.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
        ])
    }

    private func notifyAfterPresentation(_ key: String) {
        request = Task { [weak self] in
            guard !Task.isCancelled else { return }
            self?.notice(key)
        }
    }

    private func notice(_ key: String) {
        guard let window = container.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = timelineString(key)
        alert.beginSheetModal(for: window)
    }

    func load(_ url: URL, working: GitSnapshot, focus: Focus?) async -> (GitSnapshot, NSRange?) {
        let original: (GitSnapshot, NSRange?) = (working, nil)
        let task = Task.detached(priority: .userInitiated) { () throws -> (History, GitSnapshot, NSRange?) in
            let document = try DocumentTimeline.load(url)
            guard document.matches(working), let last = document.entries.indices.last else {
                throw GitInspectionError.failed
            }
            var passage: TimelinePassage?
            if let focus, document.current.utf8.elementsEqual(focus.source.utf8),
                document.entries[last].after.utf8.elementsEqual(document.current.utf8)
            {
                let tracked = TimelinePassage.track(
                    document.entries.map { ($0.before, $0.after) }, selection: focus.range)
                if !tracked.matches.isEmpty { passage = tracked }
            }
            try Task.checkCancellation()
            let data = History(
                document: document, working: working, passage: passage, question: focus?.question == true)
            let match = passage?.matches.last
            let selected = match?.index ?? last
            let snapshot = document.entries[selected].commit == nil ? working : try data.snapshot(at: selected)
            return (data, snapshot, match?.after)
        }
        do {
            let (data, snapshot, range) = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled else { return original }
            history = data
            focused = data.passage != nil
            if focused { bar.setExpanded(true) }
            selectedIndex = count - 1
            show()
            if focus != nil && !focused { notifyAfterPresentation("unmatched") }
            return (snapshot, range)
        } catch {
            if focus != nil && !Task.isCancelled { notifyAfterPresentation("unavailable") }
            return original
        }
    }

    func select(_ index: Int, focus: Bool? = nil) {
        request?.cancel()
        let next = focus ?? focused
        guard let history, !next || history.passage != nil else { return }
        let indices = history.indices(focused: next)
        guard indices.indices.contains(index), canChange?() != false else {
            show()
            NSSound.beep()
            return
        }
        request = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(90))
                let task = Task.detached(priority: .userInitiated) { try history.snapshot(at: indices[index]) }
                let snapshot = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                guard let self, !Task.isCancelled else { return }
                guard canChange?() != false else { return show() }
                focused = next
                selectedIndex = index
                show()
                onDisplay?(snapshot, next ? history.passage?.matches[index].after : nil)
            } catch {
                guard let self, !Task.isCancelled else { return }
                show()
                notice("unavailable")
            }
        }
    }
}
