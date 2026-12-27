#if !APP_STORE
    @testable import ReaderApp

    /// A benchmark must never inherit an account default or fall back to another model.
    enum LiveCodex {
        static let model = "gpt-6.1-terra"
        static let options = AssistantModelOptions(model: model, effort: "low")

        static func exploreSuffix(_ source: String, explaining: Bool) -> String {
            [source, PassageAnswer.instructions, PassageAnswer.languageInstruction(explainPassages: explaining)]
                .joined(separator: "\n\n")
        }

        static func permits(_ installation: AssistantInstallation) -> Bool {
            guard installation.provider == .codex, installation.options == options,
                let arguments = try? AssistantRunner.arguments(for: installation)
            else { return false }
            return arguments == Array(ReviewAssistantCodex.arguments.dropLast())
                + ["--model", model, "-c", #"model_reasoning_effort="low""#, "-"]
        }
    }
#endif
