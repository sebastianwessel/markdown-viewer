import AppKit
import XCTest

@testable import ReaderRendering

final class RepositoryDocumentTests: XCTestCase {
    @MainActor
    func testMetadataEmojiAndBodyKeepOriginalSourceCoordinates() throws {
        let source =
            "---\r\nowner: Développement 🧭\r\nstatus: draft\r\n---\r\n# Deploy\r\n\r\nRelease :rocket: to Zürich.\r\n\r\n`:rocket:` :unknown_alias:\r\n"
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(doc.headings.map(\.title), ["Deploy"])
        XCTAssertTrue(doc.text.string.contains("Release 🚀 to Zürich."))
        XCTAssertTrue(doc.text.string.contains(":rocket: :unknown_alias:"))
        for (shown, original) in [
            ("Développement 🧭", "Développement 🧭"), ("Deploy", "Deploy"), ("🚀", ":rocket:"), ("Zürich", "Zürich"),
        ] {
            XCTAssertEqual(
                doc.sourceRange(for: doc.text.mutableString.range(of: shown)), (source as NSString).range(of: original))
        }
        XCTAssertFalse(doc.text.string.contains("---"))
        XCTAssertNil(DocumentFrontMatter("---\nOrdinary paragraph.\n---\n"))
        XCTAssertNil(DocumentFrontMatter("---\nowner: missing terminator"))
    }

    @MainActor
    func testRelativeDocumentLinksDispatchOnlyForDocumentPaths() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("README.md")
        try "[Open](Docs/My%20Guide.md#überblick)".write(to: file, atomically: true, encoding: .utf8)
        let view = ReaderView()
        try view.openDocument(at: file)
        var calls = [(URL, String?)]()
        view.onOpenDocument = { calls.append(($0, $1)) }
        let link = try XCTUnwrap(view.textView.textStorage?.attribute(.link, at: 0, effectiveRange: nil) as? URL)
        XCTAssertTrue(view.textView(view.textView, clickedOnLink: link, at: 0))
        XCTAssertEqual(calls.first?.0, directory.appendingPathComponent("Docs/My Guide.md"))
        XCTAssertEqual(calls.first?.1, "überblick")
        let nested = directory.appendingPathComponent("Docs/Guide.md")
        XCTAssertEqual(ReaderView.relativeDocument(URL(string: "../README.md")!, from: nested), file)
        for value in ["file:///etc/test.md", "//example.com/file.md", "/absolute.md", "tool.sh", "run:launch.md"] {
            XCTAssertNil(ReaderView.relativeDocument(URL(string: value)!, from: file))
        }
    }
}
