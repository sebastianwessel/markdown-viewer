import AppKit

/// Owns the bottom strip shared by Read and a working-tree comparison. History is
/// read-only. File badges, branch selection and publication stay on the checkout.
@MainActor
final class TimelineController {
    struct Focus: Sendable {
        let source: String
        let range: NSRange
        let question: Bool
    }

    fileprivate struct History: Sendable {
        let document: DocumentTimeline
        let working: GitSnapshot?
        let passage: TimelinePassage?
        let question: Bool

        func indices(focused: Bool) -> [Int] {
            if focused, let passage { return passage.matches.map(\.index) }
            return Array(document.entries.indices)
        }

        func comparison(at index: Int) async throws -> (snapshot: GitSnapshot, refreshed: PreparedHistory?) {
            do {
                return (try snapshot(at: index), nil)
            } catch {
                try Task.checkCancellation()
                guard let working else { throw error }
                let fresh: DocumentTimeline
                let slot: Int
                if document.entries[index].commit == nil {
                    // The user requested the working copy, not the old slot
                    // number. A save may even have restored the committed text.
                    fresh = try .load(working.change.url, replacing: document)
                    guard let newest = fresh.entries.indices.last else { throw GitInspectionError.failed }
                    slot = newest
                } else {
                    (fresh, slot) = try document.reloadingCommit(at: index)
                }
                let latest = try await GitInspection().snapshot(for: working.change.url)
                guard fresh.matches(latest) else { throw GitInspectionError.failed }
                // Passage tracking starts in the old working bytes. Only the
                // chosen commit's own range is still safe to reveal.
                let history = History(document: fresh, working: latest, passage: nil, question: false)
                let snapshot = try history.snapshot(at: slot)
                return (snapshot, PreparedHistory(history: history, snapshot: snapshot, range: nil, slot: slot))
            }
        }

        func snapshot(at index: Int) throws -> GitSnapshot {
            guard let working else { throw GitInspectionError.failed }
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
    var onPreview: ((DocumentTimeline.Entry?, NSRange?) -> Void)?
    var onAvailability: (() -> Void)?
    var onStale: (() -> Void)?
    var onDisplay: ((GitSnapshot, NSRange?, GitSnapshot?) -> Void)?
    var canChange: (() -> Bool)?
    let visits: TimelineVisits

    init(defaults: UserDefaults = .standard) {
        visits = TimelineVisits(defaults: defaults)
        NotificationCenter.default.addObserver(
            self, selector: #selector(clearVisitHistory), name: TimelineVisits.cleared, object: defaults)
    }

    @objc private func clearVisitHistory() {
        visits.leave()
        clearVisit()
    }

    private var visit: TimelineVisit?
    private var previousVisit: Int?
    private var hasVisitComparison: Bool {
        readingURL != nil && previousVisit != nil && !focused && available
    }
    var canCompareVisit: Bool { hasVisitComparison && !readingPast }

    private var collapsed: NSLayoutConstraint!
    private var history: History?
    private var request: Task<Void, Never>?
    var selectingRevision: Bool { history?.working != nil && request != nil }
    private(set) var discovery: Task<Void, Never>?
    private var tracking: Task<Void, Never>?
    private(set) var readingURL: URL?
    private(set) var selection: NSRange?
    var available: Bool { (history?.document.entries.count ?? 0) > 1 }
    var hasPassage: Bool { (history?.passage?.matches.count ?? 0) > 1 }
    var readFocus: Focus? {
        guard readingURL != nil, focused, let history, let selection else { return nil }
        return Focus(source: history.document.current, range: selection, question: history.question)
    }
    var previewURL: URL? {
        guard readingPast, let history else { return nil }
        let index = history.indices(focused: focused)[selectedIndex]
        return history.document.root.appendingPathComponent(history.document.entries[index].path)
    }
    var readingPast: Bool { readingURL != nil && selectedIndex < count - 1 }
    var readingCommit: String? {
        guard readingPast, let history else { return nil }
        return history.document.entries[history.indices(focused: focused)[selectedIndex]].commit
    }
    private(set) var focused = false
    private(set) var selectedIndex = 0
    var count: Int {
        guard let history else { return 0 }
        if focused, let passage = history.passage { return passage.matches.count }
        return history.document.entries.count
    }

    // On a clean checkout Compare shows the last commit that touched the
    // document. A paragraph's last change can be an older file revision.
    func showsLatestLocalVersion(_ snapshot: GitSnapshot) -> Bool {
        guard let history, let working = history.working, let commit = snapshot.currentCommit,
            commit == history.document.entries.last?.commit, snapshot.change.url == working.change.url
        else { return false }
        return snapshot.new == working.new
    }

    var dates: (before: Date?, after: Date)? {
        guard let history else { return nil }
        let indices = history.indices(focused: focused)
        guard indices.indices.contains(selectedIndex) else { return nil }
        let index = indices[selectedIndex]
        let entries = history.document.entries
        guard entries[index].commit != nil else { return nil }
        return (index > 0 ? entries[index - 1].date : nil, entries[index].date)
    }

    func mount(in parent: NSView, accessory: Bool = false) {
        container.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(container)
        collapsed = container.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            container.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: parent.trailingAnchor), collapsed,
        ])
        if accessory { container.topAnchor.constraint(equalTo: parent.topAnchor).isActive = true }
        bar.onSelect = { [weak self] index in self?.select(index) }
        bar.onFocus = { [weak self] focus in
            guard let self, let indices = history?.indices(focused: focus) else { return }
            select(indices.count - 1, focus: focus)
        }
    }

