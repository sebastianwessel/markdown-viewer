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
        failure = nil
    }

    func stop() {
        generation = UUID()
        work?.cancel()
        work = nil
        preview = []
        running = false
    }

    var nextCount: Int {
        min(Self.batchSize, min(Self.maximumAnswers, files.count) - answers.count)
    }

    func prepare(git: GitInspection = GitInspection(outputLimit: 1024 * 1024)) {
        guard let revision, !running, nextCount > 0, preview.isEmpty else { return }
        let pending = Array(files.dropFirst(answers.count).prefix(nextCount))
        let token = generation
        running = true
        failure = nil
        work = Task { [weak self] in
            var prepared: [Request] = []
            for file in pending {
                guard !Task.isCancelled, self?.generation == token else { return }
                let patch = try? await git.branchPatch(file, base: revision.base, head: revision.head)
                let prompt = patch.flatMap { value in
                    value.isEmpty || value.utf8.count > 6_000 ? nil : summaryString("overviewPrompt") + "\n\n" + value
                }
                prepared.append(
                    Request(
                        path: file.path, prompt: prompt, fallback: summaryString(patch == "" ? "noText" : "inspect")))
            }
            guard !Task.isCancelled, self?.generation == token else { return }
            self?.work = nil
            self?.preview = prepared
            self?.running = false
        }
    }

    func start(
        answer: @escaping @Sendable (String) async throws -> String = { try await AppleAssistant.answer($0) }
    ) {
        guard !running, !preview.isEmpty else { return }
        let pending = preview
        let token = generation
        running = true
        preview = []
        work = Task { [weak self] in
            defer {
                if self?.generation == token { self?.stop() }
            }
            for file in pending {
                guard !Task.isCancelled, self?.generation == token else { return }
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
                } catch {
                    result = Result(text: summaryString("inspect"), generated: false)
                }
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.answers[file.path] = result
            }
        }
    }
}

struct BranchOverviewPane: View {
    @ObservedObject var overview: BranchOverview
    let open: (URL) -> Void

    @ViewBuilder private var batchActions: some View {
        Button(summaryString(overview.preview.contains { $0.prompt != nil } ? "onDevice" : "skip")) {
            overview.start()
        }.buttonStyle(.borderedProminent)
        Button(summaryString("cancel")) { overview.stop() }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(summaryString("localOnly")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = overview.failure {
                Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if overview.running {
                HStack {
                    ProgressView().controlSize(.small).accessibilityLabel(assistantString("Waiting for a reply…"))
                    Button(summaryString("stop")) { overview.stop() }
                }
            } else if !overview.preview.isEmpty {
                ForEach(overview.preview, id: \.path) { file in
                    DisclosureGroup {
                        Text(verbatim: file.prompt ?? file.fallback).font(.system(.caption, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    } label: {
                        Text(verbatim: file.path).lineLimit(2).truncationMode(.middle).help(file.path)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: ReaderChrome.gap) { batchActions }.fixedSize()
                    VStack(alignment: .leading, spacing: ReaderChrome.gap) { batchActions }
                }
            } else if overview.nextCount > 0 {
                Button {
                    overview.prepare()
                } label: {
                    Label(
                        overview.nextCount == 1
                            ? summaryString("oneFile")
                            : String(format: summaryString("batch"), overview.nextCount),
                        systemImage: "eye"
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else if overview.files.count > overview.answers.count {
                Text(summaryString("limit")).font(.caption)
            }
            Text(String(format: summaryString("processed"), overview.answers.count, overview.files.count))
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(ReaderChrome.gap)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                controls
                Divider()
                ForEach(overview.files, id: \.path) { file in
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            open(file.url)
                        } label: {
                            Text(verbatim: file.path).lineLimit(2).truncationMode(.middle)
                                .multilineTextAlignment(.leading)
                        }.buttonStyle(.link).help(file.path)
                        if let result = overview.answers[file.path] {
                            Text(verbatim: result.text).foregroundStyle(result.generated ? Color.primary : .secondary)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }.padding(ReaderChrome.gap)
                    Divider()
                }
            }
        }.onDisappear { overview.stop() }
    }
}
