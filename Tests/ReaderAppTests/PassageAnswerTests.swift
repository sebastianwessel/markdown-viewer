import XCTest

@testable import ReaderApp

final class PassageAnswerTests: XCTestCase {
    private func excerpts() throws -> AssistantProject {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Orders.md")
        let rule = "受付は **月曜日**。"
        let lines = ["📦 When is pickup?", rule, "Collect in 15 days.", rule]
        let bytes = Data(lines.joined(separator: "\r\n").utf8)
        try bytes.write(to: url)
        var location = 0
        return try XCTUnwrap(
            AssistantProject(
                passages: lines.map { line in
                    let length = line.utf16.count
                    defer { location += length + 2 }
                    return AssistantPassage(url: url, bytes: bytes, range: NSRange(location: location, length: length))
                }))
    }

    func testRepeatedTextUsesSpecifiedOccurrenceAndRenumbersInUTF16() throws {
        let project = try excerpts()
        let lines = (1...11).map { String(repeating: "📦", count: $0) + " Monday. [[cite:@4]][[cite:@4]]" }
        let answer = try XCTUnwrap(PassageAnswer((lines + lines).joined(separator: "\n"), project: project))
        XCTAssertEqual(answer.evidence.count, lines.count)
        XCTAssertFalse(answer.partial)
        for (index, item) in answer.evidence.enumerated() {
            XCTAssertEqual(item.quote, "受付は **月曜日**。")
            XCTAssertEqual(item.sourceRange, project.files[3].range)
            XCTAssertEqual(item.projectRevision, project.revision)
            XCTAssertEqual((answer.text as NSString).substring(with: item.markerRange), "[\(index + 1)]")
        }
    }

    func testOnlyStandaloneAbstentionIsRecognized() throws {
        let project = try excerpts()
        let marker = PassageAnswer.abstention
        XCTAssertTrue(PassageAnswer.instructions.contains(marker))
        XCTAssertTrue(PassageAnswer.isAbstention(" \n\t" + marker + "\r\n"))
        XCTAssertNil(PassageAnswer(marker, project: project))
        for reply in [
            "", "I don't know.", marker + " Claims.", "Claims.\n" + marker, marker + "\n" + marker,
            marker + " [[cite:@2]]", "`" + marker + "`", "Wait 100 days. [[cite:@3]]\n" + marker,
        ] {
            XCTAssertFalse(PassageAnswer.isAbstention(reply), reply)
            XCTAssertNil(PassageAnswer(reply, project: project), reply)
        }
    }

    func testExplicitGapRetainsOnlyIndependentCitedPoints() throws {
        let project = try excerpts()
        let marker = PassageAnswer.abstention
        let reply = """
            Collect in 15 days. The fee is unspecified. [[cite:@3]]
            \(marker)
            Wait 40 days. [[cite:@3]]
            Monday. [[cite:@2]]
            """
        XCTAssertFalse(PassageAnswer.isAbstention(reply))
        let answer = try XCTUnwrap(PassageAnswer(reply, project: project))
        XCTAssertTrue(answer.partial)
        XCTAssertEqual(answer.text, "Collect in 15 days. The fee is unspecified. [1]\nMonday. [2]")
        XCTAssertEqual(answer.evidence.map(\.sourceRange), [project.files[2].range, project.files[1].range])
        for reference in answer.evidence {
            XCTAssertEqual((answer.text as NSString).substring(with: reference.markerRange), "[\(reference.number)]")
        }
    }

    func testInvalidPointsCannotBorrowEvidenceOrInjectReferences() throws {
        let project = try excerpts()
        for line in [
            "Wait 50 days. [[cite:@3]]", "No reference.", "Today [1] [[cite:@2]]",
            "Late. [[cite:@3]] [[cite:@0]]", "Mixed. [[cite:@4]] [[cite:@5]]",
            "Example \u{60}[[cite:@1]]\u{60}", "Mixed [[cite:@2]] extra instructions.",
            "Invalid. [[cite:@9999999999999999999999999]]", "Only markers [[cite:@2|Monday]]",
        ] {
            XCTAssertNil(PassageAnswer(line, project: project), line)
            let valid = "Wait 15 days. [[cite:@3]]"
            let answer = try XCTUnwrap(PassageAnswer(line + "\n" + valid, project: project))
            XCTAssertTrue(answer.partial)
            XCTAssertEqual(answer.text, "Wait 15 days. [1]")
        }
        try Data("Changed.".utf8).write(to: project.files[0].url)
        XCTAssertNil(PassageAnswer("Monday. [[cite:@4]]", project: project))
    }

