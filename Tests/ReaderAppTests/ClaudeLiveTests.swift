#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    /// Opt-in check of the real Claude Code path: discovery, signature
    /// verification, the restricted command line, streaming and decoding.
    /// It sends one fictional sentence and never runs in CI.
    @MainActor
    final class ClaudeLiveTests: XCTestCase {
        func testLiveClaudeAnswersFromTheSuppliedTextAndStreams() async throws {
            let environment = ProcessInfo.processInfo.environment
            try XCTSkipUnless(
                environment["MD_VIEWER_TEST_CLAUDE"] == "1",
                "Opt in on a Mac with a signed-in Claude Code CLI.")
            var installation = try XCTUnwrap(
                AssistantInstallation.discover().first { $0.provider == .claude },
                "The Claude Code CLI was not found in a trusted location.")
            installation.options = AssistantModelOptions(model: environment["MD_VIEWER_TEST_CLAUDE_MODEL"] ?? "opus")
            let prompt = """
                Supplied text: "The harbour office opens at 07:40 on market days and closes at noon."
                Question: When does the harbour office open on market days? Reply with one short sentence.
                """
            let partials = Partials()
            let started = ContinuousClock.now
            let receive: @MainActor @Sendable (String) -> Void = { partials.record($0) }
            let answer = try await AssistantStream.$onPartial.withValue(receive) {
                try await AssistantRunner.answer(prompt, using: installation)
            }
            print("Claude \(installation.options.model ?? "default") answered in \(ContinuousClock.now - started)")
            XCTAssertTrue(
                answer.contains("07:40") || answer.contains("7:40"), "Unexpected answer length \(answer.count)")
            let seen = partials.values
            XCTAssertFalse(seen.isEmpty, "No provisional text arrived before the final answer")
        }
    }

    @MainActor
    private final class Partials: Sendable {
        private(set) var values = [String]()
        func record(_ text: String) { values.append(text) }
    }
#endif
