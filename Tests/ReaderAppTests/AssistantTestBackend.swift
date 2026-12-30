@testable import ReaderApp

// Existing test doubles provide raw snapshots. Keep overrides isolated from
// the production provider path and use typed evidence doubles for new tests.
extension ReviewAssistant.Services {
    var localProposal: AssistantInference.Generate {
        get { inference.proposal }
        set { inference.proposal = newValue }
    }
    var localAnswer: AssistantInference.Generate {
        get { inference.answer }
        set {
            inference.answer = newValue
            inference.proposal = newValue
            inference.analysis = { prompt, _ in try await newValue(prompt) }
            inference.evidence = nil
        }
    }
    #if !APP_STORE
        var answer: (String, AssistantInstallation) async throws -> String {
            get { inference.external }
            set { inference.external = newValue }
        }
    #endif
}
