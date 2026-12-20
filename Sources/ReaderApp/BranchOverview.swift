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
        running = false
    }

    var nextCount: Int {
        min(Self.batchSize, min(Self.maximumAnswers, files.count) - answers.count)
    }

    func start(
        git: GitInspection = GitInspection(outputLimit: 1024 * 1024),
        answer: @escaping @Sendable (String) async throws -> String = { try await AppleAssistant.answer($0) }
    ) {
        guard let revision, !running, nextCount > 0 else { return }
        let pending = Array(files.dropFirst(answers.count).prefix(nextCount))
        let token = generation
        running = true
        failure = nil
        work = Task { [weak self] in
            defer {
                if self?.generation == token { self?.stop() }
            }
            for file in pending {
                guard !Task.isCancelled, self?.generation == token else { return }
                let result: Result
                do {
                    let patch = try await git.branchPatch(file, base: revision.base, head: revision.head)
                    try Task.checkCancellation()
                    if patch.isEmpty {
                        result = Result(text: summaryString("noText"), generated: false)
                    } else if patch.utf8.count > 6_000 {
                        result = Result(text: summaryString("inspect"), generated: false)
                    } else {
                        let text = try await answer(summaryString("overviewPrompt") + "\n\n" + patch)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        result =
                            text.isEmpty || text.count > 600
                            ? Result(text: summaryString("inspect"), generated: false)
                            : Result(text: text, generated: true)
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

    var body: some View {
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
            } else if overview.nextCount > 0 {
                Button {
                    overview.start()
                } label: {
                    Label(
                        overview.nextCount == 1
                            ? summaryString("oneFile")
                            : String(format: summaryString("batch"), overview.nextCount),
                        systemImage: "sparkles"
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else if overview.files.count > overview.answers.count {
                Text(summaryString("limit")).font(.caption)
            }
            Text(String(format: summaryString("processed"), overview.answers.count, overview.files.count))
                .font(.caption).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
        Divider()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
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
                    }.padding(10)
                    Divider()
                }
            }
        }.onDisappear { overview.stop() }
    }
}
