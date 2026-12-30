import Foundation
import XCTest

@testable import ReaderApp

final class ReaderHistoryTests: XCTestCase {
    private let guide = URL(fileURLWithPath: "/docs/Guide.md")
    private let setup = URL(fileURLWithPath: "/docs/Setup.md")

    func testRestoresLatestViewportAcrossDocumentsAndHeadings() {
        var history = ReaderHistory()
        let guideTop = ReaderHistory.Entry(url: guide)
        let guideSection = ReaderHistory.Entry(url: guide, fragment: "examples")
        let setupSection = ReaderHistory.Entry(url: setup, fragment: "install")
        let guideTopViewport = CGPoint(x: 0, y: 120)
        let examplesViewport = CGPoint(x: 12, y: 630)
        let installViewport = CGPoint(x: 0, y: 430)
        let revisitedExamplesViewport = CGPoint(x: 0, y: 510)

        XCTAssertTrue(history.navigate(to: guideTop, leaving: nil) { $0 == guideTop })
        XCTAssertTrue(history.navigate(to: guideSection, leaving: guideTopViewport) { $0 == guideSection })
        XCTAssertTrue(history.navigate(to: setupSection, leaving: examplesViewport) { $0 == setupSection })
        XCTAssertTrue(
            history.goBack(leaving: installViewport) {
                $0 == ReaderHistory.Entry(url: self.guide, fragment: "examples", viewport: examplesViewport)
            })
        XCTAssertTrue(
            history.goBack(leaving: revisitedExamplesViewport) {
                $0 == ReaderHistory.Entry(url: self.guide, viewport: guideTopViewport)
            })
        XCTAssertFalse(history.canGoBack)
        XCTAssertTrue(
            history.goForward(leaving: guideTopViewport) {
                $0 == ReaderHistory.Entry(url: self.guide, fragment: "examples", viewport: revisitedExamplesViewport)
            })
        XCTAssertTrue(
            history.goForward(leaving: revisitedExamplesViewport) {
                $0 == ReaderHistory.Entry(url: self.setup, fragment: "install", viewport: installViewport)
            })
        XCTAssertFalse(history.canGoForward)
    }

    func testFailedLoadsLeaveBothStacksAndCurrentEntryIntact() {
        var history = ReaderHistory()
        let start = ReaderHistory.Entry(url: guide)
        let middle = ReaderHistory.Entry(url: guide, fragment: "examples")
        let end = ReaderHistory.Entry(url: setup)
        let middleViewport = CGPoint(x: 0, y: 540)
        history.navigate(to: start, leaving: nil) { _ in true }
        history.navigate(to: middle, leaving: nil) { _ in true }
        history.navigate(to: end, leaving: middleViewport) { _ in true }
        history.goBack(leaving: nil) { _ in true }

        let current = history.current
        let failedViewport = CGPoint(x: 0, y: 300)
        XCTAssertFalse(
            history.navigate(to: .init(url: setup, fragment: "missing"), leaving: failedViewport) { _ in false })
        XCTAssertFalse(history.goBack(leaving: failedViewport) { _ in false })
        XCTAssertFalse(history.goForward(leaving: failedViewport) { _ in false })
        XCTAssertEqual(history.current, current)
        XCTAssertTrue(history.canGoBack)
        XCTAssertTrue(history.canGoForward)
        XCTAssertTrue(history.goForward(leaving: middleViewport) { $0 == end })
        XCTAssertTrue(
            history.goBack(leaving: nil) {
                $0 == ReaderHistory.Entry(url: self.guide, fragment: "examples", viewport: middleViewport)
            })
        XCTAssertTrue(history.goBack(leaving: middleViewport) { $0 == start })
    }

    func testDuplicateDestinationKeepsForwardHistoryAndNewDestinationBranches() {
        var history = ReaderHistory()
        let start = ReaderHistory.Entry(url: guide)
        let oldBranch = ReaderHistory.Entry(url: setup)
        let newBranch = ReaderHistory.Entry(url: guide, fragment: "examples")
        history.navigate(to: start, leaving: nil) { _ in true }
        history.navigate(to: oldBranch, leaving: nil) { _ in true }
        history.goBack(leaving: nil) { _ in true }

        let equivalentURL = URL(fileURLWithPath: "/docs/subdirectory/../Guide.md")
        XCTAssertTrue(
            history.navigate(to: .init(url: equivalentURL), leaving: nil) { _ in
                XCTFail("An identical destination should not load again")
                return false
            })
        XCTAssertFalse(history.canGoBack)
        XCTAssertTrue(history.canGoForward)

        XCTAssertTrue(history.navigate(to: newBranch, leaving: nil) { $0 == newBranch })
        XCTAssertEqual(history.current, newBranch)
        XCTAssertFalse(history.canGoForward)
        XCTAssertTrue(history.goBack(leaving: nil) { $0 == start })
    }
}