    func reset() {
        discovery?.cancel()
        discovery = nil
        tracking?.cancel()
        request?.cancel()
        request = nil
        clearVisit()
        readingURL = nil
        selection = nil
        bar.reading = false
        history = nil
        focused = false
        selectedIndex = 0
        bar.removeFromSuperview()
        collapsed?.isActive = true
    }

    private func show() {
        guard let history, available else { return }
        let items = history.indices(focused: focused).map { index in
            let entry = history.document.entries[index]
            return TimelineBar.Item(date: entry.date, title: entry.title, author: entry.author, commit: entry.commit)
        }
        let scope = !hasPassage ? nil : timelineString(history.question ? "question" : "paragraph")
        bar.update(
            items: items, selected: selectedIndex, scope: scope, focused: focused,
            partial: history.document.partial || (focused && history.passage?.partial == true))
        updateVisitButton()
        guard bar.superview == nil else { return }
        collapsed.isActive = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bar)
        let vertical: CGFloat = 8
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            bar.topAnchor.constraint(equalTo: container.topAnchor, constant: vertical),
            bar.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -vertical),
        ])
    }

    /// Discovery is independent of working-tree badges. A folder, an
    /// untracked addition or a single initial revision has nothing to scrub.
    func read(_ url: URL, source: String) {
        reset()
        readingURL = url
        bar.reading = true
        discovery = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { () -> (DocumentTimeline, TimelineVisit?)? in
                guard !Task.isCancelled, let document = try? DocumentTimeline.load(url),
                    let latest = document.entries.last,
                    !latest.isDeletion, latest.after.utf8.elementsEqual(source.utf8),
                    document.current.utf8.elementsEqual(source.utf8)
                else { return nil }
                return (document, TimelineVisit(document: document))
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, readingURL == url, let (document, marker) = result else { return }
            visit = marker
            recordVisit()
            guard document.entries.count > 1 else { return }
            history = History(document: document, working: nil, passage: nil, question: false)
            selectedIndex = count - 1
            show()
            onAvailability?()
        }
    }

    @objc private func clearVisit() {
        visit = nil
        previousVisit = nil
        bar.onVisit = nil
    }

    func recordVisit() {
        guard let visit, container.window?.isKeyWindow == true, !readingPast else { return }
        previousVisit = visits.enter(visit)
        updateVisitButton()
    }

    private func updateVisitButton() {
        // Keep the ruler in place when a drag previews an older revision.
        // Comparing a visit is only possible on the latest version.
        if hasVisitComparison, bar.onVisit == nil {
            bar.onVisit = { [weak self] in self?.compareVisit() }
        } else if !hasVisitComparison, bar.onVisit != nil {
            bar.onVisit = nil
        }
    }

    func compareVisit() {
        guard canCompareVisit, canChange?() != false, let visit, let previousVisit,
            let document = history?.document, let parent = container.window,
            parent.attachedSheet == nil, let discovery
        else { return }
        request?.cancel()
        request = Task { [weak self, weak parent] in
            let check = Task.detached(priority: .userInitiated) { document.isCurrent() }
            let valid = await withTaskCancellationHandler {
                await check.value
            } onCancel: {
                check.cancel()
            }
            guard let self, let parent, !Task.isCancelled, self.discovery == discovery,
                canCompareVisit, canChange?() != false, parent.attachedSheet == nil
            else { return }
            request = nil
            guard valid else {
                notice("unavailable")
                return
            }
            let evidence = ReviewEvidence(
                id: UUID(), item: nil, path: visit.path, previousPath: nil, status: .changed, line: nil,
                before: "", after: "", original: document.entries[previousVisit].after, current: document.current)
            CheckpointComparisonSheet(root: document.root, evidence: evidence, sinceVisit: true).present(on: parent)
        }
    }

    private nonisolated static func trace(_ range: NSRange, in document: DocumentTimeline) async -> TimelinePassage {
        let worker = Task.detached(priority: .userInitiated) {
            TimelinePassage.track(document.entries.map { ($0.before, $0.after) }, selection: range)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    func traceable(_ ranges: Set<NSRange>) async -> Set<NSRange> {
        guard !ranges.isEmpty, readingURL != nil, let history, let discovery else { return [] }
        let worker = Task.detached(priority: .utility) { [document = history.document] in
            TimelinePassage.traceable(document.entries.map { ($0.before, $0.after) }, selections: ranges)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        // A reload at the same path can have a different working copy.
        guard !Task.isCancelled, discovery == self.discovery else { return [] }
        return result
    }

    /// Keep the current, unmodified reader mounted. A selection narrows the
    /// ruler only when a second, reliable version of that paragraph exists.
    func follow(_ range: NSRange?, question: Bool = false, expand: Bool = false) {
        guard let history, readingURL != nil, !readingPast else { return }
        guard range != selection || expand else { return }
        let restoreFile = history.passage != nil || request != nil
        request?.cancel()
        request = nil
        tracking?.cancel()
        selection = range
        // A drag sends a new range on every movement. Keep the existing file
        // ruler until a passage matches, unless cancelling a scrub or old focus.
        if restoreFile {
            self.history = History(document: history.document, working: nil, passage: nil, question: false)
            focused = false
            selectedIndex = count - 1
            show()
        }
        guard let range else {
            if expand { bar.setExpanded(true) }
            return
        }
        tracking = Task { [weak self, document = history.document] in
            if !expand { try? await Task.sleep(for: .milliseconds(130)) }
            guard !Task.isCancelled else { return }
            let passage = await Self.trace(range, in: document)
            guard let self, !Task.isCancelled, !readingPast else { return }
            if passage.matches.count > 1 {
                self.history = History(document: document, working: nil, passage: passage, question: question)
                focused = true
                selectedIndex = count - 1
                show()
                if expand { bar.setExpanded(true) }
            } else if expand {
                notice("unmatched")
            }
        }
    }

    func revealFile() {
        if readingPast, let history {
            select(history.document.entries.count - 1, focus: false)
        } else {
            follow(nil, expand: true)
        }
        bar.setExpanded(true)
    }

    private func notifyAfterPresentation(_ key: String) {
        request = Task { [weak self] in
            guard !Task.isCancelled else { return }
            self?.request = nil
            self?.notice(key)
        }
    }

    private func notice(_ key: String) {
        guard let window = container.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = timelineString(key)
        alert.beginSheetModal(for: window)
    }

    /// Compute history off screen. A comparison can become busy or be replaced
    /// before Git finishes, so the caller decides when to install the result.
    struct PreparedHistory: Sendable {
        fileprivate let history: History
        let snapshot: GitSnapshot
        let range: NSRange?
        fileprivate let slot: Int
    }

    func prepare(_ url: URL, working: GitSnapshot, focus: Focus?, commit: String? = nil) async -> PreparedHistory? {
        let task = Task.detached(priority: .userInitiated) { () throws -> PreparedHistory in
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
                if tracked.matches.count > 1 { passage = tracked }
            }
            try Task.checkCancellation()
            let data = History(
                document: document, working: working, passage: passage, question: focus?.question == true)
            let indices = data.indices(focused: passage != nil)
            let slot =
                commit.flatMap { sha in indices.firstIndex { document.entries[$0].commit == sha } } ?? indices.count - 1
            let selected = indices[slot]
            let snapshot = document.entries[selected].commit == nil ? working : try data.snapshot(at: selected)
            return PreparedHistory(history: data, snapshot: snapshot, range: passage?.matches[slot].after, slot: slot)
        }
        return try? await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func install(_ prepared: PreparedHistory?, focus: Focus? = nil, commit: String? = nil) {
        guard let prepared else {
            if focus != nil || commit != nil { notifyAfterPresentation("unavailable") }
            return
        }
        history = prepared.history
        focused = prepared.history.passage != nil
        if focused { bar.setExpanded(true) }
        selectedIndex = prepared.slot
        show()
        if let commit, commit != prepared.snapshot.currentCommit {
            notifyAfterPresentation("unavailable")
        } else if focus != nil && !focused {
            notifyAfterPresentation("unmatched")
        }
    }

    func select(_ index: Int, focus: Bool? = nil) {
        request?.cancel()
        request = nil
        let next = focus ?? focused
        guard let history, !next || history.passage != nil else { return }
        let indices = history.indices(focused: next)
        guard indices.indices.contains(index), canChange?() != false else {
            show()
            NSSound.beep()
            return
        }
        tracking?.cancel()
        request = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(90))
                if history.working == nil {
                    let check = Task.detached(priority: .userInitiated) { history.document.isCurrent() }
                    let valid = await withTaskCancellationHandler {
                        await check.value
                    } onCancel: {
                        check.cancel()
                    }
                    guard let self, !Task.isCancelled else { return }
                    // A callback can reset the timeline synchronously. Do not
                    // cancel the reader's reload along with this completed request.
                    request = nil
                    guard valid else {
                        onStale?()
                        return
                    }
                    guard canChange?() != false else { return show() }
                    focused = next
                    selectedIndex = index
                    show()
                    let entry = readingPast ? history.document.entries[indices[index]] : nil
                    let range = next ? (entry == nil ? selection : history.passage?.matches[index].after) : nil
                    onPreview?(entry, range)
                    return
                }
                let task = Task.detached(priority: .userInitiated) { try await history.comparison(at: indices[index]) }
                let (snapshot, refreshed) = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                guard let self, !Task.isCancelled else { return }
                request = nil
                guard canChange?() != false else { return show() }
                if let refreshed {
                    reset()
                    install(refreshed)
                } else {
                    focused = next
                    selectedIndex = index
                    show()
                }
                let keptRange = refreshed == nil || history.document.entries[indices[index]].commit != nil
                let range = next && keptRange ? history.passage?.matches[index].after : nil
                onDisplay?(snapshot, range, refreshed?.history.working)
            } catch {
                guard let self, !Task.isCancelled else { return }
                request = nil
                show()
                notice("unavailable")
            }
        }
    }
}
