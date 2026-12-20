import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class MarkdownInsertTests: XCTestCase {
    func testEscapedLinkAndImageRoundTrip() throws {
        for image in [true, false] {
            let item = MarkdownInsertLink(label: "A [猫] \\ B", address: "assets/my (1).png", image: image)
            let source = try XCTUnwrap(item.markdown)
            XCTAssertEqual(source, (image ? "!" : "") + #"[A \[猫\] \\ B](assets/my%20%281%29.png)"#)
            let selected = try XCTUnwrap(MarkdownInsertLink.selected(source, image: image))
            XCTAssertEqual(selected.label, item.label)
            XCTAssertEqual(selected.markdown, source)
        }
        XCTAssertEqual(MarkdownInsertLink(label: "", address: "#intro", image: false).markdown, "[#intro](#intro)")
        XCTAssertNil(MarkdownInsertLink.selected("[one](a) [two](b)", image: false))
    }

    func testLocalPathsAndInvalidDestinations() throws {
        let doc = URL(fileURLWithPath: "/docs/page.md")
        let path = MarkdownInsertLink.relativePath(of: URL(fileURLWithPath: "/docs/img/a #50%.png"), from: doc)
        XCTAssertEqual(path, "img/a%20%2350%25.png")
        XCTAssertNil(MarkdownInsertLink.relativePath(of: URL(fileURLWithPath: "/docs2/a.png"), from: doc))
        for address in ["file:///etc/hosts", "/tmp/file.png", "javascript:void()", "//example.org", "a\nb", "  "] {
            XCTAssertNil(MarkdownInsertLink.destination(address, image: false))
        }
        XCTAssertNil(MarkdownInsertLink.destination("../photo.png", image: true))
        let remote = try XCTUnwrap(URL(string: "https://example.org/a.png"))
        XCTAssertNil(MarkdownInsertPreview.image(remote, below: doc.deletingLastPathComponent()))
    }

    func testEditableTablePreservesAlignmentAndEscapedPipes() throws {
        _ = NSApplication.shared
        let text = "| Name | Score |\n| :---: | ---: |\n| A \\| B | 8 |"
        let table = try XCTUnwrap(MarkdownInsertTable.selected(text))
        XCTAssertEqual(table.cells.last, ["A | B", "8"])
        XCTAssertEqual(table.markdown, text)
        let grid = InsertTableGrid(table: table, selection: text)
        XCTAssertEqual(grid.source.markdown, text)
        let columns = try XCTUnwrap(grid.controls.arrangedSubviews.compactMap { $0 as? NSStepper }.first)
        for width in [1, 2] {
            columns.integerValue = width
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(columns.action), to: columns.target, from: columns))
            XCTAssertEqual(grid.source.alignment.count, width)
        }
        XCTAssertEqual(grid.source.markdown, text)
    }

    func testMermaidTemplatesAndFenceHandling() throws {
        _ = NSApplication.shared
        for key in ["Flowchart", "Sequence", "State"] {
            let source = insertString(key + " Example")
            let markdown = try XCTUnwrap(MarkdownInsertDiagram.markdown(source))
            XCTAssertEqual(MarkdownInsertDiagram.selected(markdown), source)
            let preview = MarkdownInsertPreview.diagram(source, appearance: NSApp.effectiveAppearance)
            XCTAssertNotNil(preview.image)
            XCTAssertNil(preview.diagnostic)
        }
        let broken = MarkdownInsertPreview.diagram(
            "flowchart TD\nA --> B\nReview requires two approvals", appearance: NSApp.effectiveAppearance)
        XCTAssertNil(broken.image)
        XCTAssertTrue(broken.diagnostic?.contains("3") == true)
        let styled = MarkdownInsertPreview.diagram(
            "flowchart TD\nA --> B\nstyle B fill:#fff", appearance: NSApp.effectiveAppearance)
        XCTAssertNotNil(styled.image)
        XCTAssertTrue(styled.diagnostic?.contains("3") == true)
        XCTAssertNil(MarkdownInsertDiagram.markdown("graph TD\n```\nOther block"))
    }

    func testImageSheetPreviewsLocalAssetAndReturnsMarkdown() async throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let sheet = InsertSheet(.image, url: examples.appendingPathComponent("Field-Notes.md"), selection: "Trail")
        XCTAssertFalse(sheet.confirm.isEnabled)
        sheet.address.stringValue = "Assets/Trail profile.svg"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sheet.address))
        await sheet.rendering?.value
        XCTAssertNotNil(sheet.preview.image)
        XCTAssertTrue(sheet.confirm.isEnabled)
        sheet.confirm.performClick(nil)
        XCTAssertEqual(sheet.output, "![Trail](Assets/Trail%20profile.svg)")
        sheet.address.stringValue = "https://example.org/remote.png"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sheet.address))
        XCTAssertNil(sheet.preview.image)
        XCTAssertEqual(sheet.hint.stringValue, insertString("Remote images aren’t downloaded for this preview."))
    }

    func testSheetGeometryAndSelection() throws {
        _ = NSApplication.shared
        for kind: MarkdownInsertController.Kind in [.mermaid, .link, .image, .table] {
            let sheet = InsertSheet(kind, url: nil, selection: "A title")
            let root = try XCTUnwrap(sheet.panel.contentView)
            root.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(root.bounds.width, 760)
            XCTAssertGreaterThan(sheet.confirm.bounds.width, 30)
            XCTAssertEqual(sheet.confirm.isEnabled, kind == .mermaid || kind == .table)
            switch kind {
            case .image, .link:
                XCTAssertEqual(sheet.label.stringValue, "A title")
                XCTAssertGreaterThan(sheet.address.bounds.width, 200)
            case .mermaid:
                XCTAssertGreaterThan(sheet.code.bounds.height, 200)
                XCTAssertGreaterThan(sheet.preview.bounds.height, 200)
            case .table:
                XCTAssertEqual(sheet.grid?.firstField?.stringValue, "A title")
            }
        }
    }
}

