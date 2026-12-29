import AppKit
import XCTest

@testable import ReaderRendering

final class DocumentComparisonTests: XCTestCase {
    @MainActor
    private func render(_ source: String) throws -> MarkdownDocument {
        try MarkdownDocument(
            source: source, directory: FileManager.default.temporaryDirectory, showsInlineDocumentProperties: false)
    }

    @MainActor
    func testInlineCodeMetadataRetainsOriginalFencesAndOneColoredBody() throws {
        let body = "REGION=eu-west"
        let oldFence = "~~~~Bash title=example"
        for fence in ["~~~~{.env linenos}", "~~~~Bash title=updated"] {
            let old = try render("\(oldFence)\r\n\(body)\r\n~~~~")
            let current = try render("\(fence)\r\n\(body)\r\n~~~~")
            XCTAssertEqual(current.snapshotEdits(with: old).map(\.kind), [.modified])
            let changes = current.compare(with: old)
            XCTAssertEqual(changes.map(\.kind), [.modified])
            XCTAssertEqual(current.text.string, "\(oldFence)\n\(fence)\n\(body)\n")
            XCTAssertEqual(current.codeBlocks.count, 1)
            let start = try XCTUnwrap(current.codeBlocks.keys.first)
            XCTAssertEqual(current.codeBlocks[start]?.contents, "\(body)\r\n")
            let key = current.text.mutableString.range(of: "REGION")
            XCTAssertEqual(key.location, start)
            let color = try XCTUnwrap(
                current.text.attribute(.foregroundColor, at: start, effectiveRange: nil) as? NSColor)
            XCTAssertNotEqual(color, .labelColor)
            XCTAssertEqual(current.sourceRange(for: key), (current.source as NSString).range(of: "REGION"))
            XCTAssertNil(current.sourceRange(for: current.text.mutableString.range(of: oldFence)))
        }
    }

