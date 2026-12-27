import ReaderRendering
import SwiftUI

/// A short, private reading list. One prompt per document keeps answers tied
/// to their actual file, even if a document tries to impersonate another one.
@MainActor
final class BranchOverview: ObservableObject {
    struct Revision: Equatable {
        let root: URL
        let base: String
        let target: String
        let head: String
    }

    struct Result: Equatable {
        let text: String
        let generated: Bool
    }

    struct Request: Equatable {
        let path: String
        let prompt: String?
        let fallback: String
    }

    /// The batch is prepared from the pinned commits. Only a separate, explicit
    /// action can send these exact prompt strings to the on-device model.
    @Published private(set) var preview: [Request] = []
    @Published private(set) var selected: Set<String> = []
    @Published private(set) var currentFile: String?
    private var excluded: Set<String> = []
    private(set) var revision: Revision?
    private(set) var files: [GitChange] = []
    @Published private(set) var answers: [String: Result] = [:]
    @Published private(set) var running = false
    @Published private(set) var failure: String?
    private var work: Task<Void, Never>?
    private var generation = UUID()
    private static let batchSize = 5
    private static let maximumAnswers = 100

    deinit { work?.cancel() }

    func update(_ snapshot: GitSnapshot) {
        guard let base = snapshot.baseCommit, let head = snapshot.currentCommit,
            let target = snapshot.targetCommit, snapshot.changes.count > 1
        else {
            reset()
            return
        }
        let next = Revision(root: snapshot.change.root, base: base, target: target, head: head)
        guard next != revision || files != snapshot.changes else { return }
        reset()
        revision = next
        files = snapshot.changes
    }

    func reset() {
        stop()
        revision = nil
        files = []
        answers = [:]
        excluded = []
    }

    func stop() {
        generation = UUID()
        work?.cancel()
        work = nil
        preview = []
        selected = []
        currentFile = nil
        failure = nil
        running = false
    }

    var nextCount: Int {
        min(Self.batchSize, min(Self.maximumAnswers, files.count) - answers.count)
    }

    func setIncluded(_ included: Bool, path: String) {
        guard !running, preview.contains(where: { $0.path == path && $0.prompt != nil }) else { return }
        if included {
            selected.insert(path)
            excluded.remove(path)
        } else {
            selected.remove(path)
            excluded.insert(path)
        }
    }

    var summarizedCount: Int { answers.values.count { $0.generated } }

    var canSwitchBatch: Bool {
        !running && !preview.isEmpty && min(Self.maximumAnswers, files.count) - answers.count > preview.count
    }

    /// Leave unchecked files available for a later batch. A skipped patch
    /// never becomes a generated summary or causes a model request.
    func skip() {
        guard !running, !preview.isEmpty, selected.isEmpty else { return }
        let advance = canSwitchBatch
        for file in preview where file.prompt == nil {
            answers[file.path] = Result(text: file.fallback, generated: false)
        }
        preview.removeAll { $0.prompt == nil }
        if advance {
            prepare(next: true)
        } else {
            stop()
        }
    }

    func prepare(next: Bool = false, git: GitInspection = GitInspection(outputLimit: 1024 * 1024)) {
        guard let revision, !running, nextCount > 0, preview.isEmpty || (next && canSwitchBatch) else { return }
        // An unchecked file may precede a completed one. Never repeat an
        // earlier answer or silently treat an unchecked file as reviewed.
        let remaining = files.prefix(Self.maximumAnswers).filter { answers[$0.path] == nil }
        let last = remaining.lastIndex { $0.path == preview.last?.path }
        let start = last.map { ($0 + 1) % remaining.count } ?? 0
        let pending = remaining.dropFirst(start).prefix(nextCount)
        let token = generation
        running = true
        failure = nil
        preview = []
        selected = []
        work = Task { [weak self] in
            var prepared: [Request] = []
            for file in pending {
                guard !Task.isCancelled, self?.generation == token else { return }
                let patch = try? await git.branchPatch(file, base: revision.base, head: revision.head)
                let prompt: String? = patch.flatMap { value in
                    guard !value.isEmpty, value.utf8.count <= 6_000 else { return nil }
                    return summaryString("overviewPrompt") + "\n\n" + AssistantLanguage.instruction + "\n\n" + value
                }
                prepared.append(
                    Request(
                        path: file.path, prompt: prompt, fallback: summaryString(patch == "" ? "noText" : "inspect")))
            }
            guard !Task.isCancelled, self?.generation == token else { return }
            guard let self else { return }
            work = nil
            preview = prepared
            selected = Set(prepared.compactMap { $0.prompt == nil ? nil : $0.path }).subtracting(excluded)
            running = false
        }
    }

