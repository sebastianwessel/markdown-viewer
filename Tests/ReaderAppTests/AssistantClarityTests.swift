import XCTest

@testable import ReaderApp

final class AssistantClarityTests: XCTestCase {
    func testLinkedRunbookDoesNotCreateAnotherRollbackInstruction() {
        let link = "Follow the [rollback procedure](rollback.md) if the alarm fires during a hold."
        XCTAssertFalse(AssistantClarity.scan(link).issues.contains { $0.kind == .rollback })
        XCTAssertTrue(AssistantClarity.scan("Roll back if necessary.").issues.contains { $0.kind == .rollback })
    }

    private let instruction = "Set the request timeout to 30."

    @MainActor
    func testConflictNeedsTwoDistinctPassagesAndCannotChooseAReplacement() async {
        let source = "Retry range TBD\nThe guide allows three attempts.\nThe contract allows two attempts."
        let reply = """
            [conflict] Gaps [[cite:Retry range TBD]] => Five retries
            [contradiction] Same claim [[cite:Retry range TBD]] [[cite:range TBD]]
            [conflict] Limits differ [[cite:three attempts]] [[cite:two attempts]]
            """
        let result = await AssistantClarity.checkedAnalysis(reply, source: source, project: nil)
        XCTAssertTrue(result.hasPrefix("[question] Gaps"))
        XCTAssertTrue(result.contains("[question] Same claim"))
        XCTAssertTrue(result.contains("[conflict] Limits differ"))
        XCTAssertFalse(result.contains("=>"))
    }

    @MainActor
    func testAnalysisDoesNotTurnABareTimeoutIntoAConfirmedDuration() async {
        let export = "Set the export timeout to 10 seconds."
        let source = instruction + "\n" + export
        let correct = "[decision] Keep the export timeout at 10 seconds. [[cite:\(export)]]"
        let guessed =
            "[decision] Set the request timeout to 30 seconds during gateway preparation. [[cite:\(instruction)]]"
        let reply = await AssistantClarity.checkedAnalysis(guessed + "\n" + correct, source: source, project: nil)
        XCTAssertFalse(reply.contains("30 seconds"))
        XCTAssertTrue(reply.contains(localized("unit.detail", table: "AssistantClarity")))
        XCTAssertTrue(reply.contains(localized("unit.question", table: "AssistantClarity")))
        XCTAssertTrue(reply.contains(correct))
        XCTAssertEqual(AssistantEvidence.parse(reply, in: source).evidence.map(\.quote), [instruction, export])
        let suggestion = "[fact] Use this [[cite:\(instruction)]] => Set the request timeout to 30 ms."
        let checked = await AssistantClarity.checkedAnalysis(suggestion, source: source, project: nil)
        XCTAssertFalse(checked.contains("=>"))
        let defined = source + "\nThe request timeout is measured in seconds."
        let supported = await AssistantClarity.checkedAnalysis(guessed, source: defined, project: nil)
        XCTAssertEqual(supported, guessed)
        let bare = "[decision] Set the request timeout to 30 seconds."
        let uncited = await AssistantClarity.checkedAnalysis(bare, source: source, project: nil)
        XCTAssertFalse(uncited.contains("30 seconds"))
    }