    @MainActor
    func testWordsKeepNativeAttributesAndSelectionsRejectDeletions() throws {
        let baseline = try render("One 🦊 **old** phrase near here.")
        let current = try render("One 🦊 **new** phrase over here.")
        let changes = current.compare(with: baseline)
        XCTAssertEqual(changes.map(\.kind), [.modified])
        let text = current.text.mutableString
        XCTAssertEqual(text as String, "One 🦊 old new phrase near over here.\n")
        let old = text.range(of: "old")
        let new = text.range(of: "new")
        XCTAssertNotNil(current.text.attribute(.strikethroughStyle, at: old.location, effectiveRange: nil))
        XCTAssertNotNil(current.text.attribute(.underlineStyle, at: new.location, effectiveRange: nil))
        let font = try XCTUnwrap(current.text.attribute(.font, at: new.location, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        XCTAssertNil(current.sourceRange(for: old))
        XCTAssertNil(current.sourceRange(for: text.range(of: "🦊 old new")))
        XCTAssertEqual(current.sourceRange(for: new), (current.source as NSString).range(of: "new"))
        XCTAssertEqual(current.sourceRange(for: text.range(of: "here")), (current.source as NSString).range(of: "here"))
    }

    @MainActor
    func testNativeStructuresAndCoordinatesAcrossSeparateEdits() throws {
        let baseline = try render(
            "Deleted\n\n# Section\n\n```swift\nlet a = 1\n```\n\nSame\n\n| Col |\n| --- |\n| old |")
        let current = try render("# Section\n\n```swift\nlet a = 2\n```\n\nSame\n\n| Col |\n| --- |\n| new |")
        let changes = current.compare(with: baseline)
        XCTAssertEqual(changes.map(\.kind), [.removed, .modified, .modified])
        XCTAssertEqual(current.destinations["section"], current.text.mutableString.range(of: "Section"))
        XCTAssertEqual(current.codeBlocks.count, 2)
        for id in current.codeBlocks.keys {
            XCTAssertEqual(current.text.attribute(ReaderTextStyle.codeBlock, at: id, effectiveRange: nil) as? Int, id)
        }
        XCTAssertEqual(current.tableRanges.count, 2)
        for range in current.tableRanges {
            XCTAssertNotNil(current.text.attribute(ReaderTextStyle.tableRow, at: range.location, effectiveRange: nil))
        }
    }

    @MainActor
    func testHiddenChangesAndEqualInput() throws {
        let old = try render("---\nstatus: draft\n---\n\n[Guide](https://old.example)")
        let new = try render("---\nstatus: ready\n---\n\n[Guide](https://new.example)")
        XCTAssertEqual(new.compare(with: old).count, 1)
        XCTAssertFalse(new.text.string.contains("status"))
        XCTAssertEqual(old.documentProperties?.items?.first?.value, "draft")
        XCTAssertEqual(new.documentProperties?.items?.first?.value, "ready")
        for destination in ["https://old.example", "https://new.example"] {
            XCTAssertTrue(new.text.string.contains(destination))
        }
        let same = try render(old.source)
        XCTAssertTrue(same.compare(with: old).isEmpty)
        XCTAssertEqual(same.text.string, old.text.string)
    }

    @MainActor
    func testInsertionsAtBothEndsAndEmptyCurrent() throws {
        let old = try render("A\n\nB")
        let current = try render("Start\n\nA\n\nB\n\nEnd")
        XCTAssertEqual(current.compare(with: old).map(\.kind), [.added, .added])
        let empty = try render("")
        XCTAssertEqual(empty.compare(with: old).map(\.kind), [.removed])
        XCTAssertNil(empty.sourceRange(for: empty.text.mutableString.range(of: "A")))
    }

    @MainActor
    func testEditedParagraphAndNewSectionHaveSeparateRangesInBothDirections() throws {
        let old = try render("## Steps\n\nPrepare the previous release.\n\n## Results")
        let new = try render(
            "## Steps\n\nPrepare the working release.\n\n## Verification\n\nCompare versions.\n\n## Results")
        let edits = new.snapshotEdits(with: old)
        XCTAssertEqual(edits.map(\.kind), [.modified, .added])
        XCTAssertEqual(
            edits.map { old.text.mutableString.substring(with: $0.before) }, ["Prepare the previous release.\n", ""])
        XCTAssertEqual(
            edits.map { new.text.mutableString.substring(with: $0.current) },
            ["Prepare the working release.\n", "Verification\nCompare versions.\n"])
        XCTAssertEqual(edits.last?.before.location, old.destinations["results"]?.location)
        XCTAssertEqual(old.snapshotEdits(with: new).map(\.kind), [.modified, .removed])
        let ambiguous = try render(
            "## Steps\n\nPrepare the first release.\n\nPrepare the second release.\n\n## Results")
        XCTAssertEqual(ambiguous.snapshotEdits(with: old).map(\.kind), [.modified])
        XCTAssertEqual(new.compare(with: old).map(\.kind), [.modified, .added])
        XCTAssertTrue(new.text.string.contains("Prepare the previous working release."))
        XCTAssertEqual(new.destinations["verification"], new.text.mutableString.range(of: "Verification"))
    }

    @MainActor
    func testMediaDestinationsAndAdjacentParagraphs() throws {
        let old = try render("![Map](https://old.example/map.png)\n\nKeep\n\nFirst old\n\nSecond old")
        let current = try render("![Map](https://new.example/map.png)\n\nKeep\n\nFirst new\n\nSecond new")
        let changes = current.compare(with: old)
        XCTAssertEqual(changes.map(\.kind), [.modified, .modified, .modified])
        XCTAssertTrue(current.text.string.contains("old.example/map.png"))
        XCTAssertTrue(current.text.string.contains("new.example/map.png"))
        XCTAssertTrue(current.text.string.contains("First old new\nSecond old new"))
        let download = try XCTUnwrap(current.downloads.first)
        XCTAssertTrue(
            current.text.attribute(.attachment, at: download.range.location, effectiveRange: nil) as? MediaAttachment
                === download.attachment)
    }
}
