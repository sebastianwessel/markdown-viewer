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

    init(_ error: Error?, turn: AssistantTurn, command: Bool) {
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
        #if !APP_STORE
            case AssistantRunner.Failure.installation:
                message = assistantString("Installation changed. Rescan to continue.")
                recovery = .rescan
            case AssistantRunner.Failure.timeout:
                message = assistantString("Timed out. Try again.")
                recovery = retry
            case AssistantRunner.Failure.permissionDenied:
                message = assistantString("setup.denied")
                recovery = .setup
            case AssistantRunner.Failure.signIn:
                message = assistantString("setup.signIn")
                recovery = .setup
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
