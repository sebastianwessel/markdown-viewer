import Foundation
import FoundationModels

extension LocalEvidenceReasoner {
    static func recover(_ input: Input, request: Request) async throws -> Response {
        let task =
            input.explainsSelection
            ? "Return one explanation. Include the selection and every supporting source defining its meaning."
            : "Return one item per requested detail, in order."
        let prompt =
            request.prompt + "\n" + """
                \(task) Each item must have detail (a short description or question in \(input.language)), evidence (only the directly supporting source IDs for this subject, empty list if unknown), and answer (one self-contained sentence in \(input.language) including the action, subject and every required condition, empty string if unknown).
                Use YAML only. No Markdown fences or commentary. Use this structure:
                parts:
                  - detail: "..."
                    evidence: [S1]
                    answer: "..."
                """
        let model = SystemLanguageModel.default
        #if compiler(>=6.3)
            if #available(macOS 26.4, *) {
                let tokens = try await model.tokenCount(for: Prompt(prompt))
                let policy = try await model.tokenCount(for: Instructions(request.policy))
                guard tokens + policy < request.window else { throw Failure.context }
            }
        #endif
        try Task.checkCancellation()
        let session = LanguageModelSession(model: model, instructions: request.policy)
        let reply = try await session.respond(to: prompt, options: AppleAssistant.options)
        return try recover(reply.content, passages: input.passages, explainsSelection: input.explainsSelection)
    }

    /// Read only the fixed response template. Never interpret YAML directives,
    /// resolve aliases or extract a plausible fragment from a broken response.
    static func recover(_ raw: String, passages: [String], explainsSelection: Bool = false) throws -> Response {
        try Task.checkCancellation()
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = text.split(separator: "\n").filter { !$0.allSatisfy({ $0 == " " }) }[...]
        if lines.first == "```yaml" {
            lines.removeFirst()
            guard lines.popLast() == "```" else { throw Failure.invalid }
        }
        guard lines.popFirst() == "parts:", !lines.isEmpty else { throw Failure.invalid }

        func field(_ prefix: String) throws -> String {
            guard let line = lines.popFirst(), line.hasPrefix(prefix) else { throw Failure.invalid }
            let rest = line.dropFirst(prefix.count)
            guard rest.isEmpty || rest.first == " " else { throw Failure.invalid }
            return rest.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        }

        var points = [Point]()
        while !lines.isEmpty {
            try Task.checkCancellation()
            let detail = try scalar(field("  - detail:"))
            let evidence = try sourceIDs(field("    evidence:"), count: passages.count)
            let answer = try scalar(field("    answer:"))
            guard !detail.isEmpty, !detail.contains("["), !detail.contains("]"), evidence.isEmpty == answer.isEmpty,
                inlineReferences(in: answer, sources: evidence, quotes: evidence.map { passages[$0 - 1] }) != nil
            else { throw Failure.invalid }
            points.append(Point(detail: detail, sources: evidence, answer: answer))
        }
        guard !explainsSelection || points.count == 1 else { throw Failure.invalid }
        return validate(points, passages: passages)
    }

    private static func sourceIDs(_ field: String, count: Int) throws -> [Int] {
        guard field.first == "[", field.last == "]" else { throw Failure.invalid }
        let contents = field.dropFirst().dropLast()
        if contents.isEmpty { return [] }
        var seen = Set<Int>()
        return try contents.split(separator: ",", omittingEmptySubsequences: false).map { token in
            let label = token.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            guard label.first == "S", let id = Int(label.dropFirst()), id > 0, id <= count,
                label == "S\(id)", seen.insert(id).inserted
            else { throw Failure.invalid }
            return id
        }
    }

    private static func scalar(_ field: String) throws -> String {
        let value: String
        switch field.first {
        case "\"":
            guard let decoded = try? JSONDecoder().decode(String.self, from: Data(field.utf8)) else {
                throw Failure.invalid
            }
            value = decoded
        case "'":
            guard field.count >= 2, field.last == "'" else { throw Failure.invalid }
            let inner = field.dropFirst().dropLast()
            guard !inner.replacingOccurrences(of: "''", with: "").contains("'") else { throw Failure.invalid }
            value = inner.replacingOccurrences(of: "''", with: "'")
        case nil:
            return ""
        case let first?:
            guard !"-?:,[]{}#&*!|>%@`".contains(first), !field.contains(": "), !field.hasSuffix(":"),
                !field.contains(" #"), !field.hasPrefix("..."), field != "~", field.lowercased() != "null"
            else { throw Failure.invalid }
            value = field
        }
        guard isPlainField(value) else { throw Failure.invalid }
        return value.trimmingCharacters(in: .whitespaces)
    }
}
