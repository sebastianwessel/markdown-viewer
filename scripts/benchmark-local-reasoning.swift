import Foundation
import FoundationModels

// The standalone harness provides the app's localizations for unit validation.
// It does not import the reader or access a user's files, credentials or tools.
struct StudyLanguages {
    let localizations = ["en", "de", "fr", "it", "es", "el", "ar", "ja", "zh-Hans"]
}
let appStringsBundle = StudyLanguages()

// Keep the alternative planning pass out of the shipped application.
extension LocalEvidenceReasoner {
    @Generable
    struct Questions {
        @Guide(
            description:
                "The questions the reader actually asked. One short question per requested detail, naming the exact subject. Do not invent extra questions.",
            .maximumCount(6))
        var questions: [String]
    }

    static func plan(_ input: Input) async throws -> [String] {
        try Task.checkCancellation()
        let planner = LanguageModelSession(
            model: SystemLanguageModel.default,
            instructions:
                "Restate the user's question in \(input.language). Split compound requests into individual questions. Preserve the audience, object, version and all conditions. Never answer, infer facts or add a new request."
        )
        let parts = try await planner.respond(to: input.question, generating: Questions.self, options: options).content
            .questions
        try Task.checkCancellation()
        return parts
    }
}

@main
struct ReasoningStudy {
    struct Input: Codable {
        let id: String
        let question: String
        let sources: [String]
        let language: String
    }

    struct Output: Codable {
        let id: String
        let method: String
        var questions: [String] = []
        var response: LocalEvidenceReasoner.Response?
        var error: String?
        var seconds: Double = 0
    }

    // Export only the shuffled sources. Expected evidence, grading rules and
    // which columns are distractors never enter the prompt or the export.
    static func inputs() throws -> [Input] {
        let fixtures = URL(fileURLWithPath: "Tests/KnowledgeEvaluation", isDirectory: true)
        func table(_ name: String) throws -> [[String]] {
            let file = fixtures.appendingPathComponent(name + ".tsv")
            return try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline).dropFirst()
                .map { $0.components(separatedBy: "\t") }
        }
        let invalid = CocoaError(.fileReadCorruptFile)
        var records = [String: [String]]()
        for collection in ["briefings", "dispatches", "horizons"] {
            for row in try table(collection) {
                guard row.count == 6, records.updateValue(row, forKey: row[1]) == nil else { throw invalid }
            }
        }
        let result = try table("reasoning-order").map { order -> Input in
            guard order.count == 2, let row = records.removeValue(forKey: order[0]) else { throw invalid }
            let columns = order[1].components(separatedBy: ",").compactMap(Int.init)
            let available = (1...3).filter { row[$0 + 2] != "-" }
            guard columns.sorted() == available, !columns.isEmpty else { throw invalid }
            return Input(id: row[1], question: row[2], sources: columns.map { row[$0 + 2] }, language: "English")
        }
        guard records.isEmpty else { throw invalid }
        return result
    }

    static func main() async throws {
        let inputs = try inputs()
        let bytes = try JSONEncoder().encode(inputs)
        if CommandLine.arguments.last == "--export" {
            FileHandle.standardOutput.write(bytes)
            return
        }
        print("Questions", inputs.count)
        let model = SystemLanguageModel.default
        guard model.availability == .available else {
            print("Enable Apple Intelligence and wait until the model is ready.")
            exit(1)
        }
        print("On-device model", model.variant.displayName, "· context tokens", model.contextSize)
        if CommandLine.arguments.last == "--check" { return }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try bytes.write(to: folder.appendingPathComponent("input.json"), options: .withoutOverwriting)
        for (i, row) in inputs.enumerated() {
            guard !row.id.isEmpty, row.id.allSatisfy({ $0.isLetter || $0.isNumber }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            print("Question", i + 1, "of", inputs.count, row.id)
            fflush(nil)
            let input = LocalEvidenceReasoner.Input(
                question: row.question, passages: row.sources, language: row.language)
            for method in (i.isMultiple(of: 2) ? ["direct", "plan"] : ["plan", "direct"]) {
                var out = Output(id: row.id, method: method)
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    if method == "plan" { out.questions = try await LocalEvidenceReasoner.plan(input) }
                    out.response = try await LocalEvidenceReasoner.answer(input, questions: out.questions)
                } catch {
                    try Task.checkCancellation()
                    out.error = String(describing: type(of: error))
                }
                out.seconds = ProcessInfo.processInfo.systemUptime - start
                try JSONEncoder().encode(out).write(
                    to: folder.appendingPathComponent(row.id + "-" + method + ".json"),
                    options: .withoutOverwriting)
            }
        }
    }
}
