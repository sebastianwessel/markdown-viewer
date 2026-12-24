import AppKit

/// One user action owns its permission sheet, work and streamed output.
/// Stop retires this particular request. A later one may use the same
/// provider and identical question without accepting any of its callbacks.
@MainActor
final class AssistantRequest {
    private enum Phase {
        case permission(NSAlert)
        case checking
        case answering
        case verifying
    }

    let turn: AssistantTurn
    private var phase: Phase
    private var task: Task<Void, Never>?

    init(turn: AssistantTurn, alert: NSAlert?, work: @escaping @MainActor (AssistantRequest) async -> Void) {
        self.turn = turn
        phase = alert.map(Phase.permission) ?? .checking
        task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await work(self)
        }
    }

    var awaitingPermission: Bool {
        if case .permission = phase { return true }
        return false
    }

    var pendingQuestion: String? {
        switch phase {
        case .permission, .checking: nil
        case .answering, .verifying: turn.question
        }
    }

    var acceptsPreview: Bool {
        if case .answering = phase { return task?.isCancelled == false }
        return false
    }

    var activity: String {
        switch phase {
        case .checking, .verifying: decisionString("waiting")
        case .permission, .answering: relatedString("checking", turn.provider.title)
        }
    }

    func checkingSources() { phase = .checking }
    func beginAnswer() { phase = .answering }
    func finishStreaming() { phase = .verifying }

    func cancel() {
        task?.cancel()
        if case .permission(let alert) = phase, let host = alert.window.sheetParent {
            host.endSheet(alert.window, returnCode: .cancel)
        }
    }
}
