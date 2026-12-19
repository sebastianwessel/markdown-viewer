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
            let nonErrors = #"""
                {"type":"item.completed","item":{"type":"agent_message","text":"Usage limit reached"}}
                {"is_error":false,"result":"Authentication failed"}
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
    }
#endif
