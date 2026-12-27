import Foundation

/// User-facing failures never expose runner diagnostics or private input.
/// Only a transient failure can repeat the original turn, on explicit request.
@MainActor
struct AssistantFailure {
    enum Recovery {
        case setup, rescan
        case retry(AssistantTurn, command: Bool)
    }

    let message: String
    let recovery: Recovery?
    #if !APP_STORE
        let localRetry: (turn: AssistantTurn, command: Bool)?
    #endif

    init(_ error: Error?, turn: AssistantTurn, command: Bool) {
        #if !APP_STORE
            // A reply belongs to a particular provider's question, proposal or decision.
            localRetry = turn.provider.externalProvider != nil && turn.replying == nil ? (turn, command) : nil
        #endif
        let retry = Recovery.retry(turn, command: command)
        let empty = assistantString("No answer received. Try again or choose another assistant.")
        guard let error else {
            message = turn.exploring ? passageString("unverifiedExplanation") : empty
            recovery = retry
            return
        }
        switch error {
        case AssistantReply.Failure.unverified:
            message = replyString("unverified")
            recovery = retry
        case AssistantReply.Failure.unreadable:
            message = replyString("unreadable")
            recovery = retry
        case let failure as AppleAssistant.Failure:
            message = failure.message
            switch failure {
            case .unavailable: recovery = .rescan
            case .busy, .failed: recovery = retry
            case .context, .language, .declined: recovery = nil
            }
        case is LocalEvidenceReasoner.Failure:
            message = passageString("unverifiedExplanation")
            recovery = retry
        #if !APP_STORE
            case AssistantRunner.Failure.installation:
                message =
                    turn.provider == .external(.opencode)
                    ? openCodeString("reconnect") : assistantString("setup.changed")
                recovery = .rescan
            case AssistantRunner.Failure.timeout:
                message = assistantString("response.timeout")
                recovery = retry
            case AssistantRunner.Failure.context:
                message = assistantString("response.context")
                recovery = nil
            case AssistantRunner.Failure.responseTooLarge:
                message = assistantString("response.tooLarge")
                recovery = nil
            case AssistantRunner.Failure.permissionDenied:
                message = assistantString("setup.denied")
                recovery = .setup
            case AssistantRunner.Failure.signIn:
                if turn.provider == .external(.opencode) {
                    message = openCodeString("reconnect")
                    recovery = .rescan
                } else {
                    message = assistantString("setup.signIn")
                    recovery = .setup
                }
            case AssistantRunner.Failure.network:
                message = assistantString("Check your connection, then try again.")
                recovery = retry
            case AssistantRunner.Failure.usageLimit:
                message = assistantString("Usage limit reached. Try later or choose another assistant.")
                recovery = nil
            case AssistantRunner.Failure.unsupportedModel:
                message = assistantString("model.rejected")
                recovery = nil
            case AssistantRunner.Failure.unsupportedCLI:
                message = assistantString("setup.update")
                recovery = .setup
        #endif
        default:
            message = empty
            recovery = retry
        }
    }
}
