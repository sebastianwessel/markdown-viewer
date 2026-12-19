import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewAssistantTests: XCTestCase {
    private let document = URL(fileURLWithPath: "/private/project/Example.md")

    private func controls<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { controls(type, in: $0) }
    }

    private func button(_ key: String, _ view: NSView) throws -> NSButton {
        try XCTUnwrap(controls(NSButton.self, in: view).first { $0.title == assistantString(key) })
    }

    private func press(_ control: NSControl) throws {
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    private func wait(for control: NSControl) async throws {
        for _ in 0..<100 {
            if control.isEnabled { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No UI update")
    }

    #if !APP_STORE
        func testGitPreviewSendsOnlyDisplayedTextAfterExplicitAction() async throws {
            _ = NSApplication.shared
            var copied: String?
            var sent = [String]()
            let assistant = ReviewAssistant(
                document: document, markdown: "Private content", diff: "-old\n+new",
                answer: { prompt in
                    sent.append(prompt)
                    return "Answer 🦊"
                },
                confirm: { _, _ in .alertSecondButtonReturn },
                writeClipboard: {
                    copied = $0
                    return true
                })
            let panel = try XCTUnwrap(assistant.window)
            let view = try XCTUnwrap(panel.contentView)
            panel.setContentSize(NSSize(width: 500, height: 330))
            view.layoutSubtreeIfNeeded()
            let preview = try XCTUnwrap(controls(NSTextView.self, in: view).first)
            let question = try XCTUnwrap(controls(NSTextField.self, in: view).first(where: \.isEditable))
            let send = try button("Send to Claude", view)
            let copy = try button("Copy Prompt", view)
            XCTAssertGreaterThan(preview.visibleRect.width, 420)
            XCTAssertGreaterThan(preview.visibleRect.height, 60)
            XCTAssertGreaterThan(send.visibleRect.width, 80)
            XCTAssertFalse(send.isEnabled)
            XCTAssertFalse(copy.isEnabled)
            XCTAssertFalse(preview.isEditable)
            question.stringValue = "What changed?"
            assistant.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: question))
            let prompt = preview.string
            XCTAssertTrue(prompt.contains("What changed?"))
            XCTAssertTrue(prompt.hasSuffix("-old\n+new"))
            XCTAssertFalse(prompt.contains("Private content"))
            XCTAssertFalse(prompt.contains(document.path))
            try press(copy)
            XCTAssertEqual(copied, prompt)
            XCTAssertTrue(sent.isEmpty)
            try press(send)
            XCTAssertFalse(copy.isEnabled)
            try await wait(for: copy)
            XCTAssertEqual(sent, [prompt])
            XCTAssertEqual(preview.string, "Answer 🦊")
            try press(button("Copy Answer", view))
            XCTAssertEqual(copied, "Answer 🦊")
            try press(button("Back to Prompt", view))
            XCTAssertEqual(preview.string, prompt)
            let groups = controls(NSSegmentedControl.self, in: view)
            let source = try XCTUnwrap(groups.first { $0.segmentCount == 2 })
            let task = try XCTUnwrap(groups.first { $0.segmentCount == 3 })
            source.selectedSegment = 0
            try press(source)
            XCTAssertTrue(preview.string.hasSuffix("Private content"))
            XCTAssertFalse(preview.string.contains("-old"))
            question.stringValue = ""
            task.selectedSegment = 1
            try press(task)
            let summary = preview.string
            XCTAssertTrue(send.isEnabled)
            task.selectedSegment = 2
            try press(task)
            XCTAssertNotEqual(summary, preview.string)
            XCTAssertTrue(preview.string.hasSuffix("Private content"))
            XCTAssertEqual(sent, [prompt])
        }

    #endif

    func testNoAssistantFallbackAndNoEmptyContextSheet() throws {
        _ = NSApplication.shared
        let assistant = ReviewAssistant(document: document, markdown: "Only the live snapshot", diff: "", answer: nil)
        let parent = try XCTUnwrap(assistant.window)
        let view = try XCTUnwrap(parent.contentView)
        let source = try XCTUnwrap(controls(NSSegmentedControl.self, in: view).first { $0.segmentCount == 2 })
        XCTAssertFalse(source.isEnabled(forSegment: 1))
        XCTAssertEqual(source.selectedSegment, 0)
        XCTAssertFalse(
            controls(NSButton.self, in: view).contains { $0.title == assistantString("Send to Claude") && !$0.isHidden }
        )
        ReviewAssistant.present(in: parent, document: document, markdown: nil, diff: "")
        XCTAssertNil(parent.attachedSheet)
        let sheet = try XCTUnwrap(
            ReviewAssistant.present(in: parent, document: document, markdown: nil, diff: "-previous")?.window)
        let sheetView = try XCTUnwrap(sheet.contentView)
        XCTAssertTrue(
            try XCTUnwrap(controls(NSTextView.self, in: sheetView).first { !$0.isEditable }).string.hasSuffix(
                "-previous"))
        try press(button("Close", sheetView))
    }

    func testSelectionTakesPrecedenceOverDocumentAndDiff() throws {
        _ = NSApplication.shared
        let assistant = ReviewAssistant(
            document: document, markdown: "Private document", diff: "Private patch",
            selection: "Only this passage", answer: nil)
        let panel = try XCTUnwrap(assistant.window)
        let view = try XCTUnwrap(panel.contentView)
        panel.setContentSize(NSSize(width: 500, height: 330))
        view.layoutSubtreeIfNeeded()
        let preview = try XCTUnwrap(controls(NSTextView.self, in: view).first)
        let group = try XCTUnwrap(
            controls(NSSegmentedControl.self, in: view).first {
                $0.label(forSegment: 0) == assistantString("Selection")
            })
        XCTAssertEqual(group.selectedSegment, 0)
        XCTAssertGreaterThan(group.visibleRect.width, 140)
        XCTAssertTrue(preview.string.hasSuffix("Only this passage"))
        XCTAssertFalse(preview.string.contains("Private"))
        group.selectedSegment = 2
        try press(group)
        XCTAssertTrue(preview.string.hasSuffix("Private patch"))
        XCTAssertFalse(preview.string.contains("Only this passage"))
    }

    #if !APP_STORE
        func testStopAndFailurePreserveThePrompt() async throws {
            _ = NSApplication.shared
            var attempts = 0
            let assistant = ReviewAssistant(
                document: document, markdown: "Guide", diff: nil,
                answer: { _ in
                    attempts += 1
                    if attempts == 1 { try await Task.sleep(for: .seconds(30)) }
                    if attempts == 2 { throw ReviewAssistantClaude.Failure.timeout }
                    if attempts == 3 { throw ReviewAssistantClaude.Failure.installation }
                    throw ReviewAssistantClaude.Failure.process
                }, confirm: { _, _ in .alertSecondButtonReturn })
            let view = try XCTUnwrap(assistant.window?.contentView)
            let mode = try XCTUnwrap(controls(NSSegmentedControl.self, in: view).first { $0.segmentCount == 3 })
            mode.selectedSegment = 1
            try press(mode)
            let preview = try XCTUnwrap(controls(NSTextView.self, in: view).first)
            let prompt = preview.string
            let send = try button("Send to Claude", view)
            try press(send)
            try await Task.sleep(for: .milliseconds(20))
            try press(button("Stop", view))
            XCTAssertTrue(send.isEnabled)
            for _ in 0..<3 {
                try press(send)
                try await wait(for: send)
                XCTAssertEqual(preview.string, prompt)
                XCTAssertTrue(mode.isEnabled)
            }
            XCTAssertEqual(attempts, 4)
        }

        func testClaudeConfigurationAndResponseValidation() throws {
            let options = ReviewAssistantClaude.arguments
            for flag in ["--safe-mode", "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands"] {
                XCTAssertTrue(options.contains(flag))
            }
            XCTAssertEqual(options[try XCTUnwrap(options.firstIndex(of: "--tools")) + 1], "")
            XCTAssertEqual(options[try XCTUnwrap(options.firstIndex(of: "--disallowedTools")) + 1], "*")
            XCTAssertTrue(options.contains("mcp__*"))
            XCTAssertThrowsError(try ReviewAssistantClaude.verify(URL(fileURLWithPath: "/bin/cat")))
            let response = Data(#"{"is_error":false,"result":"A short answer."}"#.utf8)
            XCTAssertEqual(try ReviewAssistantClaude.decode(response), "A short answer.")
            for invalid in [
                #"{"is_error":true,"result":"Account details"}"#, "wrong", #"{"is_error":false,"result":" "}"#,
            ] {
                XCTAssertThrowsError(try ReviewAssistantClaude.decode(Data(invalid.utf8)))
            }
        }

        func testSubprocessUsesLiteralStdinAndHandlesFailureAndTimeout() async throws {
            let input = "Sample $(echo abc)\n'💬'\n" + String(repeating: "a", count: 100_000)
            let output = try await ReviewAssistantClaude.execute(
                URL(fileURLWithPath: "/bin/cat"), arguments: [], input: input)
            XCTAssertEqual(output, Data(input.utf8))
            let path = try await ReviewAssistantClaude.execute(
                URL(fileURLWithPath: "/bin/pwd"), arguments: [], input: "")
            let temporary = String(decoding: path, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary))
            do {
                _ = try await ReviewAssistantClaude.execute(
                    URL(fileURLWithPath: "/usr/bin/false"), arguments: [], input: "")
                XCTFail("Expected failure")
            } catch ReviewAssistantClaude.Failure.process {}
            do {
                _ = try await ReviewAssistantClaude.execute(
                    URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"],
                    input: "", timeout: .milliseconds(10))
                XCTFail("Expected timeout")
            } catch ReviewAssistantClaude.Failure.timeout {}
        }

        func testConsentIsPerRequestAndDecliningNeverTransmits() async throws {
            _ = NSApplication.shared
            var sent = [String]()
            var confirmation = 0
            let assistant = ReviewAssistant(
                document: document, markdown: "Private document", diff: "Private patch", selection: "One passage",
                answer: { text in
                    sent.append(text)
                    return "Answer"
                },
                confirm: { alert, _ in
                    confirmation += 1
                    XCTAssertTrue(alert.messageText.contains("Anthropic"))
                    XCTAssertTrue(alert.informativeText.contains(assistantString("Selection")))
                    XCTAssertFalse(alert.informativeText.contains("Private"))
                    XCTAssertEqual(
                        alert.buttons.map(\.title), [assistantString("Cancel"), assistantString("Send Once")])
                    XCTAssertEqual(alert.buttons[1].keyEquivalent, "")
                    XCTAssertEqual((alert.accessoryView as? NSButton)?.title, assistantString("Claude Code data use…"))
                    return confirmation == 2 ? .alertSecondButtonReturn : .alertFirstButtonReturn
                })
            let view = try XCTUnwrap(assistant.window?.contentView)
            let mode = try XCTUnwrap(
                controls(NSSegmentedControl.self, in: view).first {
                    $0.label(forSegment: 0) == assistantString("Ask")
                })
            mode.selectedSegment = 1
            try press(mode)
            let preview = try XCTUnwrap(controls(NSTextView.self, in: view).first)
            let prompt = preview.string
            let send = try button("Send to Claude", view)
            try press(send)
            try await wait(for: send)
            XCTAssertTrue(sent.isEmpty)
            XCTAssertEqual(preview.string, prompt)
            try press(send)
            try await wait(for: send)
            XCTAssertEqual(sent, [prompt])
            try press(button("Back to Prompt", view))
            try press(send)
            try await wait(for: send)
            XCTAssertEqual(confirmation, 3)
            XCTAssertEqual(sent, [prompt])
        }

        func testClosingWhileConfirmingCancelsWithoutSending() async throws {
            _ = NSApplication.shared
            var sent = false
            let assistant = ReviewAssistant(
                document: document, markdown: "one", diff: nil,
                answer: { _ in
                    sent = true
                    return "unexpected"
                },
                confirm: { _, _ in .alertSecondButtonReturn })
            let view = try XCTUnwrap(assistant.window?.contentView)
            let mode = try XCTUnwrap(controls(NSSegmentedControl.self, in: view).first { $0.segmentCount == 3 })
            mode.selectedSegment = 1
            try press(mode)
            try press(button("Send to Claude", view))
            assistant.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(sent)
        }

        func testCancellationAndApplicationTerminationStopTheChildProcess() async throws {
            for quit in [false, true] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sleep")
                process.arguments = ["15"]
                let pipe = Pipe()
                process.standardOutput = pipe
                let center = NotificationCenter()
                let request = Task {
                    try await ReviewAssistantClaude.run(
                        process, output: pipe.fileHandleForReading,
                        timeout: .seconds(3), center: center)
                }
                for _ in 0..<50 where !process.isRunning {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertTrue(process.isRunning)
                if quit {
                    center.post(name: NSApplication.willTerminateNotification, object: nil)
                } else {
                    request.cancel()
                }
                do {
                    try await request.value
                    XCTFail("Unexpected success")
                } catch is CancellationError {
                    XCTAssertFalse(quit)
                } catch ReviewAssistantClaude.Failure.process {
                    XCTAssertTrue(quit)
                }
                XCTAssertFalse(process.isRunning)
            }
        }

        func testRejectsOversizeOutput() async throws {
            do {
                _ = try await ReviewAssistantClaude.execute(
                    URL(fileURLWithPath: "/bin/cat"), arguments: [],
                    input: String(repeating: "a", count: 2 * 1024 * 1024 + 1))
                XCTFail("Expected failure")
            } catch ReviewAssistantClaude.Failure.process {}
        }

    #else
        func testAppStoreBuildOnlyOffersCopy() throws {
            _ = NSApplication.shared
            var copied: String?
            let assistant = ReviewAssistant(
                document: document, markdown: "Guide", diff: nil,
                answer: { _ in
                    XCTFail("Store build must never send")
                    return ""
                },
                writeClipboard: {
                    copied = $0
                    return true
                })
            let view = try XCTUnwrap(assistant.window?.contentView)
            let mode = try XCTUnwrap(controls(NSSegmentedControl.self, in: view).first { $0.segmentCount == 3 })
            mode.selectedSegment = 1
            try press(mode)
            try press(button("Copy Prompt", view))
            XCTAssertTrue(try XCTUnwrap(copied).hasSuffix("Guide"))
            XCTAssertFalse(controls(NSButton.self, in: view).contains { $0.title.contains("Claude") })
            XCTAssertFalse(controls(NSTextField.self, in: view).contains { $0.stringValue.contains("Claude") })
            XCTAssertFalse(assistant.responds(to: NSSelectorFromString("send")))
        }
    #endif
}
