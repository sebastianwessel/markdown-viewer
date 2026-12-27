import AppKit
import ReaderRendering
import SwiftUI

func flowString(_ key: String, _ arguments: CVarArg...) -> String {
    let label = localized(key, table: "WorkspaceFlow")
    return arguments.isEmpty ? label : String(format: label, arguments: arguments)
}

/// Results refer to the saved source. A visit must verify both the folder
/// identity and the exact bytes before selecting text in another tab.
struct FolderMatch: Sendable, Identifiable {
    let passage: RelatedPassage
    let path: String
    let context: String
    let startsPage: Bool
    var id: String { path + "#" + String(passage.range.location) }

    var detail: String {
        guard let number = passage.sourceLine else { return "" }
        let heading = passage.heading.flatMap { context.hasPrefix("#") ? nil : $0 }
        return [proposalReviewString("line", number), heading].compactMap { $0 }.joined(separator: " · ")
    }

    var spokenLabel: String {
        [path, detail, String(highlightedLine.characters)].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func highlight(_ text: String) -> AttributedString {
        var match = AttributedString(text)
        match.inlinePresentationIntent = .stronglyEmphasized
        match.backgroundColor = Color(nsColor: .findHighlightColor)
        match.foregroundColor = .black
        return match
    }

    /// A page found by name has no matching line. Make the reason it is in
    /// the list visible without inventing a passage or repeating the path.
    func displayPath(for query: String) -> AttributedString {
        guard context.isEmpty, !query.isEmpty,
            let match = path.range(of: query, options: [.backwards, .caseInsensitive, .diacriticInsensitive])
        else { return AttributedString(path) }
        var result = AttributedString(path[..<match.lowerBound])
        result += highlight(String(path[match]))
        result += AttributedString(path[match.upperBound...])
        return result
    }

    /// Keep the hit in view on long lines without changing the saved source
    /// range. The preview has room for a short phrase either side of the hit.
    var highlightedLine: AttributedString {
        let term = passage.quote
        guard !term.isEmpty, let hit = context.range(of: term) else { return AttributedString(context) }
        let before = context[..<hit.lowerBound]
        let after = context[hit.upperBound...]
        var left = before.suffix(48)
        var right = after.prefix(48)
        let trimmedStart = left.startIndex > before.startIndex
        let trimmedEnd = right.endIndex < after.endIndex
        if trimmedStart, let space = left.firstIndex(where: \.isWhitespace) { left = left[space...] }
        if trimmedEnd, let space = right.lastIndex(where: \.isWhitespace) { right = right[...space] }
        var line = AttributedString((trimmedStart ? "…" : "") + left)
        line += highlight(term)
        line += AttributedString(right + (trimmedEnd ? "…" : ""))
        return line
    }

    static func find(_ query: String, in inventory: RelatedPassageInventory, root: URL) throws -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var result = [Self]()
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        for doc in inventory.documents.sorted(by: {
            $0.file.path.localizedStandardCompare($1.file.path) == .orderedAscending
        }) {
            try Task.checkCancellation()
            // The Comments search already includes the discussion. Its copied
            // quotations are not independent source passages.
            guard !TeamQuestions.isRecord(doc.file, bytes: doc.data) else { continue }
            let source = doc.text as NSString
            let path = doc.file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            let start = result.count
            var heading: String?
            var line = 0
            var offset = 0
            while offset < source.length {
                try Task.checkCancellation()
                line += 1
                var next = 0
                var end = 0
                source.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: offset, length: 0))
                let span = NSRange(location: offset, length: end - offset)
                offset = next
                let text = source.substring(with: span)
                if text.hasPrefix("#"), text.drop(while: { $0 == "#" }).first == " " {
                    heading = String(text.drop(while: { $0 == "#" || $0 == " " }))
                }
                let match = source.range(of: term, options: options, range: span)
                guard match.location != NSNotFound, match.length > 0 else { continue }
                let passage = RelatedPassage(
                    url: doc.file, bytes: doc.data, range: match, quote: source.substring(with: match),
                    heading: heading, metadata: "", reason: .selection, score: 0, sourceLine: line)
                result.append(Self(passage: passage, path: path, context: text, startsPage: start == result.count))
            }
            if start == result.count, doc.file.lastPathComponent.range(of: term, options: options) != nil {
                let passage = RelatedPassage(
                    url: doc.file, bytes: doc.data, range: NSRange(), quote: "",
                    heading: nil, metadata: "", reason: .selection, score: 0)
                result.append(Self(passage: passage, path: path, context: "", startsPage: true))
            }
        }
        return result
    }
}

