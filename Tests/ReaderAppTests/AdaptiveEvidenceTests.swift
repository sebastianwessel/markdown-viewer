import FoundationModels
import XCTest

@testable import ReaderApp

final class AdaptiveEvidenceTests: XCTestCase {
    typealias Reasoner = LocalEvidenceReasoner
    typealias Reason = Reasoner.RecoveryReason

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
