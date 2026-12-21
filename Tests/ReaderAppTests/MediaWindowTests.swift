import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class MediaWindowTests: XCTestCase {
    func testDetachedMediaRespectsImageAspectAndScreenSize() {
        let display = NSRect(x: -1000, y: 120, width: 1000, height: 700)
        let landscape = MediaWindow.initialSize(for: NSSize(width: 1280, height: 720), visibleFrame: display)
        XCTAssertEqual(landscape, NSSize(width: 800, height: 450))
        let portrait = MediaWindow.initialSize(for: NSSize(width: 600, height: 840), visibleFrame: display)
        XCTAssertEqual(portrait, NSSize(width: 400, height: 560))
        let tall = MediaWindow.initialSize(for: NSSize(width: 10, height: 2560), visibleFrame: display)
        XCTAssertGreaterThanOrEqual(tall.width, 220)
        XCTAssertLessThan(tall.height, display.height)
    }
}
