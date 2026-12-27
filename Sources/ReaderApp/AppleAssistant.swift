import Foundation
import FoundationModels

/// A provisional response belongs only to its generating task. Neither other
/// chats nor background work such as branch summaries can receive its updates.
enum AssistantStream {
    @TaskLocal static var onPartial: (@MainActor @Sendable (String) -> Void)?

    // Bound transient UI work only. The final response is independently
    // collected and validated even after incremental updates pause.
    static let previewByteBudget = 256 * 1024

    @MainActor
    static func publish(_ text: String) throws {
        try Task.checkCancellation()
        guard !text.isEmpty, text.utf8.count <= previewByteBudget else { return }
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
            description:
                "Copy a unique passage from the source line verbatim, including Markdown. Never translate it."
        )
        var excerpt: String
        @Guide(
            description:
                "One supported claim or question in the requested language. Never supply a missing unit. Use each exact quantity only as written in its excerpt."
        )
        var claim: String
        @Guide(description: "Only for a conflict, the verbatim excerpt that contradicts the first.")
        var otherExcerpt: String?
    }

    @Generable
    struct Clarification {
        @Guide(
            description:
                "One exact short line with genuinely missing information. Copy it verbatim, including Markdown.")
        var excerpt: String
        @Guide(
            description:
                "What specific detail should the author supply so the reader can act? Ask one concise question in the requested language."
        )
        var question: String
    }

    @Generable
    struct Overview {
        @Guide(
            description:
                "Highest priority gaps. Ask only about missing units, times without zones, incomplete steps, undefined conditions or explicitly missing details. Empty when none."
        )
        var questions: [Clarification]
        @Guide(description: "One sentence in the requested language about the purpose of the supplied text.")
        var overview: String
        @Guide(
            description:
                "Other supported findings in order of impact. Do not repeat clarification questions. May be empty."
        )
        var findings: [Finding]

        static func supported(_ kind: String, claim: String, excerpts: [String], input: String?) -> Bool {
            guard !excerpts.isEmpty,
                excerpts.allSatisfy({ excerpt in
                    !excerpt.isEmpty && (input == nil || input?.range(of: excerpt, options: .literal) != nil)
                })
            else { return false }
            return kind == "question" || PassageFacts.supportsQuantities(in: claim, excerpts: excerpts)
        }

        var markdown: String { rendered(input: nil) }

        func rendered(input: String?) -> String {
            func line(_ value: String) -> String {
                value.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            }
            var lines = [String]()
            var verified = [String]()
            for item in questions {
                lines.append("[question] " + line(item.question) + " [[cite:" + line(item.excerpt) + "]]")
            }
            for item in findings {
                let excerpts = [item.excerpt, item.otherExcerpt].compactMap { $0 }.filter { !$0.isEmpty }
                guard Self.supported(item.kind, claim: item.claim, excerpts: excerpts, input: input) else { continue }
                verified.append(contentsOf: excerpts)
                let citations = excerpts.map { "[[cite:" + line($0) + "]]" }
                lines.append("[" + line(item.kind) + "] " + line(item.claim) + " " + citations.joined(separator: " "))
            }
            if PassageFacts.supportsQuantities(in: overview, excerpts: verified) {
                lines.insert(line(overview), at: 0)
            }
            return lines.joined(separator: "\n")
        }
    }

    // Let the framework use its remaining context. The caller owns cancellation.
    static var options: GenerationOptions {
        #if compiler(>=6.4)
            return GenerationOptions(samplingMode: .greedy)
        #else
            return GenerationOptions(sampling: .greedy)
        #endif
    }

    static func analyze(_ prompt: String) async throws -> String {
        return try await request(prompt, availability: availability()) { text in
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            let task =
                "Read the document now. First identify what the author still needs to clarify. Check for bare quantities where the same parameter has no unit. Only ask about details actually missing in the supplied text. Then list supported findings."
            let stream = session.streamResponse(to: text + "\n\n" + task, generating: Overview.self, options: options)
            let result = try await AssistantStream.collect(stream) { snapshot in
                let draft = snapshot.content
                let questions = (draft.questions ?? []).compactMap(\.question).map { "[question] " + $0 }
                let claims = (draft.findings ?? []).compactMap { item -> String? in
                    guard let tag = item.kind, let claim = item.claim,
                        Overview.supported(
                            tag, claim: claim, excerpts: [item.excerpt, item.otherExcerpt].compactMap { $0 },
                            input: text)
                    else { return nil }
                    return "[\(tag)] \(claim)"
                }
                let overview = draft.overview ?? ""
                let summary = overview.contains(where: \.isNumber) ? [] : [overview]
                return (summary + questions + claims).joined(separator: "\n")
            }
            return result.rendered(input: text)
        }
    }

    // Only the foreground Q&A route opts in. Project checks, diffs and branch
    // overviews share answer(_:) but rely on their own response formats.
    @TaskLocal static var questionAnswering = false
    @TaskLocal static var projectSource: String?

    @Generable
    struct Part {
        @Guide(
            description:
                "Copy the exact source lines supporting this point. Never translate them. Preserve Markdown, punctuation, numbers and units. Omit filenames and labels. Empty if unsupported."
        )
        var quotes: [String]
        @Guide(
            description:
                "Answer only the latest request. Write all prose in replyLanguage. Keep each subject with its exact value and units. For a comparison identify the result by its subject. References are added separately. Omit filenames and citation tags."
        )
        var text: String
    }

    @Generable
    struct Parts {
        // Resolve the reply language before copying verbatim evidence. Source
        // text and earlier turns may each be in a different language.
        @Guide(
            description:
                "Name the reply language requested by the reader in the current question. Otherwise use the agreed conversation language or the app default."
        )
        var replyLanguage: String = ""

        @Guide(
            description:
                "Answer each question in order. Use one part per question. For a comparison give one conclusion supported by evidence from both sources."
        )
        var parts: [Part]

        static func supported(_ body: String, quotes: [String]) -> Bool {
            guard let source = AppleAssistant.projectSource, body.contains(where: \.isNumber) else { return true }
            let copied = quotes.filter { !$0.isEmpty && source.range(of: $0, options: .literal) != nil }
            return PassageFacts.supportsQuantities(in: body, excerpts: copied)
        }

        /// A model may attach a unit found elsewhere to a bare number
        /// while citing only the number. Do not publish that inference.
        /// Show the two original lines for inspection, never a new value.
        private static func separateEvidence(_ body: String, quotes: [String]) -> [String]? {
            guard let source = AppleAssistant.projectSource,
                quotes.count == 1, let value = quotes.first, value.contains(where: \.isNumber),
                PassageFacts.units(in: value).isEmpty,
                PassageFacts.units(in: body).count == 1,
                PassageFacts.matchesBareDuration(body, value: value)
            else { return nil }
            let lines = source.split(whereSeparator: \.isNewline).map(String.init)
            guard lines.count(where: { $0 == value }) == 1 else { return nil }
            func subjects(_ text: String) -> Set<String> {
                let words = text.lowercased().split { !$0.isLetter && $0 != "_" }
                return Set(
                    zip(words, words.dropFirst()).compactMap { a, b in
                        guard a.count >= 4, b.count >= 4 else { return nil }
                        return String(a) + " " + String(b)
                    })
            }
            let terms = subjects(value)
            let related = lines.filter { line in
                !line.hasPrefix("#") && !line.contains(where: \.isNumber)
                    && !PassageFacts.units(in: line).isEmpty && !terms.isDisjoint(with: subjects(line))
            }
            guard related.count == 1, let unit = related.first,
                PassageFacts.units(in: unit) == PassageFacts.units(in: body),
                [value, unit].allSatisfy({ line in
                    !line.contains(where: { "[]<>`".contains($0) }) && !line.contains("://")
                })
            else { return nil }
            return [value, unit]
        }

        // Only AssistantEvidence can turn a quote into a source location.
        // Keep model-provided brackets or a fence from escaping a marker.
        var markdown: String {
            var cited = Set<String>()
            var omitted = false
            let answer = parts.compactMap { part -> String? in
                // Pasted history markers are not evidence. Discard bare trailing
                // reference numbers in prose, leaving code and Markdown links intact.
                let body = part.text.replacingOccurrences(
                    of: #"(?m)(?<=[.!?。！？؟])(?:[ \t]+\[[0-9]+\])+[ \t]*$"#,
                    with: "", options: .regularExpression
                ).trimmingCharacters(in: .newlines)
                guard body.contains(where: { !$0.isWhitespace }) else { return nil }
                guard Self.supported(body, quotes: part.quotes) else {
                    if let evidence = Self.separateEvidence(body, quotes: part.quotes),
                        cited.isDisjoint(with: evidence)
                    {
                        cited.formUnion(evidence)
                        return passageString("insightUnitSources") + "\n\n"
                            + evidence.map {
                                "`" + $0 + "` [[cite:" + $0 + "]]"
                            }.joined(separator: "\n\n")
                    }
                    omitted = true
                    return nil
                }
                let markers = part.quotes.compactMap { raw -> String? in
                    let quote = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !quote.isEmpty,
                        !quote.contains(where: \.isNewline), !quote.contains("[["), !quote.contains("]]"),
                        !quote.hasPrefix("```"), !quote.hasPrefix("~~~"), cited.insert(quote).inserted
                    else { return nil }
                    return "[[cite:" + quote + "]]"
                }
                guard !markers.isEmpty else { return body }
                let separator = body.contains(where: \.isNewline) ? "\n\n" : " "
                return body + separator + markers.joined(separator: " ")
            }.joined(separator: "\n\n")
            guard omitted else { return answer }
            return answer.isEmpty
                ? assistantString("No answer could be verified. Try asking about a specific passage.")
                : overviewString("partialHint") + "\n\n" + answer
        }
    }

    static func answer(_ prompt: String) async throws -> String {
        return try await request(prompt, availability: availability()) { text in
            // A fresh session prevents unrelated history from leaking between requests.
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            guard questionAnswering else {
                return try await AssistantStream.collect(session.streamResponse(to: text)) { $0.content }
            }
            let stream = session.streamResponse(to: text, generating: Parts.self, options: options)
            let result = try await AssistantStream.collect(stream) { snapshot in
                (snapshot.content.parts ?? []).compactMap { item -> String? in
                    guard let text = item.text, Parts.supported(text, quotes: item.quotes ?? []) else { return nil }
                    return text
                }.joined(separator: "\n\n")
            }
            return result.markdown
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
        static func classify(_ error: Error) -> Self {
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
