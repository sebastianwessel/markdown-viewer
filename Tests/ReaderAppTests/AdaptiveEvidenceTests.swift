import FoundationModels
import XCTest

@testable import ReaderApp

final class AdaptiveEvidenceTests: XCTestCase {
    typealias Reasoner = LocalEvidenceReasoner
    typealias Reason = Reasoner.RecoveryReason

    func testOnlyClassifiedQuestionsRequireAnExplicitFinding() throws {
        let compact = Reasoner.QuestionFormat.compact
        let classified = Reasoner.QuestionFormat.classified
        let part = try GeneratedContent(json: #"{"detail":"When?","answer":"Monday.","evidence":["S1"]}"#)
        XCTAssertEqual(try compact.finding(in: part), .supported)
        XCTAssertThrowsError(try classified.finding(in: part))
        for finding in Reasoner.Finding.allCases where finding != .partial {
            let item = try GeneratedContent(json: "{\"finding\":\"\(finding.rawValue)\"}")
            XCTAssertEqual(try classified.finding(in: item), finding)
        }
        let invalid = try GeneratedContent(json: #"{"finding":"partial"}"#)
        XCTAssertThrowsError(try classified.finding(in: invalid))
        for format in [compact, classified] {
            let source = DynamicGenerationSchema(name: "Source", anyOf: ["S1", "S2"])
            XCTAssertNoThrow(try format.schema(count: 2, language: "English", source: source))
        }
    }

    func testIndependentFindingsPreserveEvidenceWithoutBorrowingACondition() async throws {
        let sources = ["Adults pay 7.", "Children pay 4."]
        let adult = Reasoner.Point(detail: "Adults?", sources: [1], answer: "Adults pay 7.")
        let student = Reasoner.Point(detail: "Students?", sources: [2], answer: "Students pay 4.")
        let comparison = Reasoner.Point(detail: "Same price?", sources: [1], answer: "Both pay 7.")
        let checked = try await Reasoner.review(
            [(adult, .supported), (student, .unknown), (comparison, .agreement)], passages: sources
        ) { _ in
            XCTFail("An evidence gap is not a formatting error")
            return ""
        }
        XCTAssertEqual(checked.points.map(\.answer), ["Adults pay 7.", "", ""])
        XCTAssertEqual(checked.points.map(\.sources), [[1], [], []])
    }

    func testOnlyMissingAttributionIsRepairedAndVerifiedSiblingsSurvive() async throws {
        let sources = ["Public event at 11.", "Private event at 17.", "The lobby is open."]
        let hours = Reasoner.Point(detail: "Hours?", sources: [1, 2], answer: "Public at 11 and private at 17.")
        let lobby = Reasoner.Point(detail: "Lobby?", sources: [3], answer: "The lobby is open.")
        let replies = [
            "Public at 11 [S1] and private at 17 [S2].",
            "Public at 11 [S2] and private at 17 [S1].",
            "Public at 11 [S1] and private at 17 [S3].",
            "Private at 11 [S1] and public at 17 [S2].",
        ]
        for reply in replies {
            var repairs = [Reasoner.Point]()
            let result = try await Reasoner.review(
                [(lobby, .supported), (hours, .differentCases)], passages: sources
            ) { point in
                repairs.append(point)
                return reply
            }
            XCTAssertEqual(repairs, [hours])
            XCTAssertEqual(result.rejected, reply != replies.first)
            XCTAssertEqual(
                result.points.map(\.answer), reply == replies.first ? [lobby.answer, reply] : [lobby.answer])
        }
    }

    func testNoRepairForFabricatedValuesAndAtMostOneAttemptForMissingLabels() async throws {
        let sources = ["Before 8.", "After 10."]
        let bad = Reasoner.Point(detail: "Times?", sources: [1, 2], answer: "Before 8 and after 11.")
        let missing = Reasoner.Point(detail: "Times?", sources: [1, 2], answer: "Before 8 and after 10.")
        var repairs = [Reasoner.Point]()
        let result = try await Reasoner.review(
            [(bad, .supported), (missing, .supported), (missing, .supported)], passages: sources
        ) { point in
            repairs.append(point)
            throw Reasoner.Failure.invalid
        }
        XCTAssertEqual(repairs, [missing])
        XCTAssertTrue(result.rejected)
        XCTAssertTrue(result.points.isEmpty)
    }

    func testRepeatedSentenceAndRenamedPartsFailDuringStreaming() throws {
        for loop in ["Use the exit. Use the exit.", "出口を使う。出口を使う。", "Frage? Frage? "] {
            XCTAssertTrue(Reasoner.repeatsSentence(loop))
        }
        for valid in ["Exit. Another exit.", "Wait 1.5 hours. Proceed.", "Why? Why now?", "Go. Go!"] {
            XCTAssertFalse(Reasoner.repeatsSentence(valid))
        }
        var stream = Reasoner.StreamCheck()
        let part = #"{"detail":"Route","evidence":["S1"],"answer":"Go."}"#
        let renamed = part.replacingOccurrences(of: "Route", with: "Path")
        let response = try GeneratedContent(json: "{\"parts\":[\(part),\(renamed)]}")
        XCTAssertThrowsError(try stream.inspect(response, sourceCount: 1))
    }

    func testStreamRejectsRepeatedPartsRegardlessOfKeyOrderAndAllowsDistinctGaps() throws {
        var stream = Reasoner.StreamCheck()
        let first = #"{"detail":"Interval","answer":"A day","evidence":["S2","S1"]}"#
        let other = #"{"detail":"Who?","answer":"","evidence":[]}"#
        let gap = #"{"detail":"Where?","answer":"","evidence":[]}"#
        let repeated = #"{"answer":"A day","evidence":["S1","S2"],"detail":"Interval"}"#
        func snapshot(_ parts: String) throws -> GeneratedContent {
            try GeneratedContent(json: "{\"parts\":[" + parts + "]}")
        }
        try stream.inspect(snapshot(first), sourceCount: 2)
        try stream.inspect(snapshot(first), sourceCount: 2)
        let valid = [first, other, gap].joined(separator: ",")
        try stream.inspect(snapshot(valid), sourceCount: 2)
        let cycle = try snapshot(valid + "," + repeated)
        XCTAssertThrowsError(try stream.inspect(cycle, sourceCount: 2))
    }

    func testStreamCanRejectNestedOutputBeforeThePartCompletes() throws {
        for field in ["answer", "detail"] {
            var stream = Reasoner.StreamCheck()
            let open = "{\"parts\":[{\"" + field + "\":\""
            let fragment = try GeneratedContent(json: open + "plain words")
            try stream.inspect(fragment, sourceCount: 1)
            let malformed = try GeneratedContent(json: open + "a nested ```json")
            XCTAssertFalse(malformed.isComplete)
            XCTAssertThrowsError(try stream.inspect(malformed, sourceCount: 1))
        }
    }

    func testStreamRejectsRepeatedEvidenceAndNestedOutputBeforeTheAnswerCompletes() throws {
        for field in ["answer", "missing"] {
            let open = "{\"" + field + "\":\""
            let fragment = try GeneratedContent(json: open + "plain words")
            try Reasoner.inspect(fragment)
            let malformed = try GeneratedContent(json: open + "a nested ```json")
            XCTAssertFalse(malformed.isComplete)
            XCTAssertThrowsError(try Reasoner.inspect(malformed))
        }
        let distinct = try GeneratedContent(json: #"{"evidence":["S1","S10"]}"#)
        try Reasoner.inspect(distinct)
        let duplicate = try GeneratedContent(json: #"{"evidence":["S1","S1"]}"#)
        XCTAssertThrowsError(try Reasoner.inspect(duplicate))
    }

    private func review(_ json: String, _ sources: [String]) throws -> Reasoner.Response {
        try Reasoner.decision(GeneratedContent(json: json), passages: sources)
    }

    func testAgreementRequiresIndependentEvidenceForTheSameQuantity() throws {
        let reply =
            #"{"evidence":["S1","S2"],"finding":"agreement","answer":"Both allow 18 days [S1,S2].","missing":""}"#
        let first = "Policy allows 18 days."
        for other in ["The limit is 10 days.", "The limit is 12 days."] {
            let review = try review(reply, [first, other])
            XCTAssertEqual(review.points.map(\.sources), [[]])
        }
        let vague = reply.replacingOccurrences(of: "18 days", with: "the same duration")
        XCTAssertEqual(try review(vague, [first, "Only 9 days allowed."]).points.map(\.answer), [""])
        let checked = try review(reply, [first, first])
        XCTAssertEqual(checked.points.map(\.sources), [[1, 2]])
    }

    func testComparisonCannotInventTheOtherSourceOrSwapValues() throws {
        let passages = ["Rosa requires 5 chairs.", "Lea requires 6 chairs."]
        let insufficient = #"{"evidence":["S1"],"finding":"agreement","answer":"Both require 5.","missing":""}"#
        XCTAssertEqual(try review(insufficient, passages).points.map(\.answer), [""])
        let conflict =
            #"{"evidence":["S1","S2"],"finding":"conflict","answer":"Rosa says 5 [S1] but Lea says 6 [S2].","missing":""}"#
        XCTAssertEqual(try review(conflict, passages).points.map(\.sources), [[1, 2]])
        XCTAssertTrue(try review(conflict, passages.reversed()).rejected)
        let pooled = conflict.replacingOccurrences(of: " [S1]", with: "").replacingOccurrences(
            of: "[S2]", with: "[S1,S2]")
        XCTAssertTrue(try review(pooled, passages.reversed()).points.isEmpty)
        let adjacent = pooled.replacingOccurrences(of: "[S1,S2]", with: "[S1] [S2]")
        XCTAssertTrue(try review(adjacent, passages.reversed()).rejected)
        for kind in ["partial", "supported"] {
            let singleReference = conflict.replacingOccurrences(of: "conflict", with: kind)
                .replacingOccurrences(of: " [S2]", with: "")
            XCTAssertTrue(try review(singleReference, passages.reversed()).rejected)
        }
        let dated = passages.map { "In 2040 " + $0 }
        XCTAssertTrue(try review(adjacent, dated.reversed()).rejected)
        XCTAssertEqual(try review(conflict, dated).points.map(\.sources), [[1, 2]])
    }

    func testComplementaryMeasurementsCanBeCitedWithinOneSentence() throws {
        let sources = ["Minimum age 18.", "Admission €5."]
        let answer = "From age 18 [S1] a visit costs €5 [S2]."
        let point = Reasoner.Point(detail: "Admission", sources: [1, 2], answer: answer)
        XCTAssertEqual(Reasoner.validate([point], passages: sources).points, [point])
        XCTAssertTrue(Reasoner.validate([point], passages: sources.reversed()).rejected)
    }

    func testMissingDetailsStaySeparateFromTheSupportedAnswer() throws {
        let partial =
            #"{"evidence":["S1"],"finding":"partial","answer":"Collect it on Tuesday.","missing":"At what time?"}"#
        let result = try review(partial, ["Collection is Tuesday."])
        XCTAssertEqual(result.points.map(\.sources), [[1], []])
        XCTAssertEqual(result.points.last?.detail, "At what time?")
        let absent = partial.replacingOccurrences(of: "partial", with: "unknown")
        XCTAssertEqual(try review(absent, ["Unrelated"]).points.map(\.answer), [""])
    }

    func testOnlyBrokenStructureOrGenerationOverflowCanRecover() {
        typealias Error = LanguageModelSession.GenerationError
        let context = Error.Context(debugDescription: "private")
        XCTAssertEqual(Reason(Error.decodingFailure(context)), .malformed)
        XCTAssertEqual(Reason(Error.exceededContextWindowSize(context)), .context)
        XCTAssertNil(Reason(Error.guardrailViolation(context)))
        XCTAssertNil(Reason(Error.assetsUnavailable(context)))
        XCTAssertNil(Reason(Error.rateLimited(context)))
        XCTAssertNil(Reason(Error.unsupportedLanguageOrLocale(context)))
        XCTAssertNil(Reason(Reasoner.Failure.context))  // Preflight failed.
        XCTAssertNil(Reason(Reasoner.Failure.noEvidence))
        XCTAssertNil(Reason(CancellationError()))
        XCTAssertNil(Reason(CocoaError(.fileReadUnknown)))
        #if compiler(>=6.4)
            if #available(macOS 27, *) {
                XCTAssertEqual(
                    Reason(
                        LanguageModelError.contextSizeExceeded(
                            .init(contextSize: 4096, tokenCount: 4097, debugDescription: "private"))), .context)
                XCTAssertNil(Reason(LanguageModelError.refusal(.init(explanation: "private", debugDescription: ""))))
                XCTAssertNil(Reason(LanguageModelError.timeout(.init(debugDescription: ""))))
            }
        #endif
    }

    func testMalformedPrimaryRecoversOnceAndStillChecksEvidence() async throws {
        var attempts = [Reason]()
        let result = try await Reasoner.adaptive {
            throw Reasoner.Failure.invalid
        } fallback: { reason in
            attempts.append(reason)
            return try Reasoner.recover(
                """
                parts:
                  - detail: zone
                    evidence: [S2]
                    answer: Zone 47
                  - detail: floor
                    evidence: [S1]
                    answer: Floor 33
                """, passages: ["Floor 32", "Zone 47"])
        }
        XCTAssertEqual(attempts, [.malformed])
        XCTAssertTrue(result.rejected)
        XCTAssertEqual(result.points, [.init(detail: "zone", sources: [2], answer: "Zone 47")])
    }

    func testValidGapsAndUnsupportedClaimsDoNotTriggerRecovery() async throws {
        for sources in [[], [1]] {
            let response = try await Reasoner.adaptive {
                Reasoner.validate(
                    [.init(detail: "Which lane?", sources: sources, answer: "Lane 88")],
                    passages: ["Lane 21"])
            } fallback: { _ in
                XCTFail("Must not regenerate unsupported facts")
                return .init()
            }
            XCTAssertEqual(response.rejected, !sources.isEmpty)
            XCTAssertTrue(response.points.allSatisfy { $0.answer.isEmpty })
        }
    }

    func testFailureOfRecoveryIsFinal() async {
        var calls = 0
        do {
            _ = try await Reasoner.adaptive {
                throw Reasoner.Failure.invalid
            } fallback: { _ in
                calls += 1
                throw Reasoner.Failure.invalid
            }
            XCTFail("A broken recovery must not return an answer")
        } catch Reasoner.Failure.invalid {
            XCTAssertEqual(calls, 1)
        } catch { XCTFail("Unexpected error") }
    }

    func testStopWinsOverConcurrentFormatError() async {
        let task = Task {
            try await Reasoner.adaptive {
                withUnsafeCurrentTask { $0?.cancel() }
                throw Reasoner.Failure.invalid
            } fallback: { _ in
                XCTFail("Must not restart a stopped generation")
                return .init()
            }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
