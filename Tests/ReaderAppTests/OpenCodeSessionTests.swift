#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    final class OpenCodeSessionTests: XCTestCase {
        func testSessionRequiresExplicitModelAndNeverLaunchesAnExecutable() throws {
            let session = OpenCodeSession()
            defer { session.disconnect() }
            XCTAssertNil(session.installation)
            for key in ["", " ", "token\nInjected: other", "token\r", "a b", "a\0b"] {
                XCTAssertFalse(session.connect(key))
                XCTAssertNil(session.installation)
            }
            XCTAssertTrue(session.connect("fixture-only"))
            var sender = try XCTUnwrap(session.installation)
            XCTAssertNil(sender.executable)
            XCTAssertThrowsError(try sender.verify())
            XCTAssertEqual(AssistantInstallation.location(of: .opencode), .missing)
            XCTAssertThrowsError(try session.request("test", using: sender)) {
                XCTAssertEqual($0 as? AssistantRunner.Failure, .unsupportedModel)
            }
            sender.options.model = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .opencode).first)
            XCTAssertThrowsError(try AssistantRunner.arguments(for: sender))
            XCTAssertFalse(String(describing: sender).contains("fixture-only"))
            let request = try session.request("An approved passage.", using: sender)
            XCTAssertEqual(request.url?.absoluteString, "https://opencode.ai/inference/openai/v1/chat/completions")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.timeoutInterval, 900)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-only")
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("fixture-only"))
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(Set(payload.keys), ["model", "messages", "stream"])
            XCTAssertEqual(payload["model"] as? String, sender.options.model)
            let messages = try XCTUnwrap(payload["messages"] as? [[String: String]])
            XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
            XCTAssertEqual(messages.last?["content"], "An approved passage.")
        }

        func testReplacingOrRemovingAKeyInvalidatesOldConsentSnapshots() throws {
            let session = OpenCodeSession()
            XCTAssertTrue(session.connect("first"))
            var first = try XCTUnwrap(session.installation)
            first.options.model = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .opencode).first)
            XCTAssertTrue(session.connect("second"))
            var second = try XCTUnwrap(session.installation)
            second.options = first.options
            XCTAssertNotEqual(first, second)
            XCTAssertThrowsError(try session.request("", using: first))
            XCTAssertNoThrow(try session.request("", using: second))
            session.disconnect()
            XCTAssertNil(session.installation)
            XCTAssertThrowsError(try session.request("", using: second))
        }

        func testReviewRegressionOpenCodeEscapedAnswer() throws {
            let text = String(repeating: "\\", count: AssistantRunner.outputLimit / 2 + 1)
            let json = try JSONSerialization.data(withJSONObject: [
                "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": text]]]
            ])
            XCTAssertGreaterThan(json.count, AssistantRunner.outputLimit)
            XCTAssertLessThan(json.count, AssistantRunner.transportLimit)
            XCTAssertEqual(try OpenCodeSession.decode(json).utf8.count, text.utf8.count)
        }

        func testOversizedResponseDiffersFromMalformedData() throws {
            let text = String(repeating: "é", count: AssistantRunner.outputLimit / 2 + 1)
            let json = try JSONSerialization.data(withJSONObject: [
                "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": text]]]
            ])
            for oversized in [json, Data(count: AssistantRunner.transportLimit + 1)] {
                XCTAssertThrowsError(try OpenCodeSession.decode(oversized)) {
                    XCTAssertEqual($0 as? AssistantRunner.Failure, .responseTooLarge)
                }
            }
        }

        func testConsoleReadsCompletedTextOnlyAndMapsErrorsWithoutRawDiagnostics() throws {
            let valid = #"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"Final text"}}]}"#
            XCTAssertEqual(try OpenCodeSession.decode(Data(valid.utf8)), "Final text")
            let nulls = valid.replacingOccurrences(of: #"{"choices""#, with: #"{"error":null,"choices""#)
            XCTAssertEqual(try OpenCodeSession.decode(Data(nulls.utf8)), "Final text")
            for invalid in [
                "{}",
                nulls.replacingOccurrences(of: #""error":null"#, with: #""error":{"message":"private"}"#),
                valid.replacingOccurrences(of: "stop", with: "length"),
                valid.replacingOccurrences(of: "assistant", with: "tool"),
                valid.replacingOccurrences(of: "Final text", with: " "),
                valid.replacingOccurrences(of: #""role""#, with: #""tool_calls":[{}],"role""#),
                valid.replacingOccurrences(of: #""role""#, with: #""function_call":{},"role""#),
            ] {
                XCTAssertThrowsError(try OpenCodeSession.decode(Data(invalid.utf8)))
            }
            XCTAssertThrowsError(try OpenCodeSession.decode(Data(count: AssistantRunner.outputLimit + 1))) {
                XCTAssertEqual($0 as? AssistantRunner.Failure, .process)
            }
            XCTAssertNoThrow(try OpenCodeSession.validate(status: 200))
            let failures: [Int: AssistantRunner.Failure] = [
                302: .network, 401: .signIn, 403: .signIn, 402: .usageLimit, 429: .usageLimit, 504: .timeout,
                413: .context, 400: .process, 500: .process, 502: .process, 503: .process,
            ]
            for (status, expected) in failures {
                XCTAssertThrowsError(try OpenCodeSession.validate(status: status)) {
                    XCTAssertEqual($0 as? AssistantRunner.Failure, expected)
                }
            }
        }

        @MainActor
        func testModelAndSharingChoicesAreExplicitAndIndependentOfCommandLineProviders() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            AssistantPermission(provider: .codex, defaults: defaults).mode = .connected
            let permission = AssistantPermission(provider: .opencode, defaults: defaults)
            XCTAssertEqual(permission.mode, .ask)
            let alert = permission.alert(context: "Document", content: "sample")
            XCTAssertTrue(alert.messageText.contains(AssistantProvider.opencode.title))
            XCTAssertTrue(alert.informativeText.contains(openCodeString("cost")))
            let picker = AssistantModelPicker()
            picker.configure(provider: .opencode, defaults: defaults)
            XCTAssertFalse(picker.hasValidChoice)
            XCTAssertFalse(picker.itemTitles.contains(assistantString("model.default")))
            XCTAssertFalse(picker.itemTitles.contains(assistantString("model.custom")))
            let model = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .opencode).first)
            XCTAssertFalse(AssistantModelOptions(model: model, effort: "high").isValid(for: .opencode))
            XCTAssertFalse(AssistantModelOptions(model: "../untrusted").isValid(for: .opencode))
            for otherAPI in ["gpt-5.4-mini", "claude-haiku-4-5", "gemini-3.5-flash"] {
                XCTAssertFalse(AssistantModelOptions(model: otherAPI).isValid(for: .opencode))
            }
            XCTAssertTrue(AssistantModelOptions(model: model).save(for: .opencode, defaults: defaults))
            picker.configure(provider: .opencode, defaults: defaults)
            XCTAssertTrue(picker.hasValidChoice)
            XCTAssertEqual(picker.options.model, model)
            XCTAssertEqual(permission.mode, .ask)

            permission.mode = .connected
            let next = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .opencode).last)
            let menu = try XCTUnwrap(picker.menu)
            let index = try XCTUnwrap(menu.items.firstIndex { $0.title == next })
            menu.performActionForItem(at: index)
            XCTAssertEqual(picker.options.model, next)
            XCTAssertEqual(permission.mode, .ask)
            XCTAssertEqual(AssistantPermission(provider: .codex, defaults: defaults).mode, .connected)
        }
    }
#endif
