import CryptoKit
import Foundation

/// A destination is fixed before work starts. A local operation never owns
/// an external installation. Remote work requires the exact approved instance.
struct AssistantInference {
    typealias Generate = (String) async throws -> String
    typealias Evidence = (LocalEvidenceReasoner.Input) async throws -> LocalEvidenceReasoner.Response
    struct Reply {
        let text: String
        var coverage: Coverage?
        /// Produced only from a validated structured answer. The source and
        /// text snapshots expire when the conversation records the turn.
        struct Coverage {
            fileprivate let source: String
            fileprivate let reply: String
            fileprivate let revision: SHA256.Digest?
            fileprivate let selection: String?
            fileprivate let scope: AssistantConversation.Scope
            fileprivate let focus: [NSRange]?
            let evidence: [AssistantEvidence]
            let partial: Bool
            let unanswered: [String]

            func matches(
                answer: String, context: String, scope: AssistantConversation.Scope,
                project: AssistantProject?, focused: AssistantDocumentContext?
            ) -> Bool {
                self.scope == scope && selection == project?.highlight && revision == project?.revision
                    && focus == focused?.ranges
                    && reply.utf8.elementsEqual(answer.utf8) && source.utf8.elementsEqual(context.utf8)
            }
        }
    }

    var analysis: (String, String) async throws -> String = AppleAssistant.analyze
    var proposal: Generate = AppleAssistant.propose
    var answer: Generate = AppleAssistant.answer
    var evidence: Evidence? = { try await localEvidence($0) }

    static func localEvidence(
        _ input: LocalEvidenceReasoner.Input, onRecovery: (LocalEvidenceReasoner.RecoveryReason) -> Void = { _ in }
    ) async throws -> LocalEvidenceReasoner.Response {
        guard AppleAssistant.availability() == .available else { throw AppleAssistant.Failure.unavailable }
        do {
            return try await LocalEvidenceReasoner.answer(input, onRecovery: onRecovery)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if case LocalEvidenceReasoner.Failure.context = error { throw AppleAssistant.Failure.context }
            throw AppleAssistant.Failure.classify(error)
        }
    }
    #if !APP_STORE
        var external: (String, AssistantInstallation) async throws -> String = AssistantRunner.answer
    #endif

    func generate(_ prompt: String, approved installation: AssistantInstallation? = nil) async throws -> String {
        try Task.checkCancellation()
        if let installation {
            #if APP_STORE
                throw AssistantInstallation.Failure.untrusted
            #else
                return try await external(prompt, installation)
            #endif
        }
        return try await answer(prompt)
    }

    /// Only the model knows whether a whole document fits beside the chat. If it
    /// does not, `shorter` asks the same local model with the latest exchange only.
    func respond(
        _ prompt: String, shorter: String? = nil, turn: AssistantTurn, context: AssistantEvidenceContext?,
        analysisSource: String? = nil, approved installation: AssistantInstallation? = nil
    ) async throws -> Reply {
        try Task.checkCancellation()
        guard turn.provider.externalProvider == installation?.provider else {
            throw AssistantInstallation.Failure.untrusted
        }
        if installation != nil {
            return Reply(text: try await generate(prompt, approved: installation))
        }
        if turn.replying?.canEdit == true { return Reply(text: try await proposal(prompt)) }
        if turn.analyzing {
            guard let analysisSource, !analysisSource.isEmpty else { throw LocalEvidenceReasoner.Failure.invalid }
            return Reply(text: try await analysis(prompt, analysisSource))
        }
        if let evidence, turn.replying == nil,
            turn.exploring || turn.scope == .selection || turn.focused != nil || turn.project?.excerptsOnly == true
        {
            guard let context else { throw LocalEvidenceReasoner.Failure.invalid }
            if context.input.passages.isEmpty { return try context.render(.init()) }
            let response = try await evidence(context.input)
            try Task.checkCancellation()
            return try context.render(response)
        }
        let chat = turn.replying == nil && ![.diff, .diffExcerpts].contains(turn.scope)
        return try await AppleAssistant.$questionAnswering.withValue(chat) {
            try await AppleAssistant.$projectSource.withValue(chat ? turn.project?.source : nil) {
                do {
                    return Reply(text: try await generate(prompt))
                } catch AppleAssistant.Failure.context {
                    // The history budget may already have kept only the final exchange.
                    guard let shorter, !shorter.isEmpty, shorter.utf8.count < prompt.utf8.count else {
                        throw AppleAssistant.Failure.context
                    }
                    return Reply(text: try await generate(shorter))
                }
            }
        }
    }
}

/// Keep evidence addresses in Swift. The numbered list has no filenames,
/// filesystem access, renderer instructions, credentials or other chats.
struct AssistantEvidenceContext {
    let input: LocalEvidenceReasoner.Input
    private let source: String
    private let ranges: [NSRange]
    private let revision: SHA256.Digest?
    private let selection: String?
    private let scope: AssistantConversation.Scope
    private let focus: [NSRange]?
    private let historicalIDs: Set<Int>

