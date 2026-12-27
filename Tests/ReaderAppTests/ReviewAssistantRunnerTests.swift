#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    final class ReviewAssistantRunnerTests: XCTestCase {
        func testRequestsFailClosedWhenTheExecutableNoLongerVerifies() async throws {
            for provider in [AssistantProvider.codex, .claude] {
                let installation = AssistantInstallation(
                    provider: provider, executable: URL(fileURLWithPath: "/bin/cat"))
                do {
                    _ = try await AssistantRunner.answer("sample", using: installation)
                    XCTFail("An unrelated binary must never receive the prompt")
                } catch AssistantRunner.Failure.installation {}
            }
        }

        func testCodexUsesStdinAndReadOnlyNonPersistentExecution() throws {
            let options = ReviewAssistantCodex.arguments
            XCTAssertEqual(Array(options.prefix(3)), ["--ask-for-approval", "never", "exec"])
            XCTAssertEqual(options.last, "-")
            XCTAssertEqual(options[try XCTUnwrap(options.firstIndex(of: "--sandbox")) + 1], "read-only")
            for flag in [
                "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules", "--ephemeral", "--json",
                "mcp_servers={}", #"web_search="disabled""#, #"history.persistence="none""#,
                "project_doc_max_bytes=0", "skills.include_instructions=false", "analytics.enabled=false",
                "--no-subagents",
            ] {
                XCTAssertTrue(options.contains(flag), flag)
            }
            for feature in [
                "hooks", "apps", "plugins", "shell_tool", "shell_snapshot", "skill_mcp_dependency_install",
                "browser_use", "computer_use", "view_image", "image_generation", "multi_agent", "multi_agent_v2",
                "memories",
            ] {
                XCTAssertTrue(
                    zip(options, options.dropFirst()).contains { $0 == "--disable" && $1 == feature }, feature)
            }
            XCTAssertFalse(options.contains("--trust"))
            XCTAssertFalse(options.contains("agents.enabled=false"))
            XCTAssertFalse(options.contains(where: { $0.hasPrefix("--dangerously") }))
        }

        func testStartupErrorsAreClassifiedWithoutDisplayingPrivateDiagnostics() async throws {
            let cases: [(String, AssistantRunner.Failure)] = [
                ("Error: app-server failed to start: Operation not permitted (os error 1)", .permissionDenied),
                ("Error: Permission denied (os error 13)", .permissionDenied),
                ("error: unexpected argument '--no-subagents' found", .unsupportedCLI),
                ("error: Unknown feature flag: shell_tool", .unsupportedCLI),
                ("Login required. Run codex login", .signIn),
                ("error sending request for url: https://example.invalid", .network),
                ("Usage limit reached", .usageLimit),
                ("Failed to authenticate. API Error", .signIn),
                ("Your OAuth token has expired", .signIn),
                (#"{"type":"authentication_error"}"#, .signIn),
                ("Credentials rejected. Please run /login", .signIn),
                ("You’ve hit your limit · resets 3pm", .usageLimit),
                ("Session limit reached", .usageLimit),
                ("Weekly limit reached", .usageLimit),
                ("Prompt is too long", .context),
                (#"{"code":"context_length_exceeded"}"#, .context),
                ("Your input exceeds the context window of this model", .context),
                ("WARNING: Could not create PATH aliases: Operation not permitted", .process),
                ("unknown provider error", .process),
            ]
            for (message, expected) in cases {
                do {
                    _ = try await AssistantRunner.execute(
                        URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "/bin/cat >&2; exit 1"],
                        input: message + " /private/sensitive-details")
                    XCTFail("Expected failure")
                } catch let failure as AssistantRunner.Failure {
                    XCTAssertEqual(failure, expected)
                    XCTAssertFalse(String(describing: failure).contains("sensitive-details"))
                }
            }
        }

        func testActiveReplyOutlastsTheIdleLimitButSilenceAndTheTotalLimitStopIt() async throws {
            func run(_ script: String, total: Duration = .seconds(10)) async throws -> String {
                let data = try await AssistantRunner.execute(
                    URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], input: "",
                    timeout: .milliseconds(700), total: total)
                return String(decoding: data, as: UTF8.self)
            }
            let ticks = "for i in 1 2 3 4 5 6 7; do echo $i; sleep 0.2; done"
            let answer = try await run(ticks)
            XCTAssertEqual(answer, "1\n2\n3\n4\n5\n6\n7\n")
            let diagnosed = try await run("(\(ticks)) >&2; echo done")
            XCTAssertEqual(diagnosed, "done\n")
            for (script, total) in [("echo 1; sleep 8", Duration.seconds(10)), (ticks, .milliseconds(600))] {
                let start = ContinuousClock.now
                do {
                    _ = try await run(script, total: total)
                    XCTFail("Expected timeout")
                } catch AssistantRunner.Failure.timeout {}
                XCTAssertLessThan(start.duration(to: .now), .seconds(5))
            }
        }

        func testTransportOverheadDoesNotCountAgainstTheAnswerLimit() async throws {
            let limit = AssistantRunner.outputLimit
            let noise = #"{"type":"stream_event","padding":""# + String(repeating: "a", count: limit) + "\"}\n"
            let final = #"{"type":"result","is_error":false,"result":"Short answer"}"#
            let data = try await AssistantRunner.execute(
                URL(fileURLWithPath: "/bin/cat"), arguments: [], input: noise + noise + final)
            XCTAssertEqual(try ReviewAssistantClaude.decode(data), "Short answer")
            let long = String(repeating: "a", count: limit + 1)
            let claude = final.replacingOccurrences(of: "Short answer", with: long)
            XCTAssertThrowsError(try ReviewAssistantClaude.decode(Data(claude.utf8))) {
                XCTAssertEqual($0 as? AssistantRunner.Failure, .responseTooLarge)
            }
            let codex = #"{"type":"item.completed","item":{"type":"agent_message","text":""# + long
            XCTAssertThrowsError(
                try ReviewAssistantCodex.decode(Data((codex + "\"}}\n{\"type\":\"turn.completed\"}").utf8))
            ) {
                XCTAssertEqual($0 as? AssistantRunner.Failure, .responseTooLarge)
            }
        }

        func testClassifiesOnlyStructuredFailuresAndIgnoresModelText() {
            let diagnostics = Data("Error: Failed to connect".utf8)
            let response = #"""
                {"type":"error","message":"stream disconnected before completion"}
                {"type":"turn.failed","error":{"message":"401 Unauthorized"}}
                """#
            XCTAssertEqual(
                AssistantRunner.Failure.classify(output: Data(response.utf8), diagnostics: diagnostics), .signIn)
            let claude = #"{"is_error":true,"result":"Credit balance is too low"}"#
            XCTAssertEqual(AssistantRunner.Failure.classify(output: Data(claude.utf8)), .usageLimit)
            let long = #"{"type":"result","is_error":true,"result":"Prompt is too long"}"#
            XCTAssertEqual(AssistantRunner.Failure.classify(output: Data(long.utf8)), .context)
            let nonErrors = #"""
                {"type":"item.completed","item":{"type":"agent_message","text":"Usage limit reached"}}
                {"is_error":false,"result":"Authentication failed"}
                {"is_error":false,"result":"The context window is full. Run /login"}
                {"type":"item.completed","item":{"type":"error","message":"Permission denied"}}
                """#
            XCTAssertEqual(AssistantRunner.Failure.classify(output: Data(nonErrors.utf8)), .process)
            XCTAssertEqual(
                AssistantRunner.Failure.classify(output: Data(nonErrors.utf8), diagnostics: diagnostics), .network)
        }

        func testCodexReturnsOnlyTheLastCompletedAgentMessage() throws {
            let reply = #"""
                {"type":"thread.started","thread_id":"123"}
                {"type":"turn.started"}
                {"type":"item.completed","item":{"type":"error","message":"Nonfatal diagnostic"}}
                {"type":"item.completed","item":{"type":"agent_message","text":"Interim update","phase":"commentary"}}
                {"type":"item.started","item":{"type":"reasoning","text":"private"}}
                {"type":"item.completed","item":{"type":"reasoning","text":"private"}}
                {"type":"item.started","item":{"type":"agent_message"}}
                {"type":"item.updated","item":{"type":"agent_message","text":"partial"}}
                {"type":"item.completed","item":{"type":"agent_message","text":"Result\n💬","phase":"final_answer"}}
                {"type":"turn.completed","usage":{}}
                """#
            XCTAssertEqual(try ReviewAssistantCodex.decode(Data(reply.utf8)), "Result\n💬")
            let legacy = reply.replacingOccurrences(of: #","phase":"final_answer""#, with: "")
            XCTAssertEqual(try ReviewAssistantCodex.decode(Data(legacy.utf8)), "Result\n💬")
        }

        func testCodexRejectsErrorsInterruptedTurnsEmptyRepliesAndUnexpectedActions() {
            let reply = #"{"type":"item.completed","item":{"type":"agent_message","text":"Partial"}}"#
            let end = #"{"type":"turn.completed"}"#
            for events in [
                [], [end], [reply], [reply, "invalid", end], [reply, end, end],
                [reply, #"{"type":"error","message":"Account details"}"#, end],
                [reply, #"{"type":"turn.failed","error":{}}"#],
                [reply, #"{"type":"item.completed","item":{"type":"agent_message","text":"  "}}"#, end],
                [
                    reply,
                    #"{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"Pending"}}"#,
                    end,
                ],
                [reply, #"{"type":"item.started","item":{"type":"agent_message"}}"#, end],
                [reply, #"{"type":"item.started","item":{"type":"command_execution"}}"#, end],
                [reply, #"{"type":"item.completed","item":{"type":"mcp_tool_call"}}"#, end],
            ] {
                let data = Data(events.joined(separator: "\n").utf8)
                XCTAssertThrowsError(try ReviewAssistantCodex.decode(data)) { error in
                    guard case AssistantRunner.Failure.process = error else { return XCTFail("Unexpected error") }
                }
            }
        }

        func testClaudeStreamsOnlyAnswerTextAndRequiresSuccessfulResult() async throws {
            let options = ReviewAssistantClaude.arguments
            for flag in ["stream-json", "--include-partial-messages", "--verbose"] {
                XCTAssertTrue(options.contains(flag))
            }
            let stream = #"""
                {"type":"system","result":"private"}
                {"type":"stream_event","event":{"type":"message_start"}}
                {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello"}}}
                {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","text":"private"}}}
                {"type":"stream_event","parent_tool_use_id":"1","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"private"}}}
                {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":" 💬"}}}
                """#
            let final = #"{"type":"result","is_error":false,"result":"Hello 💬!"}"#
            let data = try await assertPreview(.claude, stream, final, expected: "Hello 💬")
            XCTAssertEqual(try ReviewAssistantClaude.decode(data), "Hello 💬!")
            for invalid in [
                stream, stream + "\n" + #"{"type":"system","is_error":false,"result":"private"}"#,
                stream + "\n" + #"{"type":"result","is_error":true,"result":"private"}"#,
                stream + "\n" + #"{"type":"result","is_error":false,"parent_tool_use_id":"1","result":"private"}"#,
            ] {
                XCTAssertThrowsError(try ReviewAssistantClaude.decode(Data(invalid.utf8)))
            }
        }

        func testCodexStreamsOnlyCumulativeAgentAnswerAndWaitsForFinalTurn() async throws {
            let stream = #"""
                {"type":"item.updated","item":{"type":"agent_message","phase":"final_answer","text":"One"}}
                {"type":"item.updated","item":{"type":"agent_message","phase":"final_answer","text":"One two"}}
                {"type":"item.completed","item":{"type":"reasoning","text":"private"}}
                {"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"private"}}
                """#
            let final = #"""
                {"type":"item.completed","item":{"type":"agent_message","phase":"final_answer","text":"One two three"}}
                {"type":"turn.completed"}
                """#
            let data = try await assertPreview(.codex, stream, final, expected: "One two")
            XCTAssertEqual(try ReviewAssistantCodex.decode(data), "One two three")
            XCTAssertThrowsError(try ReviewAssistantCodex.decode(Data(stream.utf8)))
        }

        @MainActor
        private func assertPreview(_ provider: AssistantProvider, _ stream: String, _ final: String, expected: String)
            async throws -> Data
        {
            // Hold the final record back. A preview must arrive while the
            // subprocess is still running and must not move its output offset.
            let command = #"printf '%s\n' "$1"; sleep 0.6; printf '%s\n' "$2""#
            var previews = [String]()
            let receive: @MainActor @Sendable (String) -> Void = { previews.append($0) }
            let data = try await AssistantStream.$onPartial.withValue(receive) {
                try await AssistantRunner.execute(
                    URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", command, "sample", stream, final], input: "", provider: provider)
            }
            XCTAssertNil(AssistantStream.onPartial)
            XCTAssertEqual(previews.first, expected)
            XCTAssertFalse(previews.contains(where: { $0.contains("private") }))
            XCTAssertEqual(String(decoding: data, as: UTF8.self), stream + "\n" + final + "\n")
            return data
        }

        func testChildReceivesMinimalEnvironmentWithoutPromptOrInheritedCredentials() async throws {
            let data = try await AssistantRunner.execute(
                URL(fileURLWithPath: "/usr/bin/env"), arguments: [], input: "private input")
            let output = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(output.contains("private input"))
            let names = output.split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) }
            XCTAssertEqual(
                Set(names),
                ["HOME", "PATH", "TMPDIR", "DISABLE_AUTOUPDATER", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"])
        }

        func testClaudeReceivesTheLoginNameItNeedsToFindItsKeychainSignIn() async throws {
            let data = try await AssistantRunner.execute(
                URL(fileURLWithPath: "/usr/bin/env"), arguments: [], input: "", provider: .claude)
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            XCTAssertTrue(lines.contains("USER=" + NSUserName()))
            XCTAssertEqual(
                Set(lines.compactMap { $0.split(separator: "=").first.map(String.init) }),
                [
                    "HOME", "PATH", "TMPDIR", "USER", "DISABLE_AUTOUPDATER", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC",
                    "CLAUDE_CODE_DISABLE_MODEL_ACCESS_FALLBACK",
                ])
        }
    }
#endif
