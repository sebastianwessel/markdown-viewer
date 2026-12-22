import AppIntents
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderShortcutsTests: XCTestCase {
    func testActionsRouteOnceAndTreatTheQuestionAsAnOptionalDraft() async throws {
        let previous = ReaderShortcutRouter.handle
        defer { ReaderShortcutRouter.handle = previous }
        var actions: [ReaderShortcutAction] = []
        ReaderShortcutRouter.handle = {
            actions.append($0)
            return true
        }

        _ = try await AskAboutDocumentIntent().perform()
        let ask = AskAboutDocumentIntent()
        ask.question = "  What changed?\n"
        _ = try await ask.perform()
        _ = try await SummarizeDocumentIntent().perform()
        _ = try await ShowOutlineIntent().perform()
        XCTAssertEqual(actions, [.ask(""), .ask("What changed?"), .summarize, .outline])
    }

    func testUnavailableReaderFailsWithoutReturningQuestionText() async {
        let previous = ReaderShortcutRouter.handle
        defer { ReaderShortcutRouter.handle = previous }
        ReaderShortcutRouter.handle = nil
        XCTAssertThrowsError(try ReaderShortcutRouter.perform(.outline))

        ReaderShortcutRouter.handle = { _ in false }
        let ask = AskAboutDocumentIntent()
        ask.question = "Private draft"
        do {
            _ = try await ask.perform()
            XCTFail("An unavailable reader must not report a successful action")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("Private draft"))
        }
    }

    func testCancelledShortcutDoesNotChangeTheReader() async {
        let previous = ReaderShortcutRouter.handle
        defer { ReaderShortcutRouter.handle = previous }
        ReaderShortcutRouter.handle = { _ in
            XCTFail("Cancelled shortcuts must leave the reader alone")
            return true
        }
        let task = Task { @MainActor in
            try ReaderShortcutRouter.perform(.summarize)
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected a cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testAllActionsRequireAnUnlockedMacAndOpenTheApp() {
        assertForeground(AskAboutDocumentIntent.self)
        assertForeground(SummarizeDocumentIntent.self)
        assertForeground(ShowOutlineIntent.self)
    }

    private func assertForeground<Intent: AppIntent>(_ intent: Intent.Type) {
        XCTAssertEqual(intent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        if #available(macOS 26, *) {
            XCTAssertEqual(intent.supportedModes, .foreground)
        } else {
            XCTAssertTrue(intent.openAppWhenRun)
        }
    }
}
