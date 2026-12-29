import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ProblemReporterTests: XCTestCase {
    private func fields(_ url: URL) throws -> [String: String] {
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "github.com")
        XCTAssertEqual(parts.path, "/sebastianwessel/markdown-viewer/issues/new")
        XCTAssertNil(parts.user)
        XCTAssertNil(parts.password)
        let items = try XCTUnwrap(parts.queryItems)
        XCTAssertEqual(items.count, 4)
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testBugFormOnlyReceivesKnownDiagnostics() throws {
        for area in ProblemReport.Area.allCases {
            let report = ProblemReport(
                area: area, version: "2.1.3", build: "94",
                os: OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 1))
            let query = try fields(report.issueURL)
            XCTAssertEqual(query["template"], "bug_report.yml")
            XCTAssertEqual(query["version"], "2.1.3 (94)")
            XCTAssertEqual(query["context"], "Markdown Viewer · \(area.rawValue)")
            XCTAssertTrue(try XCTUnwrap(query["macos"]).hasPrefix("macOS 15.2.1, "))
            XCTAssertTrue(report.preview.contains(report.system))
            XCTAssertTrue(report.preview.contains(report.version))
        }
        let malformed = ProblemReport(area: .notes, version: "dev/Secret.md", build: "7&body=text")
        XCTAssertEqual(try fields(malformed.issueURL)["version"], "unknown (unknown)")
        XCTAssertFalse(malformed.preview.contains("Secret"))
    }

    func testOnlyRecognizedCocoaFailuresHaveAGroupingIdentifier() throws {
        let known = NSError(
            domain: NSCocoaErrorDomain, code: CocoaError.fileReadCorruptFile.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Secret.md"])
        let failure = try XCTUnwrap(ProblemReport.Failure(known))
        let report = ProblemReport(area: .opening, failure: failure)
        XCTAssertEqual(report.diagnosticID, "open/cocoa-259")
        XCTAssertEqual(report.preview.split(separator: "\n").last, "open/cocoa-259")
        XCTAssertTrue(try XCTUnwrap(fields(report.issueURL)["context"]).contains("open/cocoa-259"))
        XCTAssertFalse(report.issueURL.absoluteString.contains("Secret"))
        XCTAssertNil(ProblemReport.Failure(NSError(domain: "private.example", code: known.code)))
        XCTAssertNil(ProblemReport.Failure(NSError(domain: NSCocoaErrorDomain, code: 123456)))
        XCTAssertNil(ProblemReport(area: .general).diagnosticID)
    }

    func testHelpOffersGuideAndPrivacyThenPreviewAndCancelNeverOpensGitHub() throws {
        _ = NSApplication.shared
        var pages: [URL] = []
        var reviews = 0
        let reporter = ProblemReporter(
            run: { alert in
                reviews += 1
                XCTAssertTrue(alert.informativeText.contains("macOS"))
                XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\u{1b}")
                return .alertSecondButtonReturn
            },
            open: {
                pages.append($0)
                return true
            })
        let menu = NSMenu(title: ProblemReporter.helpTitle)
        reporter.addItems(to: menu)
        XCTAssertEqual(menu.items.count, 4)
        XCTAssertTrue(menu.items[2].isSeparatorItem)
        menu.performActionForItem(at: 0)
        XCTAssertEqual(pages.map(\.absoluteString), ["https://sebastianwessel.github.io/markdown-viewer/guide.html"])
        menu.performActionForItem(at: menu.numberOfItems - 1)
        XCTAssertEqual(reviews, 1)
        XCTAssertEqual(pages.count, 1)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(pages.last?.absoluteString, "https://sebastianwessel.github.io/markdown-viewer/privacy.html")
        XCTAssertEqual(reviews, 1)
    }

    func testRuntimeErrorIsKeptLocalAndOnlyExplicitConfirmationOpensAForm() throws {
        _ = NSApplication.shared
        let error = NSError(
            domain: "private.example", code: 72,
            userInfo: [
                NSLocalizedDescriptionKey: "Secret.md could not be opened",
                NSFilePathErrorKey: "/Users/Private/Secret.md",
            ])
        var dialogs: [NSAlert] = []
        var pages: [URL] = []
        var responses: [NSApplication.ModalResponse] = []
        let reporter = ProblemReporter(
            run: { alert in
                dialogs.append(alert)
                return responses.isEmpty ? .alertFirstButtonReturn : responses.removeFirst()
            },
            open: {
                pages.append($0)
                return true
            })
        reporter.present(error, during: .opening)
        XCTAssertEqual(dialogs.count, 1)
        XCTAssertEqual(dialogs.first?.buttons.count, 2)
        XCTAssertTrue(pages.isEmpty)
        responses = [.alertSecondButtonReturn, .alertSecondButtonReturn]
        reporter.present(error, during: .opening)
        XCTAssertEqual(dialogs.count, 3)
        XCTAssertTrue(pages.isEmpty)
        responses = [.alertSecondButtonReturn, .alertFirstButtonReturn]
        reporter.present(error, during: .opening)
        XCTAssertEqual(pages.count, 1)
        let url = try XCTUnwrap(pages.first)
        XCTAssertEqual(try fields(url)["context"], "Markdown Viewer · Opening a document")
        for sensitive in ["Private", "Secret", "private.example"] {
            XCTAssertFalse(url.absoluteString.contains(sensitive))
            XCTAssertFalse(try XCTUnwrap(dialogs.last).informativeText.contains(sensitive))
        }
    }

    func testCopyUsesOnlyTheDisplayedValueAndRequiresAnExplicitClick() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let value = "https://example.org/help"
        let accessory = CopyableAlertValue(value, pasteboard: board)
        XCTAssertNil(board.string(forType: .string))
        XCTAssertEqual(accessory.button.accessibilityLabel(), localized("Copy"))
        XCTAssertFalse(accessory.button.frame.intersects(accessory.field.frame))
        accessory.button.performClick(nil)
        XCTAssertEqual(board.string(forType: .string), value)
        XCTAssertEqual(accessory.button.toolTip, assistantString("Copied to the clipboard."))
    }

    func testBrowserFailureProvidesFallbackWithoutDiagnostics() async throws {
        _ = NSApplication.shared
        var dialogs: [NSAlert] = []
        let reporter = ProblemReporter(
            run: {
                dialogs.append($0)
                return .alertFirstButtonReturn
            }, open: { _ in false })
        let menu = NSMenu(title: ProblemReporter.helpTitle)
        reporter.addItems(to: menu)
        menu.performActionForItem(at: menu.numberOfItems - 1)
        XCTAssertEqual(dialogs.count, 2)
        let fallback = try XCTUnwrap(dialogs.last?.accessoryView as? CopyableAlertValue)
        XCTAssertEqual(fallback.field.stringValue, "https://github.com/sebastianwessel/markdown-viewer/issues")
        XCTAssertTrue(fallback.field.isSelectable)
        XCTAssertFalse(fallback.field.isEditable)
        try await captureAlert(XCTUnwrap(dialogs.first), named: "problem-preview")
        try await captureAlert(XCTUnwrap(dialogs.last), named: "browser-unavailable")
    }
}
