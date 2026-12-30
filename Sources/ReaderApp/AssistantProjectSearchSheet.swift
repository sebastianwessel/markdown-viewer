import ReaderRendering
import SwiftUI

@MainActor
final class AssistantProjectSearchSheet: ObservableObject {
    typealias Search = AssistantProjectSearch
    typealias Assess = (Search.Check, NSWindow) async throws -> [URL: String]?
    let window = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
    private var work: Task<Void, Never>?
    private let include: ([Search.Match]) -> Bool
    private let assess: Assess?
    let provider: AssistantModel
    let context: AssistantRelatedContext
    let reply: Bool
    @Published private(set) var search: Search?
    private enum Operation { case checking, adding, refreshing }
    @Published private var operation: Operation?
    var checking: Bool { operation == .checking }
    var adding: Bool { operation == .adding }
    var refreshing: Bool { operation == .refreshing }
    @Published private(set) var reasons: [URL: String]?
    private enum Problem: String, Error {
        case failed, assessmentFailed, changed, filesChanged, sourceChanged
    }
    @Published private var problem: Problem?
    private var providerFailure: String?
    var error: String? {
        if problem == .assessmentFailed, let providerFailure { return providerFailure }
        return problem.map { relatedString($0.rawValue) }
    }
    var needsRefresh: Bool { problem == .filesChanged || problem == .failed }
    private var usable: Bool { operation == nil && !needsRefresh && problem != .sourceChanged }
    @Published private var droppedSelection = false
    private var sizes = [URL: Int]()
    private var selectedBytes = 0
    @Published var selection = Set<URL>() {
        didSet { selectedBytes = selection.reduce(0) { $0 + (sizes[$1] ?? 0) } }
    }
    @Published var filter = ""
    private var focus: String?

    init(
        context: AssistantRelatedContext, provider: AssistantModel, reply: Bool,
        assess: Assess?, include: @escaping ([Search.Match]) -> Bool
    ) {
        self.context = context
        self.provider = provider
        self.reply = reply
        self.assess = assess
        self.include = include
    }

    func present(on host: NSWindow, focus: String?, done: @escaping () -> Void) {
        window.title = relatedString("title")
        window.contentViewController = NSHostingController(rootView: Results(model: self))
        window.setContentSize(
            NSSize(
                width: min(560, max(410, host.frame.width - 48)), height: min(526, max(340, host.frame.height - 100))))
        host.beginSheet(window) { [weak self] _ in
            self?.work?.cancel()
            self?.window.contentViewController = nil
            done()
        }
        self.focus = focus
        scanFolder()
    }

    func refresh() {
        guard needsRefresh, operation == nil, window.sheetParent != nil else { return }
        scanFolder()
    }

    private func scanFolder() {
        let previous = search
        let choices = selected
        if previous != nil { operation = .refreshing } else { problem = nil }
        let context = context
        let focus = focus
        work = Task(priority: .userInitiated) {
            defer { if !Task.isCancelled { operation = nil } }
            do {
                let (result, retained) = try await Self.scan(
                    context, focus: focus, previous: previous, choices: choices)
                try Task.checkCancellation()
                sizes = Dictionary(result.matches.map { ($0.id, $0.bytes.count) }, uniquingKeysWith: max)
                if previous != nil {
                    selection = retained
                    droppedSelection = selection.count < choices.count
                }
                problem = nil
                search = result
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                problem = error as? Problem ?? .failed
            }
        }
    }

