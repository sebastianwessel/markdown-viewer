import AppKit
import PDFKit
import XCTest

@testable import ReaderRendering

final class ReaderPrintingTests: XCTestCase {
    @MainActor
    func testSavedPDFIncludesEveryPageAndHiddenContentsWithoutMovingTheReader() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Manual.md")
        let pdf = folder.appendingPathComponent("Manual.pdf")
        let rows = (1...72).map { "Row-\(String(format: "%03d", $0)) contains selectable **formatted text**." }
        let source = """
            ---
            team: Archive
            ---

            # Reference

            <img src="https://example.org/a.png" alt="Offline map" width="12">

            ![Other trail](https://example.org/b.png)

            <details>
            <summary>Details</summary>

            Include these folded instructions.

            </details>

            \(rows.joined(separator: "\n\n"))

            ```swift
            let finalToken = 123
            ```
            """
        try source.write(to: file, atomically: true, encoding: .utf8)
        let reader = ReaderView()
        reader.allowsRemoteImages = false
        reader.showsInlineDocumentProperties = false
        reader.frame.size = NSSize(width: 720, height: 480)
        reader.appearance = NSAppearance(named: .darkAqua)
        try reader.openDocument(at: file)
        let selected = (reader.textView.string as NSString).range(of: "Reference")
        reader.textView.setSelectedRange(selected)
        let viewport = reader.documentVisibleRect

        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = pdf
        let job = try XCTUnwrap(reader.printOperation(printInfo: info))
        job.showsPrintPanel = false
        job.showsProgressPanel = false
        XCTAssertTrue(job.run())
        let output = try XCTUnwrap(PDFDocument(url: pdf))
        XCTAssertGreaterThan(output.pageCount, 1)
        let contents = try XCTUnwrap(output.string)
        for i in 1...72 {
            XCTAssertEqual(contents.components(separatedBy: "Row-\(String(format: "%03d", i))").count, 2)
        }
        XCTAssertTrue(contents.contains("finalToken"))
        XCTAssertTrue(contents.contains("Swift"))
        XCTAssertTrue(contents.contains("Archive"))
        XCTAssertTrue(contents.contains("Offline map"))
        XCTAssertTrue(contents.contains("Other trail"))
        XCTAssertTrue(contents.contains("Include these folded instructions."))
        XCTAssertFalse(contents.contains("```"))
        XCTAssertEqual(reader.textView.selectedRange(), selected)
        XCTAssertEqual(reader.documentVisibleRect, viewport)
    }
}
