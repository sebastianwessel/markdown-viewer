import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderPassageSheetTests: XCTestCase {
    func testEveryExcerptUsesItsOriginalLineAndShortestDistinctName() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func passage(_ folder: String, _ text: String, _ quote: String) throws -> AssistantPassage {
            let directory = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("README.md")
            let bytes = Data(text.utf8)
            try bytes.write(to: url)
            return AssistantPassage(url: url, bytes: bytes, range: (text as NSString).range(of: quote))
        }
        let dispatch = "# 📦\r\n\r\nCollect before noon.\r\n\r\nWait until Monday."
        let excerpts = [
            try passage("Delivery", dispatch, "Collect before noon."),
            try passage("Returns", "# 受付\nCollect after noon.", "Collect after noon."),
            try passage("Delivery", dispatch, "Wait until Monday."),
        ]
        let project = try XCTUnwrap(AssistantProject(passages: excerpts))
        let reply = "Compare [[cite:Collect before noon.]] [[cite:Collect after noon.]] [[cite:Wait until Monday.]]"
        let items = AssistantEvidence.parse(reply, in: project.source, project: project).evidence
        XCTAssertEqual(items.count, 3)
        func view() -> NSScrollView? {
            ReaderPassageSheet.comparisonView(items, in: project.source, scope: .project, project: project)
        }
        let scroll = try XCTUnwrap(view())
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertTrue(scroll.hasVerticalScroller)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        XCTAssertEqual(text.accessibilityLabel(), assistantString("Compare passages"))
        XCTAssertFalse(text.string.contains(root.lastPathComponent))
        for (index, line) in [3, 2, 5].enumerated() {
            let file = index == 1 ? "Returns/README.md" : "Delivery/README.md"
            XCTAssertTrue(text.string.contains(file + " · " + proposalReviewString("line", line)))
            XCTAssertTrue(text.string.contains(try XCTUnwrap(items.dropFirst(index).first).quote))
        }
        try Data("Revised".utf8).write(to: excerpts[1].url)
        XCTAssertNil(view())
    }

    func testSameDocumentAndSameLineKeepCitationNumbersButSelectionDoesNotClaimFileLines() throws {
        _ = NSApplication.shared
        let source = "# Review\nApprove every return. Reject damaged items.\nSend the receipt."
        let reply = "Check [[cite:Approve every return.]] [[cite:Reject damaged items.]] [[cite:Send the receipt.]]"
        let items = AssistantEvidence.parse(reply, in: source).evidence
        XCTAssertEqual(items.count, 3)
        func view(_ scope: ReviewAssistant.Scope, text: String) -> NSTextView? {
            ReaderPassageSheet.comparisonView(items, in: text, scope: scope, project: nil)?.documentView as? NSTextView
        }
        let document = try XCTUnwrap(view(.document, text: source))
        for (index, line) in [2, 2, 3].enumerated() {
            let label = String(format: overviewString("source"), index + 1)
            XCTAssertTrue(
                document.string.contains(
                    label + " · " + assistantString("Document") + " · " + proposalReviewString("line", line)))
        }
        let selection = try XCTUnwrap(view(.selection, text: source))
        XCTAssertFalse(selection.string.contains(proposalReviewString("line", 2)))
        XCTAssertNil(view(.document, text: source.replacingOccurrences(of: "receipt", with: "invoice")))
    }
}
