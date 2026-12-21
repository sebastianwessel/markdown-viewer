import Foundation
import FoundationModels

/// The system model runs on this Mac. No command-line tool, cloud model or
/// implicit retry can receive the reader's prompt through this path.
nonisolated enum AppleAssistant {
    enum Availability: Equatable, Sendable {
        case available, unsupported, disabled, preparing, unavailable
    }

    static func availability() -> Availability {
        guard #available(macOS 26, *) else { return .unsupported }
        let model = SystemLanguageModel.default
        let state = availability(for: model.availability)
        #if compiler(>=6.3)
            // Model services can report .available even when no context can be allocated.
            if #available(macOS 26.4, *), state == .available, model.contextSize == 0 { return .unavailable }
        #endif
        return state
    }

    @available(macOS 26, *)
    static func availability(for state: SystemLanguageModel.Availability) -> Availability {
        switch state {
        case .available: return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .unsupported
            case .appleIntelligenceNotEnabled: return .disabled
            case .modelNotReady: return .preparing
            @unknown default: return .unavailable
            }
        }
    }

    // Only the bundled policy belongs in the model's instruction channel.
    // Questions, conversations and all text from a repository stay in the prompt.
    static var instructions: String { assistantString("local.instructions") }

    static func preview(_ prompt: String) -> String {
        instructions + "\n\n" + prompt
    }

    @available(macOS 26, *)
    @Generable
    struct Finding {
        @Guide(description: "Finding category", .anyOf(AssistantFindings.Kind.tags.map(\.rawValue)))
        var kind: String
        @Guide(
            description: "One supported claim or actionable question in the requested language. Keep numbers and units."
        )
        var claim: String
        @Guide(
            description:
                "A unique verbatim passage from one source line in its original language, including Markdown. No added quotes."
        )
        var excerpt: String
        @Guide(description: "Only for a conflict, the verbatim excerpt that contradicts the first.")
        var otherExcerpt: String?
    }

    @available(macOS 26, *)
    @Generable
    struct Overview {
        @Guide(description: "One sentence about the purpose of the supplied text.")
        var overview: String
        @Guide(
            description:
                "Highest impact first. Include genuine unresolved decisions or gaps, never sample questions. May be empty.",
            .maximumCount(6))
        var findings: [Finding]

        var markdown: String {
            func line(_ value: String) -> String {
                value.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            }
            return
                ([line(overview)]
                + findings.map { item in
                    let citations = [item.excerpt, item.otherExcerpt].compactMap { $0 }.map {
                        "[[cite:" + line($0) + "]]"
                    }
                    return "[" + line(item.kind) + "] " + line(item.claim) + " " + citations.joined(separator: " ")
                }).joined(separator: "\n")
        }
    }

    static func analyze(_ prompt: String) async throws -> String {
        guard #available(macOS 26, *) else { throw Failure.unavailable }
        return try await request(prompt, availability: availability()) { text in
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            return try await session.respond(to: text, generating: Overview.self).content.markdown
        }
    }

    static func answer(_ prompt: String) async throws -> String {
        guard #available(macOS 26, *) else { throw Failure.unavailable }
        return try await request(prompt, availability: availability()) { text in
            // The preview already includes this context's conversation history.
            // A fresh session prevents unpreviewed history from leaking between requests.
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            return try await session.respond(to: text).content
        }
    }

    static func request(
        _ prompt: String, availability: Availability, generate: (String) async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        guard availability == .available else { throw Failure.unavailable }
        // Bound very large inputs before tokenization. Only the model can
        // determine whether the complete request fits its actual token window.
        guard prompt.utf8.count <= 2 * 1024 * 1024 else { throw Failure.context }
        let response: String
        do {
            response = try await generate(prompt)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw Failure.classify(error)
        }
        try Task.checkCancellation()
        guard response.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else { throw Failure.failed }
        return response
    }

    enum Failure: Error, Equatable {
        case unavailable, context, language, declined, busy, failed

        /// A model's diagnostics and refusal explanations can contain document text.
        fileprivate static func classify(_ error: Error) -> Self {
            #if compiler(>=6.4)
                if #available(macOS 27, *) {
                    if error is SystemLanguageModel.Error { return .unavailable }
                    if let failure = error as? LanguageModelError {
                        switch failure {
                        case .contextSizeExceeded: return .context
                        case .unsupportedLanguageOrLocale: return .language
                        case .guardrailViolation, .refusal: return .declined
                        case .rateLimited, .timeout: return .busy
                        default: return .failed
                        }
                    }
                }
            #endif
            if #available(macOS 26, *), let failure = error as? LanguageModelSession.GenerationError {
                switch failure {
                case .assetsUnavailable: return .unavailable
                case .exceededContextWindowSize: return .context
                case .unsupportedLanguageOrLocale: return .language
                case .guardrailViolation, .refusal: return .declined
                case .rateLimited, .concurrentRequests: return .busy
                default: return .failed
                }
            }
            return .failed
        }

        var message: String {
            switch self {
            case .unavailable:
                return assistantString(
                    "The on-device model is unavailable. Check Apple Intelligence in System Settings and try again.")
            case .context:
                return assistantString(
                    "This request is too long for the on-device model. Select a shorter passage or start a new chat.")
            case .language:
                return assistantString("The on-device model doesn’t support this language. Try another language.")
            case .declined:
                return assistantString("The on-device model declined this request. Try rephrasing your question.")
            case .busy:
                return assistantString("The on-device model is busy. Try again in a moment.")
            case .failed:
                return assistantString("The on-device model couldn’t answer. Try again.")
            }
        }
    }
}