/// A nested checkout narrows the effective search root. Pin that folder as
/// well as the project the user opened, and revalidate both on every handoff.
struct KnowledgeScope: Equatable, Sendable {
    let root: URL
    let grant: ProjectFolderIdentity
    let project: ProjectFolderIdentity
}

@MainActor
final class FolderFind: ObservableObject {
    weak var owner: ReaderWindow?
    let scope: KnowledgeScope
    var root: URL { scope.root }
    @Published var text: String {
        didSet { if text != oldValue { search(after: typingPause) } }
    }
    enum Notice: Equatable {
        case stopped, changed
        case partial(Int, more: Bool)

        var message: String {
            switch self {
            case .stopped: flowString("stopped")
            case .changed: passageString("changed")
            case .partial(let pages, _): flowString("partial", pages)
            }
        }
    }

    @Published private(set) var results = [FolderMatch]()
    @Published private(set) var notice: Notice?
    @Published private(set) var selection: String?
    @Published private(set) var loading = false
    @Published var focus = UUID()
    private var activeQuery: String?
    private var skipped = false
    private var earlier = Set<String>()
    private var firstBatch = [RelatedPassageInventory.Document]()
    private var worker: Task<Void, Never>?
    /// Reading the folder for every letter would only delay the last one.
    var typingPause = Duration.milliseconds(200)
    private var pausing = false

    init(owner: ReaderWindow, scope: KnowledgeScope, text: String) {
        self.owner = owner
        self.scope = scope
        self.text = text
    }

    var current: Bool { owner?.knowledgeScope == scope }
    var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func invalidate() {
        firstBatch.removeAll()
        results.removeAll()
        selection = nil
        notice = .changed
    }

    func cancel() {
        if loading { notice = .stopped }
        worker?.cancel()
        worker = nil
        pausing = false
        loading = false
    }

    var needsRetry: Bool { notice == .stopped || notice == .changed }
    var canNavigate: Bool { !loading && !needsRetry }
    var more: Bool {
        guard canNavigate, case .partial(_, true) = notice else { return false }
        return true
    }

