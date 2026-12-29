import Foundation

/// Freeze the input for one answer. A partial response can be rendered as
/// prose or a preview of proposed edits, but only a completed answer can enter
/// the transcript, create review actions or satisfy Explore's evidence checks.
struct AssistantTurn {
    let question: String
    let provider: AssistantModel
    let scope: AssistantConversation.Scope
    let project: AssistantProject?
    let replying: AssistantReply?
    let analyzing: Bool
    let focused: AssistantDocumentContext?
    let exploring: Bool
    let requireCheckedEvidence: Bool

    /// Never display unverified prose in Explore, even on a follow-up.
    var allowsPreview: Bool { !exploring || replying?.canEdit == true }

    func preview(_ snapshot: String, document: URL) -> String {
        guard allowsPreview else { return "" }
        if replying?.canEdit == true {
            let names = project?.files.map { $0.url.lastPathComponent } ?? [document.lastPathComponent]
            return AssistantPreview.edits(snapshot, names: names)
        }
        return AssistantPreview.prose(snapshot, analysis: analyzing)
    }

    enum Result {
        case chat
        case clarification(AssistantReply)
        case analysis(AssistantConversation.Turn, partial: Bool)
        case edits(AssistantConversation.Turn, partial: Bool)

        @MainActor
        func present(
            on model: AssistantOverview, source: String, project: AssistantProject?,
            origin: (revision: UUID, index: Int)? = nil
        ) -> Bool {
            switch self {
            case .chat, .clarification: return false
            case .analysis(let turn, let partial):
                model.load(source: source, turn: turn, partial: partial, project: project, background: true)
            case .edits(let turn, let partial):
                model.reviewProposals(turn, source: source, project: project, partial: partial, origin: origin)
            }
            return true
        }
    }

    /// Validate potentially large answers away from AppKit. Publish the
    /// completed exchange only after the owner rechecks its active request.
    @concurrent
    func verified(
        _ reply: AssistantInference.Reply, in snapshot: AssistantConversation
    ) async throws -> (Result, AssistantConversation.Turn)? {
        try Task.checkCancellation()
        var copy = snapshot
        guard let result = try record(reply.text, in: &copy, coverage: reply.coverage),
            let exchange = copy.turns(scope: scope, provider: provider).last
        else { return nil }
        try Task.checkCancellation()
        return (result, exchange)
    }

    /// Keep model callbacks outside the mutation of the transcript.
    func record(
        _ answer: String, in conversation: inout AssistantConversation,
        coverage: AssistantInference.Reply.Coverage? = nil
    ) throws -> Result? {
        if coverage != nil && (analyzing || replying != nil || provider != .onDevice) { return nil }
        if let replying, replying.canEdit {
            guard let source = conversation.contexts[scope] else { return nil }
            let result = try replying.review(answer, answer: question, source: source, project: project)
            // An empty proposal list is a valid request for a human decision.
            // Rejected edits instead need a visible recovery path.
            if result.partial && result.turn.proposals.isEmpty { throw AssistantReply.Failure.unverified }
            guard conversation.append(result.turn, scope: scope, provider: provider) else { return nil }
            if result.turn.proposals.isEmpty {
                return .clarification(replying.asking(result.turn.answer, after: question))
            }
            return .edits(result.turn, partial: result.partial)
        }
        guard
            let turn = conversation.append(
                question: replying?.message(question) ?? question, answer: answer, scope: scope,
                provider: provider, analysis: analyzing, focused: focused, project: project,
                exploring: exploring, requireCheckedEvidence: requireCheckedEvidence, coverage: coverage)
        else { return nil }
        guard analyzing else { return .chat }
        let partial = [.diffExcerpts, .excerpt, .checkpoint].contains(scope) || project?.excerptsOnly == true
        return .analysis(turn, partial: partial)
    }
}