    @MainActor
    func testFocusedUnitReplyRequiresOneVerifiableTimerInScope() async throws {
        let query = "Does the instruction specify a unit for the request timeout?"
        let source = instruction + "\nSet the export timeout to 10 seconds."
        let reply = await AssistantClarity.unitReply(to: query, source: source)
        let parsed = AssistantEvidence.parse(try XCTUnwrap(reply), in: source)
        XCTAssertEqual(parsed.evidence.map(\.quote), [instruction])
        XCTAssertTrue(parsed.answer.contains(localized("unit.question", table: "AssistantClarity")))
        let rule = "The request timeout is measured in seconds."
        let defined = source + "\n" + rule
        let supported = await AssistantClarity.unitReply(to: "Welche Einheit hat der Request-Timeout?", source: defined)
        XCTAssertEqual(
            AssistantEvidence.parse(try XCTUnwrap(supported), in: defined).evidence.map(\.quote),
            [
                instruction, rule,
            ])
        for (question, text) in [
            (query, source + "\n" + instruction), (query, source + "\n" + String(repeating: "x", count: 2100)),
            ("What unit is the timeout in?", source), ("What unit is the export timeout in?", source),
            ("What unit is the request timeout in for staging?", source), ("Compare timeout units.", source),
            ("What is the request timeout?", source), (query, "Set the request timeout to 30 seconds."),
        ] {
            let result = await AssistantClarity.unitReply(to: question, source: text)
            XCTAssertNil(result, question)
        }
    }

    func testMissingUnitIsNeverGuessedAndRepetitionGroupsWithoutChangingOffsets() throws {
        let source = "# Café 🦉\r\n\r\n  \(instruction)\r\n\(instruction)\r\n"
        let report = AssistantClarity.scan(source)
        XCTAssertFalse(report.partial)
        XCTAssertEqual(report.issues.count, 1)
        let issue = try XCTUnwrap(report.issues.first)
        XCTAssertEqual(issue.kind, .unit)
        XCTAssertEqual(issue.message, localized("unit.title", table: "AssistantClarity"))
        XCTAssertEqual(issue.question, localized("unit.question", table: "AssistantClarity"))
        XCTAssertNil(issue.replacement)
        let evidence = try XCTUnwrap(issue.evidence.first)
        XCTAssertEqual(evidence.quote, instruction)
        XCTAssertEqual(evidence.sourceRange, (source as NSString).range(of: instruction))
    }

    func testDefinitionsMustNameTheSameSettingAndAgreeOnUnits() throws {
        for definition in [
            "The request timeout is measured in seconds.",
            "Request timeout (seconds)",
            "```yaml\nrequest_timeout:\n  type: integer\n  unit: seconds\n```",
            "```json\n{\"request_timeout\": {\"unit\": \"seconds\"}}\n```",
        ] {
            let source = instruction + "\n" + definition
            let issue = try XCTUnwrap(AssistantClarity.scan(source).issues.first, definition)
            XCTAssertEqual(issue.replacement, "Set the request timeout to 30 seconds.", definition)
            XCTAssertEqual(issue.evidence.count, 2)
            for item in issue.evidence {
                XCTAssertEqual((source as NSString).substring(with: item.sourceRange), item.quote)
            }
        }
        let other = "The search timeout is measured in seconds."
        let same = "The request timeout is measured in seconds."
        let ambiguous = same + "\nThe request timeout is measured in milliseconds."
        for context in [other, ambiguous, "## Previous\n" + same, "## Version 1\n" + same] {
            let issues = AssistantClarity.scan(instruction + "\n" + context).issues
            XCTAssertFalse(issues.isEmpty)
            XCTAssertTrue(issues.allSatisfy { $0.replacement == nil })
        }
    }

    func testSentenceAnchorsRetainOnlyTheInstructionAndUnrelatedSchemaUnitsCannotAuthorizeEdits() throws {
        let line = "Check the account 📋. Set the request timeout to 1. Save the settings."
        let proof = "The request timeout is in seconds."
        let report = AssistantClarity.scan(line + "\n" + proof)
        let issue = try XCTUnwrap(report.issues.first)
        XCTAssertEqual(issue.evidence.first?.quote, "Set the request timeout to 1.")
        XCTAssertEqual(issue.replacement, "Set the request timeout to 1 second.")
        XCTAssertEqual(issue.evidence.last?.quote, proof)
        let different = instruction + "\n```yaml\nrequest_timeout:\n  type: integer\nbuffer:\n  unit: seconds\n```"
        XCTAssertNil(AssistantClarity.scan(different).issues.first?.replacement)
        XCTAssertTrue(AssistantClarity.scan("Export timeout: 1 s. Import timeout: 2 s.").issues.isEmpty)
    }

