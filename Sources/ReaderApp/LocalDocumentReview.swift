import Foundation
import ReaderRendering

/// One saved reading copy at a time. This path has no provider discovery,
/// tool access, project inventory, conversation history or sharing permission.
@MainActor
final class LocalDocumentReview {
    static let key = "PrepareLocalDocumentReview"
    static let changed = Notification.Name("PrepareLocalDocumentReviewChanged")

    var onPreparing: (() -> (() -> Void)?)?
    private var finishActivity: (() -> Void)?
    private var work: Task<Void, Never>?
    private var generation = UUID()
    private var prepared: (url: URL, source: String, turn: AssistantConversation.Turn)?
    private var attempted: URL?
    var defaults = UserDefaults.standard
    var delay = Duration.seconds(2)
    // Mounted readers in the test suite must never start inference on their
    // own. Tests of preparation supply a fake model and its availability.
    var ready: () -> Bool = {
        NSClassFromString("XCTestCase") == nil && AppleAssistant.availability() == .available
    }
    var generate: (String) async throws -> String = AssistantInference().analysis

    static func preferred(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    var enabled: Bool {
        guard Self.preferred(in: defaults) else { return false }
        #if !APP_STORE
            let chosen =
                defaults.string(forKey: AssistantModel.defaultKey)
                ?? defaults.string(forKey: AssistantModel.lastUsedKey)
            if let chosen, chosen != AssistantModel.onDevice.preference { return false }
        #endif
        return true
    }

    func cancel() {
        generation = UUID()
        work?.cancel()
        finishActivity?()
        finishActivity = nil
        work = nil
    }

    func reset() {
        cancel()
        attempted = nil
        prepared = nil
    }

    private func unchanged(_ url: URL, _ source: String) -> Bool {
        (try? ReaderFileData.read(url, maximumBytes: 8192)) == Data(source.utf8)
    }

    func schedule(
        url: URL, source: String, current: @escaping @MainActor () -> Bool,
        completed: @escaping @MainActor () -> Void
    ) {
        guard enabled, work == nil, attempted != url, url.isFileURL,
            source.utf8.count <= 8192, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        let id = UUID()
        generation = id
        work = Task(priority: .utility) { [weak self, delay] in
            do {
                try await Task.sleep(for: delay)
                guard let self, generation == id else { return }
                defer { if generation == id { work = nil } }
                guard enabled, current(), ready(), !Task.isCancelled, unchanged(url, source) else { return }
                var conversation = AssistantConversation(markdown: source, diff: nil, selection: nil)
                let question = AssistantConversation.Scope.document.summaryQuestion
                let prompt = conversation.prompt(
                    question, scope: .document, provider: .onDevice, includeCitations: false,
                    instructions: AssistantConversation.analysisInstructions(for: .onDevice))
                if let onPreparing {
                    guard let finish = onPreparing() else { return }
                    finishActivity = finish
                }
                defer {
                    if generation == id {
                        finishActivity?()
                        finishActivity = nil
                    }
                }
                let answer = try await generate(prompt)
                guard !Task.isCancelled, generation == id, enabled, current(), unchanged(url, source) else { return }
                attempted = url
                conversation.append(
                    question: question, answer: answer, scope: .document, provider: .onDevice, analysis: true)
                guard let turn = conversation.turns(scope: .document, provider: .onDevice).last else { return }
                prepared = (url, source, turn)
                completed()
            } catch {
                if let self, generation == id, !Task.isCancelled { attempted = url }
            }
        }
    }

    func take(url: URL, source: String) -> AssistantConversation.Turn? {
        guard enabled, let prepared, prepared.url == url,
            prepared.source.utf8.elementsEqual(source.utf8), unchanged(url, source)
        else { return nil }
        self.prepared = nil
        return prepared.turn
    }
}
