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
    var id: String { path + "#" + String(passage.range.location) }

    /// Highlight the actual match, preserving accents and case in the saved document.
    var highlightedLine: AttributedString {
        var line = AttributedString(context)
        if !passage.quote.isEmpty, let match = line.range(of: passage.quote) {
            line[match].inlinePresentationIntent = .stronglyEmphasized
        }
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
                result.append(Self(passage: passage, path: path, context: text))
            }
            if start == result.count, doc.file.lastPathComponent.range(of: term, options: options) != nil {
                let passage = RelatedPassage(
                    url: doc.file, bytes: doc.data, range: NSRange(), quote: "",
                    heading: nil, metadata: "", reason: .selection, score: 0)
                result.append(Self(passage: passage, path: path, context: ""))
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
    @Published var text: String
    @Published var results = [FolderMatch]()
    @Published var notice: String?
    @Published var loading = false
    @Published var more = false
    @Published var focus = UUID()
    private var skipped = false
    private var earlier = Set<String>()
    private var firstBatch = [RelatedPassageInventory.Document]()
    private var worker: Task<Void, Never>?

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
        more = false
        notice = passageString("changed")
    }

    func cancel() {
        if loading { notice = flowString("stopped") }
        worker?.cancel()
        worker = nil
        loading = false
    }

    func search(next: Bool = false) {
        cancel()
        if !next {
            skipped = false
            earlier.removeAll()
            results.removeAll()
            more = false
        }
        notice = nil
        let query = self.query
        guard current else { return invalidate() }
        guard !query.isEmpty else { return }
        loading = true
        let excluding = earlier
        // Reuse unchanged page bytes during typing. The inventory still checks
        // folder membership, permissions and file versions for every search.
        let previous = next ? [] : firstBatch
        worker = Task { [weak self, root, grant = scope.grant] in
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
                self.notice = passageString("changed")
                return
            }
            self.results.append(contentsOf: matches)
            if !next { self.firstBatch = pages }
            self.earlier.formUnion(pages.map(\.file.path))
            self.more = coverage.moreFiles && !pages.isEmpty
            self.skipped =
                self.skipped || coverage.unavailable > 0 || coverage.truncated > 0 || (coverage.limited && !self.more)
            if coverage.partial || self.skipped { self.notice = flowString("partial", self.earlier.count) }
        }
    }

    func visit(_ item: FolderMatch) {
        guard let owner, !loading else { return }
        guard current else { return invalidate() }
        let passage = item.passage
        loading = true
        worker = Task { [weak self, root] in
            let valid = await Task.detached(priority: .userInitiated) {
                let context = AssistantRelatedContext(document: passage.url, source: "", root: root, included: [])
                return (try? context.admits([passage.url], checkout: GitInspection.root(containing: root))) == true
                    && passage.current
            }.value
            guard let self, !Task.isCancelled else { return }
            self.loading = false
            guard valid, self.current, owner.window?.attachedSheet == nil,
                let target = owner.onOpenSourceTab?(passage.url), target.knowledgeScope == self.scope,
                target.documentURL == passage.url,
                passage.range.length == 0
                    || target.showKnowledgeSource(passage, explore: false, related: [], exactMatch: true)
            else {
                self.notice = passageString("changed")
                return
            }
            target.rememberPassageReturn(to: owner) {}
        }
    }
}

private struct FolderResults: View {
    @ObservedObject var model: FolderFind
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(flowString("saved", model.root.lastPathComponent), text: $model.text)
                    .focused($focused)
                    .onSubmit { if !model.loading { model.search() } }
                    .onChange(of: model.text) { model.search() }
                    .onChange(of: model.focus, initial: true) { focused = true }
                if model.loading {
                    ProgressView().controlSize(.small).accessibilityLabel(flowString("find"))
                    Button(writingString("cancel")) { model.cancel() }
                } else {
                    ReviewIconButton(title: passageString("refresh"), symbol: "arrow.clockwise") {
                        model.search()
                    }
                    .disabled(model.query.isEmpty)
                }
            }
            if let message = model.notice { Text(message).foregroundStyle(.secondary) }
            if model.more && !model.loading { Button(flowString("more")) { model.search(next: true) } }
            if model.results.isEmpty && !model.loading && model.notice == nil {
                ContentUnavailableView(
                    model.query.isEmpty ? flowString("find") : flowString("noResults"),
                    systemImage: "magnifyingglass", description: Text(flowString("saved", model.root.lastPathComponent))
                )
            } else {
                List(model.results) { item in
                    let source = [item.path, item.passage.heading].compactMap { $0 }.joined(separator: "  ·  ")
                    Button {
                        model.visit(item)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
                            Image(systemName: "doc.text").foregroundStyle(.tint).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: source).font(.headline)
                                if !item.context.isEmpty {
                                    Text(item.highlightedLine).textSelection(.disabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                            Image(systemName: "arrow.up.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .padding(ReaderChrome.gap).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).reviewHover().disabled(model.loading)
                    .help(knowledgeString("openSource") + " · " + source)
                    .accessibilityHint(knowledgeString("openSource"))
                }.listStyle(.plain)
            }
        }.padding().onAppear { if model.results.isEmpty && !model.loading && model.notice == nil { model.search() } }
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
        let host = NSHostingView(rootView: FolderResults(model: model))
        host.sizingOptions = []
        tab.displayFolderContent(host, title: flowString("find"), root: scope.root) { [weak tab] in
            model.cancel()
            tab?.folderFind = nil
            tab?.showWelcome()
        }
    }
}