    func testEquivalentValuesAreComparedOnlyWithinTheSameAudienceVersionAndEnvironment() {
        for source in [
            "Request timeout: 1 second.\nRequest timeout: 1000 ms.",
            "Request timeout: 0.5 min.\nRequest timeout: 30 seconds.",
            "Request timeout: 30 s.\nRequest timeout: 30,000 milliseconds.",
            "## Staging\nTimeout: 45 s\n## Production\nTimeout: 30 s",
            "## Guests\nTimeout: 45 s\n## Operators\nTimeout: 30 s",
            "## Version 1\nTimeout: 45 s\n## Version 2\nTimeout: 30 s",
            "## Example\nTimeout: 45 s\n## Live\nTimeout: 30 s",
            "## Historical details\nTimeout: 45 s\n## Live\nTimeout: 30 s",
            "The upload timeout is 10 seconds.\nThe export timeout is 20 seconds.",
            "Set the request timeout to 30 milliseconds.\n```yaml\nrequest_timeout_ms: 30\n```",
            "| Setting | Value (ms) |\n|---|---|\n| Timeout | 10 |",
            "| Stage | Request timeout (ms) |\n|---|---|\n| Production | 30 |\n| Staging | 50 |",
        ] {
            let result = AssistantClarity.scan(source)
            XCTAssertTrue(result.issues.isEmpty, "\(source) → \(result.issues)")
        }
    }

    func testConflictsConnectProseWithConfigTableAndDiagramWithoutChoosingAuthority() throws {
        for context in [
            "```yaml\nrequest_timeout_ms: 300\n```",
            "| Setting | Value |\n|---|---|\n| Request timeout | 300 ms |",
            "| Request timeout (ms) | Audience |\n|---|---|\n| 300 | Everyone |",
            "```mermaid\nflowchart LR\nA[Request timeout: 300 ms] --> B[Stop]\n```",
        ] {
            let source = "Set the request timeout to 30 seconds.\n\n" + context
            let report = AssistantClarity.scan(source)
            let issue = try XCTUnwrap(report.issues.first, context)
            XCTAssertEqual(issue.kind, .conflict, context)
            XCTAssertNil(issue.replacement)
            XCTAssertEqual(issue.evidence.count, 2)
            for item in issue.evidence {
                XCTAssertEqual((source as NSString).substring(with: item.sourceRange), item.quote)
            }
        }
    }

    func testGermanProposalsAndNoEditsInsideCodeOrAmbiguousRanges() throws {
        let instruction = "Setze das Timeout auf 30."
        let source = "Das Timeout ist in Sekunden angegeben.\n" + instruction
        XCTAssertEqual(AssistantClarity.scan(source).issues.first?.replacement, "Setze das Timeout auf 30 Sekunden.")
        let controls =
            "The request timeout is measured in seconds.\n```bash\nREQUEST_TIMEOUT=30\n```\nSet the request timeout to 30–60."
        XCTAssertTrue(AssistantClarity.scan(controls).issues.allSatisfy { $0.replacement == nil })
    }

    func testBoundedChecksAndNoSyntheticContentOutsideApprovedProject() throws {
        let huge = String(repeating: "Request timeout: 30 s\n", count: 100_000)
        XCTAssertTrue(AssistantClarity.scan(huge).partial)
        let invalid = String(repeating: "A", count: 5000) + "\n" + instruction
        let result = AssistantClarity.scan(invalid)
        XCTAssertTrue(result.partial)
        XCTAssertEqual(result.issues.first?.evidence.first?.quote, instruction)
        let source = (1...150).map { "Notify team \($0) if necessary." }.joined(separator: "\n")
        let capped = AssistantClarity.scan(source)
        XCTAssertTrue(capped.partial)
        XCTAssertEqual(capped.issues.count, 128)
    }
}
