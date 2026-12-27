#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    final class AssistantModelOptionsTests: XCTestCase {
        private func installation(_ provider: AssistantProvider, _ options: AssistantModelOptions)
            -> AssistantInstallation
        {
            AssistantInstallation(provider: provider, executable: URL(fileURLWithPath: "/never-run"), options: options)
        }

        func testLiveBenchmarkRequiresTerraAndLowReasoning() {
            XCTAssertTrue(LiveCodex.permits(installation(.codex, .init(model: "gpt-6.1-terra", effort: "low"))))
            XCTAssertFalse(LiveCodex.permits(installation(.codex, .init())))
            XCTAssertFalse(LiveCodex.permits(installation(.codex, .init(model: "gpt-6.2-sol", effort: "low"))))
            XCTAssertFalse(LiveCodex.permits(installation(.codex, .init(model: LiveCodex.model, effort: "high"))))
            XCTAssertFalse(LiveCodex.permits(installation(.claude, LiveCodex.options)))
        }

        func testDefaultAndSelectedArgumentsKeepSandboxAndStdinIntact() throws {
            for provider in AssistantProvider.commandLine {
                let base = provider == .codex ? ReviewAssistantCodex.arguments : ReviewAssistantClaude.arguments
                XCTAssertEqual(try AssistantRunner.arguments(for: installation(provider, .init())), base)
                XCTAssertFalse(base.contains("--model"))
                XCTAssertFalse(base.contains("--effort"))
                XCTAssertFalse(base.contains("--fallback-model"))
                for model in AssistantModelOptions.suggestedModels(for: provider) {
                    for effort in AssistantModelOptions.efforts(for: provider) {
                        let request = installation(provider, .init(model: model, effort: effort))
                        let arguments = try AssistantRunner.arguments(for: request)
                        switch provider {
                        case .opencode: XCTFail("Console is not a command-line installation")
                        case .codex:
                            let selection = ["--model", model, "-c", "model_reasoning_effort=\"\(effort)\"", "-"]
                            XCTAssertEqual(arguments, Array(base.dropLast()) + selection)
                        case .claude:
                            XCTAssertEqual(arguments, base + ["--model", model, "--effort", effort])
                            XCTAssertTrue(arguments.contains { $0.contains(#""switchModelsOnFlag":false"#) })
                        }
                    }
                }
            }
        }

        func testEffortAndModelCanBeSelectedIndependently() throws {
            let model = installation(.claude, .init(model: "claude-sonnet-5-6"))
            let modelArgs = try AssistantRunner.arguments(for: model)
            XCTAssertEqual(Array(modelArgs.suffix(2)), ["--model", "claude-sonnet-5-6"])
            XCTAssertFalse(modelArgs.contains("--effort"))
            let effort = installation(.codex, .init(effort: "high"))
            let effortArgs = try AssistantRunner.arguments(for: effort)
            XCTAssertEqual(Array(effortArgs.suffix(3)), ["-c", #"model_reasoning_effort="high""#, "-"])
            XCTAssertFalse(effortArgs.contains("--model"))
        }

        func testProviderPreferencesAreIndependentAndRequestsAreFrozen() throws {
            let name = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let first = AssistantModelOptions(model: LiveCodex.model, effort: "medium")
            let second = AssistantModelOptions(model: "sonnet", effort: "max")
            XCTAssertTrue(first.save(for: .codex, defaults: defaults))
            let request = installation(.codex, .load(for: .codex, defaults: defaults))
            XCTAssertEqual(AssistantModelOptions.load(for: .claude, defaults: defaults), .init())
            XCTAssertTrue(second.save(for: .claude, defaults: defaults))
            XCTAssertFalse(second.save(for: .codex, defaults: defaults))
            XCTAssertEqual(AssistantModelOptions.load(for: .codex, defaults: defaults), first)
            XCTAssertTrue(AssistantModelOptions().save(for: .codex, defaults: defaults))
            XCTAssertEqual(request.options, first)
            XCTAssertEqual(AssistantModelOptions.load(for: .codex, defaults: defaults), .init())
            XCTAssertEqual(AssistantModelOptions.load(for: .claude, defaults: defaults), second)
            defaults.set(["model": "--dangerously-skip-permissions"], forKey: "AssistantModelOptions.claude")
            XCTAssertFalse(AssistantModelOptions.load(for: .claude, defaults: defaults).isValid(for: .claude))
            defaults.set(["irrelevant": true], forKey: "AssistantModelOptions.codex")
            XCTAssertFalse(AssistantModelOptions.load(for: .codex, defaults: defaults).isValid(for: .codex))
        }

        func testInvalidModelOrEffortFailsBeforeSendingAndNeverDefaults() {
            for provider in AssistantProvider.allCases {
                let other = provider == .claude ? "gpt-6-luna" : "sonnet"
                let values = [
                    "", other, "../file", "--model", "gpt-6\n--trust", "claude-foo,bar", "gpt-6\0",
                    "claude-" + String(repeating: "x", count: 100), "gpt-6‘", "gpt-6/other", "gpt-6 -c x=true",
                ]
                for option in values.map({ AssistantModelOptions(model: $0) }) + [
                    .init(effort: "ultracode"), .init(effort: "high\""), .init(effort: "--trust"),
                ] {
                    XCTAssertThrowsError(try AssistantRunner.arguments(for: installation(provider, option))) {
                        XCTAssertEqual($0 as? AssistantRunner.Failure, .unsupportedModel)
                    }
                }
            }
            XCTAssertFalse(AssistantModelOptions(effort: "max").isValid(for: .codex))
        }

        func testProviderErrorsDoNotExposeDiagnosticsOrSuggestAnotherProvider() {
            let messages = [
                #"{"type":"turn.failed","error":{"message":"model_not_found: private"}}"#,
                #"{"type":"error","message":"Unsupported value for reasoning.effort"}"#,
                #"{"type":"error","message":"The model gpt-6 is not available on your plan"}"#,
                #"{"is_error":true,"result":"Model is not supported on this account."}"#,
            ]
            for message in messages {
                XCTAssertEqual(AssistantRunner.Failure.classify(output: Data(message.utf8)), .unsupportedModel)
            }
        }
    }
#endif
