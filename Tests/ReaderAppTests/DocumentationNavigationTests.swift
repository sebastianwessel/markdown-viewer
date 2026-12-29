import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class DocumentationNavigationTests: XCTestCase {
    func testBackRejectsSelectionFromChangedSourceEvenWhenLengthMatches() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("source.md")
        let detail = folder.appendingPathComponent("detail.md")
        try Data("Select **café** on Wednesday.".utf8).write(to: file)
        try Data("More information.".utf8).write(to: detail)
        let owner = try ReaderWindow(root: folder, document: file)
        defer { owner.close() }
        let text = owner.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: "café"))
        owner.navigate(to: detail)
        owner.goBack(nil)
        XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), "café")
        owner.goForward(nil)
        try Data("Select **lait** on Wednesday.".utf8).write(to: file)
        owner.goBack(nil)
        XCTAssertEqual(owner.documentURL, file)
        XCTAssertTrue(text.string.contains("lait"))
        XCTAssertEqual(text.selectedRange().length, 0)
    }

    func testRelativeLinkChangesDocumentWithinWindowAndBackRestoresPosition() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let docs = root.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("gitdir: elsewhere".utf8).write(to: root.appendingPathComponent(".git"))
        let readme = root.appendingPathComponent("README.md")
        let guide = docs.appendingPathComponent("Quick Start.md")
        let index = docs.appendingPathComponent("index.md")
        try "# Section directory".write(to: index, atomically: true, encoding: .utf8)
        let paragraphs = (1...35).map { "Reference paragraph \($0) with a distinctive phrase.\n\n" }.joined()
        try ("# Reference\n\n[Quick Start](docs/Quick%20Start.md#caf%C3%A9)\n\n[Browse](docs/)\n\n" + paragraphs)
            .write(to: readme, atomically: true, encoding: .utf8)
        try ("# Quick Start\n\n" + paragraphs + "## Café\n\n" + paragraphs).write(
            to: guide, atomically: true, encoding: .utf8)

        XCTAssertEqual(ReaderWindow.inferredRoot(for: guide).path, root.path)
        let browser = try ReaderWindow(url: readme)
        defer { browser.close() }
        let window = try XCTUnwrap(browser.window)
        let reader = browser.reader
        window.contentView?.layoutSubtreeIfNeeded()

        func link(_ label: String) throws {
            let storage = try XCTUnwrap(reader.textView.textStorage)
            let range = storage.mutableString.range(of: label)
            XCTAssertNotEqual(range.location, NSNotFound)
            let target = try XCTUnwrap(storage.attribute(.link, at: range.location, effectiveRange: nil) as? URL)
            XCTAssertTrue(reader.textView(reader.textView, clickedOnLink: target, at: range.location))
        }
        reader.restoreScrollPosition(CGPoint(x: 0, y: 120))
        let position = reader.contentView.bounds.origin.y
        XCTAssertGreaterThan(position, 0)
        try link("Quick Start")
        XCTAssertTrue(browser.window === window)
        XCTAssertEqual(window.representedURL, guide)
        XCTAssertEqual(reader.printOperation()?.jobTitle, "Quick Start")
        XCTAssertGreaterThan(reader.contentView.bounds.origin.y, position)
        browser.goBack(nil)
        XCTAssertEqual(window.representedURL, readme)
        XCTAssertEqual(reader.contentView.bounds.origin.y, position, accuracy: 1)
        browser.goForward(nil)
        XCTAssertEqual(window.representedURL, guide)
        browser.goBack(nil)
        try link("Browse")
        XCTAssertEqual(window.representedURL, index)
        browser.goForward(nil)
        XCTAssertEqual(window.representedURL, index)
    }
}
