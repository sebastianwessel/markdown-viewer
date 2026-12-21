import Foundation
import FoundationModels

/// A provisional response belongs only to its generating task. Neither other
/// chats nor background work such as branch summaries can receive its updates.
enum AssistantStream {
    @TaskLocal static var onPartial: (@MainActor @Sendable (String) -> Void)?

    @MainActor
    static func publish(_ text: String) throws {
        try Task.checkCancellation()
        guard !text.isEmpty, text.utf8.count <= 256 * 1024 else { return }
        onPartial?(text)
    }

    static func collect<T>(
        _ stream: LanguageModelSession.ResponseStream<T>,
        preview: (LanguageModelSession.ResponseStream<T>.Snapshot) -> String
    ) async throws -> T {
        if onPartial != nil {
            var next = ContinuousClock.now
            for try await snapshot in stream {
                try Task.checkCancellation()
                guard ContinuousClock.now >= next else { continue }
                let text = preview(snapshot)
                guard !text.isEmpty else { continue }
                try await publish(text)
                next = .now.advanced(by: .milliseconds(80))
            }
        }
        // Only the validated complete response may enter history or drive an edit.
        return try await stream.collect().content
    }
}

/// The system model runs on this Mac. No command-line tool, cloud model or
/// implicit retry can receive the reader's prompt through this path.
nonisolated enum AppleAssistant {
    enum Availability: Equatable, Sendable {
        case available, unsupported, disabled, preparing, unavailable
    }

    static func availability() -> Availability {
        let model = SystemLanguageModel.default
        let state = availability(for: model.availability)
        #if compiler(>=6.3)
            // Model services can report .available even when no context can be allocated.
            if #available(macOS 26.4, *), state == .available, model.contextSize == 0 { return .unavailable }
        #endif
        return state
    }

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

    @Generable
    struct Overview {
        @Guide(description: "One sentence about the purpose of the supplied text.")
        var overview: String
        @Guide(
            description:
                "Highest impact first. Include genuine unresolved decisions or gaps, never sample questions. May be empty.",
            .maximumCount(12))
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
        return try await request(prompt, availability: availability()) { text in
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            let stream = session.streamResponse(to: text, generating: Overview.self)
            let result = try await AssistantStream.collect(stream) { snapshot in
                let draft = snapshot.content
                let claims = (draft.findings ?? []).compactMap { item -> String? in
                    guard let tag = item.kind, let claim = item.claim else { return nil }
                    return "[\(tag)] \(claim)"
                }
                return ([draft.overview ?? ""] + claims).joined(separator: "\n")
            }
            return result.markdown
        }
    }

    static func answer(_ prompt: String) async throws -> String {
        return try await request(prompt, availability: availability()) { text in
            // The prompt already includes this context's conversation history.
            // A fresh session prevents unrelated history from leaking between requests.
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            return try await AssistantStream.collect(session.streamResponse(to: text)) { $0.content }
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
            if let failure = error as? LanguageModelSession.GenerationError {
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