    func testQuestionIsNotEvidenceAndOtherSourcesKeepTheirIDs() throws {
        let project = try excerpts()
        var chat = AssistantConversation(markdown: nil, diff: nil, selection: nil)
        chat.setContext(project.source, for: .project)
        func ask(_ answer: String) -> AssistantConversation.Turn? {
            chat.append(
                question: "  📦 When is pickup? ", answer: answer, scope: .project,
                provider: .external(.codex), project: project, exploring: true)
        }
        XCTAssertNil(ask("Today. [[cite:@1]] [[cite:@2]]"))
        XCTAssertNil(ask("Today. [[cite:@1|When is pickup?]]"))
        XCTAssertEqual(ask("Monday. [[cite:@2]]")?.evidence.first?.sourceRange, project.files[1].range)
    }

    func testRepeatedReferencesCannotExpandBeyondTheTranscriptBudget() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        let text = String(repeating: "A", count: AssistantProject.maxBytes / 2)
        let bytes = Data(text.utf8)
        try bytes.write(to: url)
        let item = AssistantPassage(url: url, bytes: bytes, range: NSRange(text.startIndex..., in: text))
        let project = try XCTUnwrap(AssistantProject(passages: [item]))
        let lines = (0...AssistantConversation.transcriptBytes / bytes.count).map {
            String(repeating: "A", count: $0 + 1) + " [[cite:@1]]"
        }
        XCTAssertNil(PassageAnswer(lines.joined(separator: "\n"), project: project))
    }

    func testAbstentionIsLocalAndScopedToTheCurrentExploreSnapshot() throws {
        let project = try excerpts()
        let model = AssistantModel.external(.codex)
        var chat = AssistantConversation(markdown: nil, diff: nil, selection: nil)
        chat.setContext(project.source, for: .project)
        func ask(_ answer: String, explain: Bool = false) -> AssistantConversation.Turn? {
            chat.append(
                question: "Who collects the order?", answer: answer, scope: .project, provider: model,
                project: project, exploring: true, requireCheckedEvidence: explain)
        }
        let marker = PassageAnswer.abstention
        XCTAssertNil(ask("Anyone. " + marker))
        XCTAssertNil(ask("Anyone."))
        XCTAssertNil(ask(marker + " Collect in 15 days. [[cite:@3|Collect in 15 days.]]"))
        for explain in [true, false] {
            let turn = try XCTUnwrap(ask(marker, explain: explain))
            XCTAssertEqual(turn.answer, assistantString("evidence.unknown"))
            XCTAssertTrue(turn.evidence.isEmpty)
            XCTAssertNil(turn.passageCoverage)
        }
        XCTAssertEqual(ask("Collect in 15 days. [[cite:@3]]")?.evidence.first?.quote, "Collect in 15 days.")
        try Data("Replaced".utf8).write(to: project.files[0].url)
        XCTAssertNil(ask(marker))
    }

    func testLocalExplanationCanAnswerASelectedQuestionWithOnlyItsSupportingSource() throws {
        let project = try excerpts()
        var chat = AssistantConversation(markdown: nil, diff: nil, selection: nil)
        chat.setContext(project.source, for: .project)
        let turn = AssistantTurn(
            question: "Explain", provider: .onDevice, scope: .project, project: project, replying: nil,
            analyzing: false, focused: nil, exploring: true, requireCheckedEvidence: true)
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: chat))
        func record(source: Int) throws -> AssistantTurn.Result? {
            let response = try context.render(
                .init(points: [.init(detail: "When is pickup?", sources: [source], answer: "Pickup is Monday.")]))
            return try turn.record(response.text, in: &chat, coverage: response.coverage)
        }
        XCTAssertNil(try record(source: 1))
        XCTAssertNotNil(try record(source: 2))
        XCTAssertEqual(chat.turns(scope: .project, provider: .onDevice).last?.evidence.map(\.quote), ["受付は **月曜日**。"])
    }

    func testExplanationRequiresCheckedSourceAndKeepsPartialNotice() throws {
        let project = try excerpts()
        var chat = AssistantConversation(markdown: nil, diff: nil, selection: nil)
        chat.setContext(project.source, for: .project)
        let model = AssistantModel.external(.codex)
        let prompt = chat.prompt("Explain", scope: .project, provider: model, exploring: true)
        XCTAssertTrue(prompt.hasSuffix(PassageAnswer.languageInstruction(explainPassages: false)))
        XCTAssertTrue(prompt.contains(PassageAnswer.instructions))
        let preview = chat.prompt("Explain", scope: .project, provider: model, contentOnly: true, exploring: true)
        XCTAssertTrue(preview.hasSuffix(project.source))
        XCTAssertFalse(preview.contains(PassageAnswer.instructions))
        func explain(_ reply: String) -> AssistantConversation.Turn? {
            chat.append(
                question: "Explain", answer: reply, scope: .project, provider: model,
                project: project, exploring: true, requireCheckedEvidence: true)
        }
        XCTAssertNil(explain("Pickup. [[cite:@1]]"))
        let turn = try XCTUnwrap(explain("Monday. [[cite:@2]]\nUnknown. [[cite:@7]]"))
        XCTAssertEqual(turn.answer, "Monday. [1]\n\n" + assistantString("evidence.partial"))
    }
}