    @concurrent
    private static func scan(
        _ context: AssistantRelatedContext, focus: String?, previous: Search?, choices: [Search.Match]
    ) async throws -> (Search, Set<URL>) {
        try await validateSource(context)
        let result = try Search.scan(context, focus: focus)
        if let previous, result.checkout != previous.checkout { throw Problem.sourceChanged }
        // A matching path alone cannot carry permission to use changed text.
        let prior = Dictionary(choices.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        let retained = result.matches.filter { prior[$0.id] == $0.bytes }
        if !retained.isEmpty {
            try await Search.validate(retained, checkout: result.checkout, in: context)
        }
        try await validateSource(context)
        return (result, Set(retained.map(\.id)))
    }

    @concurrent
    private static func validateSource(_ context: AssistantRelatedContext, including files: [Search.Match] = [])
        async throws
    {
        try Task.checkCancellation()
        if !files.isEmpty, !context.accepts(files.map(\.id)) { throw Problem.changed }
        guard ReaderFileData.matchesSingleLink(context.document, bytes: Data(context.source.utf8)) else {
            throw Problem.sourceChanged
        }
        try Task.checkCancellation()
    }

    /// Validate the saved passage as well as the chosen files. Discard any
    /// advice tied to the previous snapshot, even after a successful check.
    private func validate(_ files: [Search.Match], in search: Search) async throws {
        do {
            try await Search.validate(files, checkout: search.checkout, in: context)
            try await Self.validateSource(context, including: adding ? files : [])
            try Task.checkCancellation()
        } catch {
            try Task.checkCancellation()
            checkedCount = nil
            reasons = nil
            throw error as? Problem ?? Problem.filesChanged
        }
    }

    /// Escape during verification keeps the file choices and the filter.
    /// Retire the task before allowing a second check of the same selection.
    func stop() {
        work?.cancel()
        work = nil
        operation = nil
        if let alert = window.attachedSheet { window.endSheet(alert, returnCode: .cancel) }
    }

    func close() {
        stop()
        window.sheetParent?.endSheet(window)
    }

    var selected: [Search.Match] { search?.matches.filter { selection.contains($0.id) } ?? [] }
    var canCheck: Bool {
        usable && assess != nil && reasons == nil
            && (!selection.isEmpty || (filter.isEmpty && !droppedSelection)) && count > 0
    }
    private var checkedCount: Int?
    var count: Int { checkedCount ?? search?.candidates(selection: selection).count ?? 0 }

    func check() {
        guard let search, let assess, canCheck else { return }
        problem = nil
        operation = .checking
        let requested = selection
        work = Task {
            defer { if !Task.isCancelled { operation = nil } }
            let files = search.candidates(selection: requested)
            do {
                try Task.checkCancellation()
                let checks = try search.checks(local: provider == .onDevice, selection: requested)
                guard requested.isEmpty || Set(files.map(\.id)) == requested else { throw CocoaError(.fileReadUnknown) }
                var results = [URL: String]()
                for check in checks {
                    try await Self.validateSource(context)
                    try Task.checkCancellation()
                    guard let suggestions = try await assess(check, window) else { return }
                    try Task.checkCancellation()
                    results.merge(suggestions) { first, _ in first }
                }
                // Earlier files can change while the final batch is running.
                if checks.count > 1 {
                    try await validate(files, in: search)
                } else {
                    try await Self.validateSource(context)
                }
                try Task.checkCancellation()
                guard requested == selection else { return }
                checkedCount = files.count
                reasons = results
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                if let issue = error as? Problem {
                    problem = issue
                } else {
                    // A failed assessment is retryable only against current files.
                    let failure = explanation(of: error)
                    do {
                        try await validate(files, in: search)
                        providerFailure = failure
                        problem = .assessmentFailed
                    } catch {
                        guard !Task.isCancelled else { return }
                        problem = error as? Problem ?? .filesChanged
                    }
                }
            }
        }
    }

    /// Name a cause the reader can act on. An empty or malformed reply keeps
    /// the advice to check again or choose files from the list.
    private func explanation(of error: Error) -> String? {
        #if !APP_STORE
            if let failure = error as? AssistantRunner.Failure, failure != .process {
                let turn = AssistantTurn(
                    question: "", provider: provider, scope: .project, project: nil, replying: nil, analyzing: false,
                    focused: nil, exploring: false, requireCheckedEvidence: false)
                return AssistantFailure(failure, turn: turn, command: true).message
            }
        #endif
        guard let failure = error as? AppleAssistant.Failure, failure != .failed else { return nil }
        return failure.message
    }

    var includedCount: Int { selection.count + context.included.count }

    func canToggle(_ id: URL) -> Bool {
        guard usable, let search, let size = sizes[id] else { return false }
        return selection.contains(id) || size <= search.availableBytes - selectedBytes
    }

    func add() {
        guard usable, let search else { return }
        let files = selected
        let paths = selection
        guard !files.isEmpty, files.count == paths.count else {
            problem = .changed
            return
        }
        operation = .adding
        problem = nil
        work = Task {
            defer { if !Task.isCancelled { operation = nil } }
            do {
                try Task.checkCancellation()
                // A new ignore rule or nested checkout can remove access without changing file bytes.
                try await validate(files, in: search)
                try Task.checkCancellation()
                guard window.sheetParent != nil, selection == paths, include(files)
                else {
                    problem = .changed
                    return
                }
                close()
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                problem = error as? Problem ?? .filesChanged
            }
        }
    }

    /// Filtering narrows the rows being browsed, never the explicit set of files.
    /// Keep a visible, removable row for every selection outside the filter.
    var rows: (matches: [Search.Match], kept: [Search.Match]) {
        var matches = [Search.Match]()
        var suggested = [Search.Match]()
        var kept = [Search.Match]()
        for match in search?.matches ?? [] {
            if filter.isEmpty || context.label(match.id).localizedCaseInsensitiveContains(filter)
                || match.excerpt.localizedCaseInsensitiveContains(filter)
            {
                if reasons?[match.id] == nil { matches.append(match) } else { suggested.append(match) }
            } else if selection.contains(match.id) {
                kept.append(match)
            }
        }
        return (suggested + matches, kept)
    }

    private struct Results: View {
        @ObservedObject var model: AssistantProjectSearchSheet

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let search = model.search {
                    HStack {
                        let folder = model.context.root.lastPathComponent
                        let detail = relatedString(search.semantic ? "semantic" : "words", search.matches.count, folder)
                        Label {
                            Text(verbatim: folder).lineLimit(1).truncationMode(.middle)
                        } icon: {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                        }
                        .help(detail).accessibilityLabel(detail)
                        Text(search.matches.count.formatted()).foregroundStyle(.secondary)
                            .monospacedDigit().fixedSize().accessibilityHidden(true)
                        Spacer()
                        if search.matches.count > 1 || !model.filter.isEmpty {
                            TextField(relatedString("filter"), text: $model.filter)
                                .textFieldStyle(.roundedBorder).frame(width: 145)
                        }
                    }
                    if search.partial {
                        ReviewWarning(message: search.coverage.summary(sampled: search.sampled)).font(.callout)
                    }
                    if let reasons = model.reasons {
                        Text(
                            model.provider == .onDevice
                                ? relatedString("localResults", reasons.count, model.count)
                                : relatedString("suggestions", model.provider.title, reasons.count, model.count)
                        ).font(.headline)
                    }
                    if search.matches.isEmpty {
                        Text(relatedString("empty")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        let rows = model.rows
                        // Filtering may move a checked file between groups. Use
                        // native checkboxes without a second selection model.
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                if !rows.kept.isEmpty {
                                    groupTitle(assistantString("Selected files"))
                                    ForEach(rows.kept) { MatchRow(model: model, match: $0) }
                                    if !rows.matches.isEmpty {
                                        Divider()
                                        groupTitle(passageString("otherMatches"))
                                    }
                                }
                                if rows.matches.isEmpty {
                                    Text(knowledgeString("noMatch")).foregroundStyle(.secondary)
                                }
                                ForEach(rows.matches) { MatchRow(model: model, match: $0) }
                            }.padding(10)
                        }
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                } else if model.error == nil {
                    ProgressView(relatedString("searching")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer()
                }
                if let error = model.error, !model.refreshing {
                    ReviewWarning(message: error).font(.callout)
                } else if model.droppedSelection, model.operation == nil, model.reasons == nil {
                    Text(relatedString("selectionUpdated")).font(.callout).foregroundStyle(.secondary)
                }
                if let operation = model.operation {
                    HStack {
                        if operation == .refreshing {
                            ReviewActivityLine(relatedString("searching"))
                        } else {
                            let local = operation == .adding || model.provider == .onDevice
                            ReviewActivityLine(
                                local ? relatedString("localProgress") : relatedString("checking", model.provider.title)
                            )
                        }
                        Spacer()
                        Button(assistantString("Stop")) { model.stop() }.keyboardShortcut(.cancelAction)
                    }
                } else {
                    if model.canCheck {
                        HStack {
                            Button(
                                model.provider == .onDevice
                                    ? relatedString("localCheck") : relatedString("check", model.provider.title)
                            ) { model.check() }
                            Text(relatedString(model.selection.isEmpty ? "scope" : "chosenScope", model.count))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        if model.usable && !model.selection.isEmpty {
                            Text(relatedString("limit", model.includedCount)).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(assistantString("Cancel")) { model.close() }.keyboardShortcut(.cancelAction)
                        if model.needsRefresh {
                            Button(
                                pullRequestString(model.search == nil ? "retry" : "refresh"),
                                systemImage: "arrow.clockwise"
                            ) { model.refresh() }.keyboardShortcut(.defaultAction)
                        } else if model.usable, let search = model.search, !search.matches.isEmpty {
                            Button(relatedString(model.reply ? "reply" : "add")) { model.add() }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.selection.isEmpty || model.selectedBytes > search.availableBytes)
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            }.padding(20).frame(minWidth: 410, minHeight: 340)
        }

        private func groupTitle(_ title: String) -> some View {
            Text(verbatim: title).font(.headline).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
        }
    }

    // Filtering can move a row between groups without changing its file.
    // Read selection and availability together on each presentation.
    private struct MatchRow: View {
        @ObservedObject var model: AssistantProjectSearchSheet
        let match: Search.Match

        var body: some View {
            let selected = model.selection.contains(match.id)
            Toggle(
                isOn: Binding(
                    get: { selected },
                    set: {
                        guard model.canToggle(match.id) else { return }
                        if $0 {
                            model.selection.insert(match.id)
                        } else {
                            model.selection.remove(match.id)
                        }
                    })
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: model.context.label(match.id)).font(.headline).lineLimit(1)
                        .truncationMode(.middle).help(model.context.label(match.id))
                    if let reason = model.reasons?[match.id] {
                        Label(reason, systemImage: "sparkles").foregroundStyle(.primary)
                    }
                    Text(verbatim: match.excerpt).foregroundStyle(.secondary).lineLimit(2).help(
                        match.excerpt)
                }
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.toggleStyle(.checkbox).reviewHover().disabled(!model.canToggle(match.id))
        }
    }
}