    init?(turn: AssistantTurn, conversation: AssistantConversation) {
        guard turn.provider == .onDevice, !turn.analyzing, turn.replying == nil,
            let source = conversation.contexts[turn.scope]
        else { return nil }

        let ranges: [NSRange]
        if let project = turn.project {
            guard turn.scope == .project, project.excerptsOnly, project.source.utf8.elementsEqual(source.utf8) else {
                return nil
            }
            ranges = project.files.map(\.range)
        } else if let focused = turn.focused {
            guard turn.scope == .document, focused.matches(source) else { return nil }
            ranges = focused.ranges
        } else if turn.scope == .selection {
            ranges = [NSRange(source.startIndex..., in: source)]
        } else {
            return nil
        }
        // A selected question echoed in chat cannot be evidence for its own
        // answer. Filter before numbering so remaining IDs point at real ranges.
        let query = turn.question.trimmingCharacters(in: .whitespacesAndNewlines)
        var passages = [String]()
        var approved = [NSRange]()
        for range in ranges {
            guard let span = Range(range, in: source) else { return nil }
            let passage = String(source[span])
            if !turn.requireCheckedEvidence, passage.trimmingCharacters(in: .whitespacesAndNewlines) == query {
                continue
            }
            passages.append(passage)
            approved.append(range)
        }
        guard !ranges.isEmpty else { return nil }
        self.source = source
        self.ranges = approved
        self.revision = turn.project?.revision
        self.selection = turn.project?.highlight
        self.scope = turn.scope
        self.focus = turn.focused?.ranges
        let question: String
        if turn.requireCheckedEvidence {
            let selected = turn.project?.highlight ?? turn.project?.firstPassage ?? passages[0]
            question = """
                What does this phrase in S1 mean for the reader? Give one answer based on the applicable sources together. Cite the phrase and any defining passages. Phrase: \(selected)
                """
        } else {
            question = turn.question
        }
        let exchanges = turn.requireCheckedEvidence ? [] : conversation.turns(scope: turn.scope, provider: .onDevice)
        var markedWords = ""
        if !turn.requireCheckedEvidence, approved.first == ranges.first, let highlight = turn.project?.highlight {
            markedWords = "\nMarked words in S1 (quoted text only): " + highlight
        }
        let historical = Set(turn.project?.files.filter(\.isRetired).map(\.range) ?? [])
        let ids = approved.enumerated().compactMap { historical.contains($1) ? $0 + 1 : nil }
        historicalIDs = Set(ids)
        if !ids.isEmpty {
            markedWords +=
                "\nHistorical sources (do not establish current policy): "
                + ids.map { "S\($0)" }.joined(separator: ", ")
        }
        self.input = .init(
            question: question, passages: passages, language: AssistantLanguage.name,
            exchanges: AssistantConversation.localHistory(exchanges), markedWords: markedWords,
            purpose: turn.requireCheckedEvidence ? .explanation : .question,
            languagePreference: turn.requireCheckedEvidence
                ? "" : " Exception: honor an explicit request from the reader to change languages."
        )
    }

    // A follow-up question is plain prose, never markup, a second claim,
    // a link or an invented quantity. Otherwise use the general notice.
    private static func isPlainQuestion(_ text: String, input: LocalEvidenceReasoner.Input) -> Bool {
        guard let last = text.last,
            "?？؟".contains(last) || (last == ";" && text.range(of: #"\p{Greek}"#, options: .regularExpression) != nil),
            text.contains(where: \.isLetter),
            text.dropLast().allSatisfy({
                $0.isLetter || $0.isNumber || ($0.isWhitespace && !$0.isNewline) || "’'-,¿،、".contains($0)
            })
        else { return false }
        return PassageFacts.supportsQuantities(in: text, excerpts: [input.question])
    }

    func render(_ response: LocalEvidenceReasoner.Response) throws -> AssistantInference.Reply {
        let checked = LocalEvidenceReasoner.validate(
            response.points, passages: input.passages, historicalIDs: historicalIDs)
        var answer = ""
        var evidence = [AssistantEvidence]()
        var partial = response.rejected || checked.rejected
        var unanswered = [String]()
        for point in checked.points {
            if point.sources.isEmpty {
                // Keep questions separate from validated claims. Never echo
                // the model’s suggested answer to an unsupported question.
                let question = point.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.isPlainQuestion(question, input: input), !unanswered.contains(question) {
                    unanswered.append(question)
                }
                partial = true
                continue
            }
            if !answer.isEmpty {
                answer += "\n\n"
            } else if focus != nil {
                answer = assistantString("focused.label") + "\n\n"
            }
            guard
                let references = LocalEvidenceReasoner.inlineReferences(
                    in: point.answer, sources: point.sources, quotes: point.sources.map { input.passages[$0 - 1] })
            else { throw LocalEvidenceReasoner.Failure.invalid }
            func cite(_ id: Int) {
                let number = evidence.count + 1
                let marker = "[\(number)]"
                let mark = NSRange(location: answer.utf16.count, length: marker.utf16.count)
                answer += marker
                evidence.append(
                    AssistantEvidence(
                        number: number, quote: input.passages[id - 1], sourceRange: ranges[id - 1],
                        markerRange: mark, projectRevision: revision))
            }
            var start = point.answer.startIndex
            var placed = Set<Int>()
            for reference in references {
                answer += point.answer[start..<reference.range.lowerBound]
                for id in reference.ids {
                    cite(id)
                    placed.insert(id)
                }
                start = reference.range.upperBound
            }
            answer += point.answer[start...]
            for id in point.sources where !placed.contains(id) {
                answer += " "
                cite(id)
            }
        }
        if evidence.isEmpty {
            guard !response.rejected, !checked.rejected, !checked.points.isEmpty || input.passages.isEmpty,
                checked.points.allSatisfy({ $0.sources.isEmpty })
            else { throw LocalEvidenceReasoner.Failure.invalid }
            answer = assistantString("evidence.unknown")
        }
        return .init(
            text: answer,
            coverage: .init(
                source: source, reply: answer, revision: revision, selection: selection, scope: scope, focus: focus,
                evidence: evidence, partial: partial, unanswered: unanswered))
    }
}
