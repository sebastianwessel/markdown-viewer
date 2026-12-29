import AppKit
import XCTest

@testable import ReaderRendering

final class ReaderTypographyTests: XCTestCase {
    @MainActor
    func testRawHeadingsUseTheParsedOutlineAndPreserveSourceOffsets() throws {
        _ = NSApplication.shared
        let source = "# Café 🏔\r\n\r\n```sh\r\n# comment\r\n```\r\n\r\n## End"
        let document = try MarkdownDocument(
            source: source, directory: FileManager.default.temporaryDirectory)
        document.makeRaw()
        XCTAssertEqual(document.text.string, source)
        let end = (source as NSString).range(of: "## End")
        let comment = (source as NSString).range(of: "# comment")
        func color(_ offset: Int) -> NSColor? {
            document.text.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
        }
        XCTAssertEqual(color(0), color(end.location))
        XCTAssertNotEqual(color(0), color(comment.location))
        XCTAssertEqual(document.sourceRange(for: end), end)
    }

    @MainActor
    func testTableReflowsWithLiveSizeAndKeepsCellAndSourceCoordinates() throws {
        _ = NSApplication.shared
        let source = """
            # Options

            A description of the configuration options that fills several lines in a narrow reading window.

            | Option | Default | Description |
            |:-------|--------:|:------------|
            | retry_count | 3 | Attempts before the command exits and logs the current operation. |
            | output | json | Use a full description to identify all of the remaining entries. |
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ReaderView()
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = reader
        try reader.openDocument(at: url)
        let text = reader.textView
        let canonical = text.string
        let selection = (canonical as NSString).range(of: "command exits")
        text.setSelectedRange(selection)
        let layout = try XCTUnwrap(text.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        func resize(_ width: Int, _ size: ReaderTextSize) {
            reader.textSize = size
            window.setContentSize(NSSize(width: width, height: 600))
            reader.tile()
            reader.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: content.documentRange)
        }
        func fragments(_ word: String) throws -> [CGRect] {
            let r = (canonical as NSString).range(of: word)
            let start = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: r.location))
            let end = try XCTUnwrap(content.location(start, offsetBy: r.length))
            let range = try XCTUnwrap(NSTextRange(location: start, end: end))
            var result: [CGRect] = []
            layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
                result.append(frame)
                return true
            }
            return result
        }
        resize(900, .standard)
        XCTAssertEqual(text.textContainer?.size.width, 672)
        XCTAssertEqual(try fragments("A description").first?.height, 24)
        resize(460, .standard)
        let lines = try fragments("Attempts before the command exits and logs the current operation.")
        XCTAssertGreaterThan(lines.count, 1)
        let first = try XCTUnwrap(lines.first)
        for continuation in lines.dropFirst() { XCTAssertEqual(continuation.minX, first.minX, accuracy: 1) }
        resize(300, .large)
        let option = try XCTUnwrap(fragments("retry_count").first)
        let description = try XCTUnwrap(fragments("Attempts").first)
        XCTAssertGreaterThan(description.minY, option.maxY)
        XCTAssertEqual(description.minX, option.minX, accuracy: 1)
        resize(1100, .extraLarge)
        XCTAssertEqual(text.textContainer?.size.width, 1008)
        XCTAssertEqual(try fragments("A description").first?.height, 36)
        XCTAssertEqual(text.string, canonical)
        XCTAssertEqual(text.selectedRange(), selection)
        XCTAssertEqual(reader.sourceRange(for: selection), (source as NSString).range(of: "command exits"))
    }

    @MainActor
    func testReleaseGuideSeparatesChecklistCodeAndTableInDarkAppearance() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 724, height: 1100),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = reader
        window.appearance = NSAppearance(named: .darkAqua)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        try reader.openDocument(at: root.appendingPathComponent("Examples/Release-Guide.md"))
        let text = try XCTUnwrap(reader.textView as? MediaTextView)
        let layout = try XCTUnwrap(text.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        func fragment(containing phrase: String) throws -> NSTextLayoutFragment {
            let range = (text.string as NSString).range(of: phrase)
            let index = try XCTUnwrap(
                range.location == NSNotFound ? nil : range.location, "Missing Release Guide text: " + phrase)
            let point = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: index + 1))
            return try XCTUnwrap(layout.textLayoutFragment(for: point))
        }
        func line(in fragment: NSTextLayoutFragment, last: Bool = false) throws -> CGRect {
            let lines = fragment.textLineFragments.filter { $0.characterRange.length > 0 }
            let line = try XCTUnwrap(last ? lines.last : lines.first)
            return line.typographicBounds.offsetBy(
                dx: 0, dy: fragment.layoutFragmentFrame.minY + text.textContainerOrigin.y)
        }
        for size in [ReaderTextSize.compact, .standard, .extraLarge] {
            reader.textSize = size
            reader.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: content.documentRange)
            let panel = try XCTUnwrap(text.codePanels(in: text.visibleRect).first)
            let header = try XCTUnwrap(panel.header)
            let scale = CGFloat(size.rawValue) / 16
            let checklist = try line(in: fragment(containing: "Verify the archive"), last: true)
            let comment = try line(in: fragment(containing: "# Keep the release"))
            let statement = try line(in: fragment(containing: "edition="))
            let row = try fragment(containing: "\tFile\tUsed by")
            let tableTop = row.layoutFragmentFrame.minY + text.textContainerOrigin.y
            let tableHeader = try line(in: row)
            XCTAssertEqual(panel.frame.minY - checklist.maxY, 16 * scale, accuracy: 1)
            XCTAssertEqual(tableTop - panel.frame.maxY, 16 * scale, accuracy: 1)
            XCTAssertEqual(comment.minY - header.maxY, 8 * scale, accuracy: 1)
            XCTAssertEqual(statement.minY - comment.minY, 20 * scale, accuracy: 1)
            XCTAssertEqual(tableHeader.minY - tableTop, 6 * scale, accuracy: 1)
            XCTAssertEqual(tableTop + row.layoutFragmentFrame.height - tableHeader.maxY, 6 * scale, accuracy: 1)
        }
    }

    @MainActor
    func testStackedLabelsUseTheAvailableWidthWithoutSqueezingValues() throws {
        let document = try MarkdownDocument(
            source: """
                | Owner | Due date | Conditions |
                | --- | --- | --- |
                | Tori | Tuesday | Send a copy to the coordinator. |
                """, directory: FileManager.default.temporaryDirectory)
        let table = try XCTUnwrap(document.tableRanges.first)
        let row = try XCTUnwrap(
            document.text.attribute(
                ReaderTextStyle.tableRow, at: table.location, effectiveRange: nil) as? ReaderTableRow)
        let width: CGFloat = 320
        let scale = CGFloat(ReaderTextSize.extraLarge.rawValue) / ReaderTextStyle.bodySize
        let usable = width - 2 * ReaderTextSize.extraLarge.columnInsets(for: width).width
        let labels = try XCTUnwrap(row.geometry(width: usable, scale: scale).labels)
        for heading in row.table.headings {
            let ink = (heading as NSString).size(withAttributes: [.font: labels.font])
            XCTAssertGreaterThanOrEqual(labels.width, ink.width)
        }
        let narrow = try XCTUnwrap(row.geometry(width: usable / 2, scale: scale).labels)
        XCTAssertGreaterThanOrEqual(usable / 2 - narrow.inset - narrow.valueStart, narrow.width)
        XCTAssertNil(row.geometry(width: 720, scale: 1).labels)
    }

    @MainActor
    func testSparseTablesKeepEmptyRowsColumnsAndCellBreaks() throws {
        let doc = try MarkdownDocument(
            source: "| A | B |\n|---|---|\n|   |   |\n| x<br>y |  |\n|   |   |\n\nTail",
            directory: FileManager.default.temporaryDirectory)
        let table = try XCTUnwrap(doc.tableRanges.first)
        let rows = doc.text.attributedSubstring(from: table).string
        XCTAssertEqual(rows, "\tA\tB\n\t\t\n\tx\u{2028}y\t\n\t\t\n")
        let marker = try XCTUnwrap(
            doc.text.attribute(ReaderTextStyle.tableRow, at: table.location, effectiveRange: nil) as? ReaderTableRow)
        XCTAssertNotNil(marker.geometry(width: 720, scale: 1).labels)
    }
}