extension MarkdownInsertTests {
    func testCaretFindsEditableObjectsWithoutSelectingAdjacentProse() {
        let link = "[guide](docs/a.md)"
        let image = "![plan](assets/a.png)"
        let diagram = "```mermaid\nflowchart TD\n  A --> B\n```"
        let table = "| North | South |\n| --- | --- |\n| 1 | 2 |"
        let source = "🦊 \(link) \(image)\n\n\(diagram)\n\n\(table)\n\nPlain\n```text\n[code](example)\n```"
        func match(_ token: String, kind: MarkdownInsertController.Kind) -> String? {
            let text = source as NSString
            let caret = NSRange(location: text.range(of: token).location, length: 0)
            let input = MarkdownWritingInput(source: source, selection: caret)
            return input.enclosingObject(kind).map { text.substring(with: $0) }
        }
        XCTAssertEqual(match("guide", kind: .link), link)
        XCTAssertEqual(match("assets", kind: .image), image)
        XCTAssertEqual(match("A -->", kind: .mermaid), diagram)
        XCTAssertEqual(match("South", kind: .table), table)
        XCTAssertEqual(match("2 |", kind: .table), table)
        XCTAssertNil(match("Plain", kind: .mermaid))
        XCTAssertNil(match("code", kind: .link))
        XCTAssertNil(match("assets", kind: .link))
        XCTAssertEqual(MarkdownWritingChooser.commands(matching: "mer", allowInsert: true).first?.shortcut, "mermaid")
    }

    func testGridTabOrderInBothDirections() throws {
        _ = NSApplication.shared
        let sheet = InsertSheet(.table, url: nil, selection: "")
        let grid = try XCTUnwrap(sheet.grid)
        let first = try XCTUnwrap(grid.firstField)
        let cells = try XCTUnwrap(first.superview).subviews.compactMap { $0 as? NSTextField }
        XCTAssertTrue(sheet.panel.makeFirstResponder(first))
        for index in 0...3 {
            let editor = try XCTUnwrap(cells[index].currentEditor() as? NSTextView)
            XCTAssertTrue(
                grid.control(cells[index], textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
            XCTAssertNotNil(cells[index + 1].currentEditor())
        }
        let editor = try XCTUnwrap(cells[4].currentEditor() as? NSTextView)
        XCTAssertTrue(grid.control(cells[4], textView: editor, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        XCTAssertNotNil(cells[3].currentEditor())
    }
}
