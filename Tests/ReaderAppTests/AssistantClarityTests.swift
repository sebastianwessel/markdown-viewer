import XCTest

@testable import ReaderApp

final class AssistantClarityTests: XCTestCase {
    func testLinkedRunbookDoesNotCreateAnotherRollbackInstruction() {
        let link = "Follow the [rollback procedure](rollback.md) if the alarm fires during a hold."
        XCTAssertFalse(AssistantClarity.scan(link).issues.contains { $0.kind == .rollback })
        XCTAssertTrue(AssistantClarity.scan("Roll back if necessary.").issues.contains { $0.kind == .rollback })
    }

    private let instruction = "Set the request timeout to 30."

    func testConflictNeedsTwoDistinctPassagesAndCannotChooseAReplacement() {
        let source = "Retry range TBD\nThe guide allows three attempts.\nThe contract allows two attempts."
        let answer = """
            [conflict] Gaps [[cite:Retry range TBD]] => Five retries
            [conflict] Same claim [[cite:Retry range TBD]] [[cite:range TBD]]
            [conflict] Limits differ [[cite:three attempts]] [[cite:two attempts]]
            """
        let parsed = AssistantEvidence.parse(answer, in: source)
        let result = AssistantFindings.analysis(
            .init(question: "Review", answer: parsed.answer, evidence: parsed.evidence), source: source)
        XCTAssertEqual(result.items.map(\.kind), [.question, .question, .conflict])
        XCTAssertTrue(result.items.allSatisfy { $0.replacement == nil })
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

    func testLateDefinitionAndConflictBothParticipateInReview() {
        let padding = String(repeating: "A row of background information.\n", count: 9_000)
        let values = String(repeating: "Export timeout: 1 second.\n", count: 600)
        let proof = "The request timeout is measured in seconds."
        let source = instruction + "\n" + padding + values + proof + "\nExport timeout: 5 seconds."
        let result = AssistantClarity.scan(source)
        XCTAssertFalse(result.partial)
        XCTAssertEqual(result.issues.map(\.kind), [.conflict, .unit])
        XCTAssertEqual(result.issues.last?.replacement, "Set the request timeout to 30 seconds.")
        XCTAssertEqual(result.issues.last?.evidence.last?.sourceRange, (source as NSString).range(of: proof))
    }

    func testLongLinesAndEveryDistinctFindingKeepTheirSourceOffsets() throws {
        let notices = (1...600).map { "Notify team \($0) if necessary." }
        let long = String(repeating: "Équipe ", count: 500) + "if necessary."
        let source = ([long] + notices + [notices[0]]).joined(separator: "\r\n")
        let result = AssistantClarity.scan(source)
        XCTAssertFalse(result.partial)
        XCTAssertEqual(result.issues.compactMap { $0.evidence.first?.quote }, [long] + notices)
        let last = try XCTUnwrap(notices.last)
        XCTAssertEqual(result.issues.last?.evidence.first?.sourceRange, (source as NSString).range(of: last))
    }

    func testLongSettingNamesAndExactNumbersDoNotCollapseToTheirPrefixes() {
        let key = String(repeating: "service_", count: 10) + "timeout_ms"
        let source = """
            ```yaml
            \(key): 12345678901
            \(key): 12345678902
            retry_delay_ms: 0.0000001
            retry_delay_ms: 0.0000002
            ```
            """
        XCTAssertEqual(AssistantClarity.scan(source).issues.map(\.kind), [.conflict, .conflict])
    }

    func testDenseConfigurationChecksLateFieldsWithoutBorrowingOtherUnits() {
        let fields = (1...300).map { "worker_\($0)_timeout_ms: 50" }.joined(separator: ", ")
        let source = """
            \(instruction)
            ```json
            {\(fields), "request_timeout": 30, "export_timeout": {"unit": "seconds"}}
            worker_300_timeout_ms: 75
            ```
            """
        let result = AssistantClarity.scan(source)
        XCTAssertFalse(result.partial)
        XCTAssertTrue(result.issues.contains { $0.kind == .conflict })
        XCTAssertTrue(result.issues.contains { $0.kind == .unit && $0.evidence.first?.quote == instruction })
        XCTAssertTrue(result.issues.allSatisfy { $0.replacement == nil })
    }
}
