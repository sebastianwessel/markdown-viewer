import Foundation

/// Compute one optional shortcut after typing stops. The ordinary Send action
/// always retains its normal scope. No unfinished result can authorize a send.
@MainActor
final class AssistantMatchingPassages {
    private var work: Task<Void, Never>?
    private var input: (question: String, source: String)?
    private(set) var context: AssistantDocumentContext?

    func clear() {
        work?.cancel()
        work = nil
        input = nil
        context = nil
    }

    func result(for question: String, source: String) -> AssistantDocumentContext? {
        guard matches(question, source) else { return nil }
        return context
    }

    private func matches(_ question: String, _ source: String) -> Bool {
        input?.question.utf8.elementsEqual(question.utf8) == true
            && input?.source.utf8.elementsEqual(source.utf8) == true
    }

    func prepare(question: String, source: String, update: @escaping @MainActor () -> Void) {
        guard !matches(question, source) else { return }
        clear()
        input = (question, source)
        work = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(260))
                let scan = Task.detached(priority: .utility) {
                    try AssistantDocumentContext.select(
                        source: source, question: question, maximumBytes: min(6000, source.utf8.count / 2))
                }
                let match = try await withTaskCancellationHandler {
                    try await scan.value
                } onCancel: {
                    scan.cancel()
                }
                guard let self, !Task.isCancelled, matches(question, source) else { return }
                context = match
                work = nil
                if match != nil { update() }
            } catch { return }
        }
    }
}
