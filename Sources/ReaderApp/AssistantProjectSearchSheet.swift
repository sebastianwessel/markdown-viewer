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
    @Published private(set) var checking = false
    @Published private(set) var adding = false
    @Published private(set) var reasons: [URL: String]?
    @Published private(set) var error: String?
    @Published var selection = Set<URL>()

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
        let context = context
        let scan = Task.detached(priority: .userInitiated) { try Search.scan(context, focus: focus) }
        work = Task {
            do {
                let result = try await withTaskCancellationHandler {
                    try await scan.value
                } onCancel: {
                    scan.cancel()
                }
                try Task.checkCancellation()
                search = result
            } catch is CancellationError {} catch {
                self.error = relatedString("failed")
            }
        }
    }

    func close() {
        work?.cancel()
        if let alert = window.attachedSheet { window.endSheet(alert, returnCode: .cancel) }
        window.sheetParent?.endSheet(window)
    }

    var selected: [Search.Match] { search?.matches.filter { selection.contains($0.id) } ?? [] }
    var canCheck: Bool { assess != nil && count > 0 && reasons == nil }
    private var checkedCount: Int?
    var count: Int { checkedCount ?? search?.candidates(local: provider == .onDevice, selection: selection).count ?? 0 }

    func check() {
        guard let search, let assess, canCheck, !checking, !adding else { return }
        error = nil
        checking = true
        work = Task {
            defer { checking = false }
            do {
                let request = try Search.Check(search, local: provider == .onDevice, selection: selection)
                if let results = try await assess(request, window) {
                    checkedCount = request.candidates.count
                    reasons = results
                }
            } catch is CancellationError {} catch {
                self.error = relatedString("assessmentFailed")
            }
        }
    }

    var includedCount: Int { selection.count + context.included.count }

    func canToggle(_ id: URL) -> Bool {
        !checking && !adding && (selection.contains(id) || includedCount < AssistantProject.maxItems)
    }

    func add() {
        guard !checking, !adding, let search else { return }
        let files = selected
        let paths = selection
        guard !files.isEmpty, files.count == paths.count, context.accepts(files.map(\.id)) else {
            error = relatedString("changed")
            return
        }
        adding = true
        error = nil
        work = Task {
            defer { adding = false }
            do {
                // A new ignore rule or nested checkout can remove access without changing file bytes.
                try await Search.validate(files, checkout: search.checkout, in: context)
                try Task.checkCancellation()
                guard window.sheetParent != nil, selection == paths, include(files) else {
                    self.error = relatedString("changed")
                    return
                }
                close()
            } catch is CancellationError {} catch {
                self.error = passageString("unavailable")
            }
        }
    }

    private struct Results: View {
        @ObservedObject var model: AssistantProjectSearchSheet
        @State private var filter = ""
        private var results: [Search.Match] {
            let list =
                model.search?.matches.filter {
                    filter.isEmpty || model.context.label($0.id).localizedCaseInsensitiveContains(filter)
                        || $0.excerpt.localizedCaseInsensitiveContains(filter)
                } ?? []
            guard let reasons = model.reasons else { return list }
            return list.filter { reasons[$0.id] != nil } + list.filter { reasons[$0.id] == nil }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let search = model.search {
                    HStack {
                        Text(
                            relatedString(
                                search.semantic ? "semantic" : "words", search.matches.count,
                                model.context.root.lastPathComponent)
                        )
                        .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        if search.matches.count > 6 {
                            TextField(relatedString("filter"), text: $filter).textFieldStyle(.roundedBorder).frame(
                                width: 145)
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
                        let matches = results
                        List(matches) { match in
                            Toggle(
                                isOn: Binding(
                                    get: { model.selection.contains(match.id) },
                                    set: {
                                        if $0 {
                                            model.selection.insert(match.id)
                                        } else {
                                            model.selection.remove(match.id)
                                        }
                                    })
                            ) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: model.context.label(match.id)).font(.headline).lineLimit(1)
                                        .truncationMode(.middle)
                                    if let reason = model.reasons?[match.id] {
                                        Label(reason, systemImage: "sparkles").foregroundStyle(Color.accentColor)
                                    }
                                    Text(verbatim: match.excerpt).foregroundStyle(.secondary).lineLimit(2).help(
                                        match.excerpt)
                                }
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.toggleStyle(.checkbox).reviewHover().disabled(!model.canToggle(match.id))
                        }
                        .listStyle(.inset)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            if matches.isEmpty { Text(knowledgeString("noMatch")).foregroundStyle(.secondary) }
                        }
                    }
                } else if model.error == nil {
                    ProgressView(relatedString("searching")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer()
                }
                if let error = model.error { ReviewWarning(message: error).font(.callout) }
                if model.adding {
                    ReviewActivityLine(relatedString("localProgress"))
                } else if model.canCheck && (filter.isEmpty || model.checking) {
                    HStack {
                        if model.checking {
                            ReviewActivityLine(
                                model.provider == .onDevice
                                    ? relatedString("localProgress") : relatedString("checking", model.provider.title))
                        } else {
                            Button(
                                model.provider == .onDevice
                                    ? relatedString("localCheck") : relatedString("check", model.provider.title)
                            ) { model.check() }
                            Text(relatedString(model.selection.isEmpty ? "scope" : "chosenScope", model.count)).font(
                                .callout
                            ).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    if !model.selection.isEmpty || model.includedCount >= AssistantProject.maxItems {
                        Text(relatedString("limit", model.includedCount)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(assistantString("Cancel")) { model.close() }.keyboardShortcut(.cancelAction)
                    Button(relatedString(model.reply ? "reply" : "add")) { model.add() }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            model.checking || model.adding || model.selection.isEmpty
                                || model.includedCount > AssistantProject.maxItems
                        )
                        .keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(minWidth: 410, minHeight: 340)
        }
    }
}
