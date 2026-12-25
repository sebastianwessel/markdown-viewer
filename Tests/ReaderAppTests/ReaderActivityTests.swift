import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderActivityTests: XCTestCase {
    func testReplacingActivityCancelsOnlyItsOwnerAndLateCompletionDoesNotHideTheNextCheck() async {
        _ = NSApplication.shared
        let pane = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        let activity = ReaderActivity()
        var stops: [String] = []
        let first = activity.begin("Checking sources", on: pane) { stops.append("sources") }
        let second = activity.begin("Reading discussion", on: pane) { stops.append("discussion") }
        XCTAssertEqual(stops, ["sources"])
        activity.finish(first)
        XCTAssertTrue(activity.running)
        XCTAssertEqual(pane.subviews.count, 1)
        activity.finish(second)
        XCTAssertTrue(pane.subviews.isEmpty)
        XCTAssertFalse(activity.running)
        XCTAssertEqual(stops, ["sources"])
    }

    func testCancelledPreparationDiscardsItsPayloadAndRetryClearsProgress() async {
        _ = NSApplication.shared
        let pane = NSView()
        let activity = ReaderActivity()
        let first = await activity.check("Checking repository", on: pane) {
            XCTAssertTrue(activity.running)
            activity.cancel()
            return "obsolete"
        }
        XCTAssertNil(first)
        let retry = await activity.check("Checking repository", on: pane) { "current" }
        XCTAssertEqual(retry, "current")
        XCTAssertTrue(pane.subviews.isEmpty)
    }

    func testDismissedValidationCannotApplyEvenIfUnderlyingCheckSucceeds() async {
        _ = NSApplication.shared
        let pane = NSView()
        let activity = ReaderActivity()
        let result = await activity.check("Rechecking evidence", on: pane) {
            XCTAssertTrue(activity.running)
            activity.cancel()
            return true
        }
        XCTAssertNil(result)
        XCTAssertTrue(pane.subviews.isEmpty)
        let retry = await activity.check("Rechecking evidence", on: pane) { true }
        XCTAssertEqual(retry, true)
        XCTAssertFalse(activity.running)
    }
}