    func start(
        answer: @escaping @Sendable (String) async throws -> String = { try await AssistantInference().generate($0) }
    ) {
        guard !running, !preview.isEmpty, !selected.isEmpty else { return }
        let pending = preview.filter { $0.prompt == nil || selected.contains($0.path) }
        let token = generation
        failure = nil
        running = true
        work = Task { [weak self] in
            defer {
                if self?.generation == token {
                    self?.currentFile = nil
                    self?.work = nil
                    self?.running = false
                    if self?.failure == nil { self?.stop() }
                }
            }
            for file in pending {
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.currentFile = file.path
                let result: Result
                do {
                    if let prompt = file.prompt {
                        let text = try await answer(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
                        result =
                            text.isEmpty || text.count > 600
                            ? Result(text: file.fallback, generated: false)
                            : Result(text: text, generated: true)
                    } else {
                        result = Result(text: file.fallback, generated: false)
                    }
                } catch let error as AppleAssistant.Failure where error != .context {
                    guard self?.generation == token else { return }
                    self?.failure = error.message
                    return
                } catch AppleAssistant.Failure.context {
                    result = Result(text: summaryString("inspect"), generated: false)
                } catch {
                    guard !Task.isCancelled, self?.generation == token else { return }
                    self?.failure = AppleAssistant.Failure.failed.message
                    return
                }
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.answers[file.path] = result
                self?.preview.removeAll { $0.path == file.path }
                self?.selected.remove(file.path)
            }
        }
    }
}

struct BranchOverviewPane: View {
    @ObservedObject var overview: BranchOverview
    let open: (URL) -> Void

    @ViewBuilder private var action: some View {
        if overview.running {
            ReviewActivityLine(
                overview.currentFile.map {
                    String(format: summaryString("summarizing"), $0)
                } ?? summaryString("preparing"), cancel: overview.stop)
        } else if !overview.preview.isEmpty {
            if let error = overview.failure {
                Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: ReaderChrome.gap) {
                if overview.selected.isEmpty {
                    Button(summaryString("skip")) { overview.skip() }
                } else {
                    Button(overview.failure == nil ? summaryString("onDevice") : pullRequestString("retry")) {
                        overview.start()
                    }
                    .buttonStyle(.borderedProminent)
                }
                if overview.canSwitchBatch && !overview.selected.isEmpty {
                    Button {
                        overview.prepare(next: true)
                    } label: {
                        Image(systemName: "chevron.forward")
                            .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(summaryString("nextBatch"))
                    .help(summaryString("nextBatch"))
                }
            }
        } else if overview.nextCount > 0 {
            Button(
                overview.nextCount == 1
                    ? summaryString("oneFile")
                    : String(format: summaryString("batch"), overview.nextCount)
            ) { overview.prepare() }
        } else if overview.files.count > overview.answers.count {
            Text(summaryString("limit")).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func row(_ file: GitChange) -> some View {
        let request = overview.preview.first { $0.path == file.path }
        let title = Text(verbatim: file.path).lineLimit(2).truncationMode(.middle)
            .multilineTextAlignment(.leading).help(file.path)
        return VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            HStack(spacing: ReaderChrome.gap) {
                if request?.prompt != nil {
                    Toggle(
                        isOn: Binding(
                            get: { overview.selected.contains(file.path) },
                            set: { overview.setIncluded($0, path: file.path) }
                        )
                    ) { title }
                    .toggleStyle(.checkbox)
                    .disabled(overview.running)
                } else {
                    title
                }
                Spacer(minLength: 0)
                Button {
                    open(file.url)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(summaryString("openFile") + " · " + file.path)
                .help(summaryString("openFile"))
            }
            if let result = overview.answers[file.path] {
                Text(verbatim: result.text).foregroundStyle(result.generated ? Color.primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else if let request, request.prompt == nil {
                Text(verbatim: request.fallback).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .reviewCard(selected: overview.currentFile == file.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            if overview.summarizedCount == 0 {
                Text(summaryString("localOnly")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(String(format: summaryString("summarized"), overview.summarizedCount, overview.files.count))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            action
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ReaderChrome.gap) {
                        ForEach(overview.files, id: \.path) { file in row(file) }
                    }
                }
                .onChange(of: overview.running) { _, running in
                    if !running, let first = overview.preview.first { proxy.scrollTo(first.path, anchor: .top) }
                }
            }
        }
        .padding(ReaderChrome.inset)
        .onAppear { overview.prepare() }
        .onDisappear { overview.stop() }
    }
}
