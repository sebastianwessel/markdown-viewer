import AppKit
import XCTest
@testable import ReaderRendering

final class ReaderViewIntegrationTests: XCTestCase {
    @MainActor
    func testFieldNotesOpensAsSelectableNativeTextWithMedia() throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples")
        let view = ReaderView()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        var outline = [ReaderHeading]()
        view.onOutline = { outline = $0 }
        try view.openDocument(at: examples.appendingPathComponent("Field-Notes.md"))
        view.layoutSubtreeIfNeeded()

        let text = view.textView
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        XCTAssertEqual(outline.map(\.title), [
            "Field notes", "Trail profile", "Routes", "Equipment", "Notes", "Equipment"
        ])
        XCTAssertEqual(Set(outline.map(\.id)).count, outline.count)
        XCTAssertTrue(text.string.contains("Find either route"))
        let ridge = (text.string as NSString).range(of: "Ridge offers")
        XCTAssertNotEqual(ridge.location, NSNotFound)
        if ridge.location != NSNotFound {
            text.setSelectedRange(ridge)
            XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), "Ridge offers")
        }
        let rendered = text.attributedString()
        var mediaCount = 0
        rendered.enumerateAttribute(.attachment, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            if value is NSTextAttachment { mediaCount += 1 }
        }
        XCTAssertEqual(mediaCount, 2, "Both the local SVG and the route graph should be native attachments.")
    }

    @MainActor
    func testUnicodeSelectionMapsIntoEachOpenedFile() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Notes.md")
        let view = ReaderView()
        let paragraph = "Anfang 👋🏽 **prüfen** und [öffnen](https://example.org)."
        for prefix in ["", "# Übersicht\r\n\r\nZusatz.\r\n\r\n"] {
            let source = prefix + paragraph
            try source.write(to: url, atomically: true, encoding: .utf8)
            try view.openDocument(at: url)
            let selected = (view.textView.string as NSString).range(of: "prüfen")
            XCTAssertNotEqual(selected.location, NSNotFound)
            guard selected.location != NSNotFound else { return }
            view.textView.setSelectedRange(selected)
            let mapped = try XCTUnwrap(view.sourceRange(for: view.textView.selectedRange()))
            XCTAssertEqual(mapped, (source as NSString).range(of: "prüfen"))
        }
    }

}