    func move(_ step: Int, in control: NSControl) {
        guard canNavigate, !results.isEmpty else { return }
        let index = selection.flatMap { id in results.firstIndex { $0.id == id } }
        let target = index.map { min(max(0, $0 + step), results.count - 1) } ?? (step > 0 ? 0 : results.count - 1)
        selection = results[target].id
        NSAccessibility.post(
            element: control, notification: .announcementRequested,
            userInfo: [
                .announcement: results[target].spokenLabel, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }

    func openSelection() {
        if pausing { return search() }
        guard !loading else { return }
        if needsRetry { return search() }
        if let item = results.first(where: { $0.id == selection }) ?? results.first {
            visit(item)
        } else if more {
            search(next: true)
        }
    }

    func search(next: Bool = false, after pause: Duration = .zero) {
        guard !next || more else { return }
        cancel()
        let query = self.query
        let continuing = next && query == activeQuery
        if query != activeQuery {
            activeQuery = query
            selection = nil
        }
        notice = nil
        guard current else { return invalidate() }
        guard !query.isEmpty else {
            results.removeAll()
            return
        }
        // Earlier results stay readable, but cannot be opened, until the
        // new ones arrive.
        loading = true
        pausing = pause > .zero
        let excluding = continuing ? earlier : []
        // Reuse unchanged page bytes during typing. The inventory still checks
        // folder membership, permissions and file versions for every search.
        let previous = continuing ? [] : firstBatch
        worker = Task { [weak self, root, grant = scope.grant] in
            if pause > .zero {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled else { return }
                self?.pausing = false
            }
            let operation = Task.detached(priority: .userInitiated) {
                guard ProjectFolderIdentity(root) == grant else { throw CocoaError(.fileReadNoPermission) }
                let inventory = try RelatedPassageInventory.scan(root: root, excluding: excluding, previous: previous)
                let matches = try FolderMatch.find(query, in: inventory, root: root)
                return (matches, inventory.coverage, inventory.documents)
            }
            let batch = await withTaskCancellationHandler(
                operation: { await operation.result }, onCancel: { operation.cancel() })
            guard let self, !Task.isCancelled else { return }
            self.loading = false
            guard self.current else { return self.invalidate() }
            guard case .success(let (matches, coverage, pages)) = batch else {
                self.notice = .changed
                return
            }
            if continuing {
                self.results.append(contentsOf: matches)
            } else {
                self.firstBatch = pages
                if let selection = self.selection, let selected = self.results.first(where: { $0.id == selection }),
                    !matches.contains(where: { $0.id == selection && $0.passage.sameSource(as: selected.passage) })
                {
                    self.selection = nil
                }
                self.results = matches
                self.earlier.removeAll()
                self.skipped = false
            }
            self.earlier.formUnion(pages.map(\.file.path))
            let more = coverage.moreFiles && !pages.isEmpty
            self.skipped =
                self.skipped || coverage.unavailable > 0 || coverage.truncated > 0 || (coverage.limited && !more)
            if coverage.partial || self.skipped { self.notice = .partial(self.earlier.count, more: more) }
        }
    }

    func visit(_ item: FolderMatch) {
        guard let owner, canNavigate else { return }
        guard current else { return invalidate() }
        selection = item.id
        let passage = item.passage
        loading = true
        worker = Task { [weak self, root] in
            let check = Task.detached(priority: .userInitiated) {
                let context = AssistantRelatedContext(document: passage.url, source: "", root: root, included: [])
                return (try? context.admits([passage.url], checkout: GitInspection.root(containing: root))) == true
                    && !Task.isCancelled && passage.current
            }
            let valid = await withTaskCancellationHandler(
                operation: { await check.value }, onCancel: { check.cancel() })
            guard let self, !Task.isCancelled else { return }
            self.loading = false
            guard valid, self.current, owner.window?.attachedSheet == nil,
                let target = owner.onOpenSourceTab?(passage.url), target.knowledgeScope == self.scope,
                target.documentURL == passage.url,
                passage.range.length == 0
                    || target.showKnowledgeSource(passage, explore: false, related: [], exactMatch: true)
            else {
                self.notice = .changed
                return
            }
            target.rememberPassageReturn(to: owner) {}
        }
    }
}

/// Keep typing in the native field while moving through hits. Return opens
/// the selected line, and the system supplies Clear and input-method handling.
private struct FolderQuery: NSViewRepresentable {
    @ObservedObject var model: FolderFind

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let model: FolderFind
        var focus: UUID?
        var notice: FolderFind.Notice?

        init(_ model: FolderFind) { self.model = model }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField,
                (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
            else { return }
            model.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): model.move(1, in: control)
            case #selector(NSResponder.moveUp(_:)): model.move(-1, in: control)
            case #selector(NSResponder.insertNewline(_:)): model.openSelection()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.maximumRecents = 0
        field.placeholderString = flowString("find")
        field.setAccessibilityLabel(flowString("saved", model.root.lastPathComponent))
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let help = model.needsRetry ? passageString("refresh") : flowString("searchKeys")
        if field.toolTip != help {
            field.toolTip = help
            field.setAccessibilityHelp(help)
        }
        if context.coordinator.notice != model.notice {
            context.coordinator.notice = model.notice
            if let notice = model.notice {
                NSAccessibility.post(
                    element: field, notification: .announcementRequested,
                    userInfo: [.announcement: notice.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }
        if field.stringValue != model.text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = model.text
        }
        if context.coordinator.focus != model.focus {
            context.coordinator.focus = model.focus
            DispatchQueue.main.async { [weak field] in field?.selectText(nil) }
        }
    }
}

private struct FolderResults: View {
    @ObservedObject var model: FolderFind

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            HStack {
                FolderQuery(model: model).frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
                if model.loading {
                    ProgressView().controlSize(.small).accessibilityLabel(flowString("find"))
                    ReviewIconButton(title: writingString("cancel"), symbol: "xmark.circle") { model.cancel() }
                } else if model.needsRetry {
                    Button(passageString("refresh")) { model.search() }
                } else if !model.query.isEmpty {
                    if !model.results.isEmpty {
                        Text(flowString("resultCount", model.results.count)).foregroundStyle(.secondary)
                            .monospacedDigit().fixedSize()
                    }
                    ReviewIconButton(title: passageString("refresh"), symbol: "arrow.clockwise") { model.search() }
                }
            }
            if let notice = model.notice {
                Label(notice.message, systemImage: model.needsRetry ? "exclamationmark.triangle" : "info.circle")
                    .foregroundStyle(.secondary)
            }
            if model.more { Button(flowString("more")) { model.search(next: true) } }
            if model.results.isEmpty && !model.loading && model.notice == nil {
                ContentUnavailableView(
                    model.query.isEmpty ? flowString("saved", model.root.lastPathComponent) : flowString("noResults"),
                    systemImage: "magnifyingglass",
                    description: Text(
                        model.query.isEmpty
                            ? flowString("searchKeys") : flowString("saved", model.root.lastPathComponent))
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(model.results) { item in
                        hit(item)
                    }
                    .listStyle(.plain)
                    .onChange(of: model.selection) { if let id = model.selection { proxy.scrollTo(id) } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
    }

    private func hit(_ item: FolderMatch) -> some View {
        let selected = item.id == model.selection
        return Button {
            model.visit(item)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
                Image(systemName: "doc.text").foregroundStyle(.tint).opacity(item.startsPage ? 1 : 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    if item.startsPage { Text(item.displayPath(for: model.query)).font(.headline) }
                    if !item.context.isEmpty {
                        Text(item.highlightedLine)
                        Text(verbatim: item.detail).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .padding(ReaderChrome.gap).contentShape(Rectangle())
        }
        .buttonStyle(.plain).reviewHover().disabled(!model.canNavigate)
        .background(selected ? Color.accentColor.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .help(knowledgeString("openSource") + " · " + item.path)
        .accessibilityLabel(item.spokenLabel)
        .accessibilityHint(model.canNavigate ? knowledgeString("openSource") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension ReaderWindow {
    var knowledgeScope: KnowledgeScope? {
        guard let root = knowledgeRoot, let project = projectIdentity, let grant = ProjectFolderIdentity(root)
        else { return nil }
        return KnowledgeScope(root: root, grant: grant, project: project)
    }

    @objc func findInFolder(_ sender: Any?) {
        guard let scope = knowledgeScope, window?.attachedSheet == nil else { return }
        let surface = writer?.visibleText ?? comparison.focusedReader.textView
        let range = surface.selectedRange()
        let selected =
            range.length > 0 && NSMaxRange(range) <= surface.string.utf16.count
            ? (surface.string as NSString).substring(with: range) : ""
        let term = selected.contains(where: \.isNewline) ? "" : selected
        let tabs = window?.tabGroup?.windows.compactMap { $0.windowController as? ReaderWindow } ?? [self]
        if let existing = tabs.first(where: {
            $0.knowledgeSession === knowledgeSession && $0.folderFind?.scope == scope && $0.folderFind?.current == true
        }),
            let search = existing.folderFind
        {
            existing.window?.makeKeyAndOrderFront(nil)
            existing.showWorkspace(.work)
            if !term.isEmpty && self !== existing { search.text = term }
            search.focus = UUID()
            return
        }
        guard let tab = onFolderReviewTab?(), tab.knowledgeScope == scope else { return }
        let model = FolderFind(owner: tab, scope: scope, text: term)
        tab.folderFind = model
        model.search()
        let host = NSHostingView(rootView: FolderResults(model: model))
        host.sizingOptions = []
        tab.displayFolderContent(host, title: flowString("find"), root: scope.root) { [weak tab] in
            model.cancel()
            tab?.folderFind = nil
            tab?.showWelcome()
        }
    }
}
