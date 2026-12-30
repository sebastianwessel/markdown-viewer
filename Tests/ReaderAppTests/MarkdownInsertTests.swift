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

    func testShortTableRowReopensAndLongRowDoesNot() throws {
        let table = try XCTUnwrap(MarkdownInsertTable.selected("| A | B |\n| - | - |\n| 1 |\n| 2 | 3 |"))
        XCTAssertEqual(table.cells, [["A", "B"], ["1", ""], ["2", "3"]])
        XCTAssertNil(MarkdownInsertTable.selected("| A | B |\n| - | - |\n| 1 | 2 | 3 |"))
        XCTAssertNil(MarkdownInsertTable.selected("| A |\n| - | - |\n| 1 | 2 |"))
    }

    func testTableReflectsAlignmentInExistingAndAddedCells() throws {
        _ = NSApplication.shared
        let text = "| Name | Score |\n| :---: | ---: |\n| A | 8 |"
        let grid = InsertTableGrid(table: MarkdownInsertTable.selected(text), selection: text)
        let canvas = try XCTUnwrap(grid.firstField?.superview)
        var cells: [NSTextField] { canvas.subviews.compactMap { $0 as? NSTextField } }
        XCTAssertEqual(cells.map(\.alignment), [.center, .right, .center, .right])
        let choice = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSPopUpButton }.last)
        choice.selectItem(at: 1)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(choice.action), to: choice.target, from: choice))
        let rows = try XCTUnwrap(grid.controls.arrangedSubviews.compactMap { $0 as? NSStepper }.last)
        rows.integerValue += 1
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rows.action), to: rows.target, from: rows))
        XCTAssertEqual(cells.map(\.alignment), [.center, .left, .center, .left, .center, .left])
        XCTAssertEqual(grid.source.alignment, [2, 1])
        XCTAssertEqual(grid.source.cells[1], ["A", "8"])
    }

    func testShrinkingTableWarnsOnlyForFilledCellsAndRestoresThem() async throws {
        _ = NSApplication.shared
        let text = "| Name | Score |\n| :---: | ---: |\n| A | 8 |"
        let sheet = InsertSheet(.table, url: nil, selection: text, available: NSSize(width: 520, height: 340))
        defer { sheet.panel.orderOut(nil) }
        let grid = try XCTUnwrap(sheet.grid)
        let steppers = grid.controls.arrangedSubviews.compactMap { $0 as? NSStepper }
        let columns = try XCTUnwrap(steppers.first)
        let rows = try XCTUnwrap(steppers.last)
        func resize(_ stepper: NSStepper, to value: Int, removesContent: Bool) throws {
            stepper.integerValue = value
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(stepper.action), to: stepper.target, from: stepper))
            XCTAssertEqual(sheet.confirm.hasDestructiveAction, removesContent)
            let tint = sheet.confirm.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            XCTAssertEqual(tint == .systemRed, removesContent)
            XCTAssertEqual(sheet.warningIcon.isHidden, !removesContent)
            XCTAssertEqual(sheet.confirm.title, insertString(removesContent ? "Remove Cells" : "Apply"))
            XCTAssertEqual(
                sheet.hint.stringValue,
                insertString(
                    removesContent ? "Expand the table to keep hidden text." : "Tab for next cell · ⌘↩ to finish"))
        }
        try resize(rows, to: 2, removesContent: false)
        try resize(rows, to: 1, removesContent: false)
        try resize(columns, to: 1, removesContent: true)
        try await captureExploreWindow(sheet.panel, named: "insert-table-shrink")
        sheet.panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(sheet.warningIcon.visibleRect.isEmpty)
        XCTAssertGreaterThanOrEqual(sheet.confirm.bounds.width, sheet.confirm.intrinsicContentSize.width)
        try resize(rows, to: 0, removesContent: true)
        try resize(columns, to: 2, removesContent: true)
        try resize(rows, to: 1, removesContent: false)
        sheet.confirm.performClick(nil)
        XCTAssertEqual(sheet.output, text)
    }

    func testRejectedFileClearsPreviousAddressAndPreviewAndAllowsRecovery() async throws {
        _ = NSApplication.shared
        let document = URL(fileURLWithPath: "/docs/page.md")
        for kind in [MarkdownInsertController.Kind.link, .image] {
            let sheet = InsertSheet(kind, url: document, selection: "A", available: NSSize(width: 520, height: 340))
            defer { sheet.panel.orderOut(nil) }
            let local = document.deletingLastPathComponent().appendingPathComponent(kind == .image ? "a.png" : "a.md")
            sheet.selectFile(local)
            XCTAssertTrue(sheet.confirm.isEnabled)
            sheet.preview.image = NSImage(size: NSSize(width: 1, height: 1))
            let rendering = sheet.rendering
            sheet.selectFile(URL(fileURLWithPath: "/outside/file"))
            await rendering?.value
            XCTAssertTrue(sheet.address.stringValue.isEmpty)
            XCTAssertFalse(sheet.confirm.isEnabled)
            XCTAssertNil(sheet.preview.image)
            XCTAssertEqual(sheet.hint.stringValue, insertString("Choose a file inside the document folder."))
            XCTAssertEqual(sheet.hint.toolTip, sheet.hint.stringValue)
            try await captureExploreWindow(sheet.panel, named: "insert-\(kind.rawValue)-rejected")
            let root = try XCTUnwrap(sheet.panel.contentView)
            root.layoutSubtreeIfNeeded()
            let hint = sheet.hint.convert(sheet.hint.bounds, to: root)
            XCTAssertTrue(root.bounds.contains(hint))
            let confirm = sheet.confirm.convert(sheet.confirm.bounds, to: root)
            XCTAssertFalse(hint.intersects(confirm))
            XCTAssertEqual(hint.midY, confirm.midY, accuracy: 1)
            sheet.selectFile(local)
            XCTAssertEqual(sheet.address.stringValue, local.lastPathComponent)
            XCTAssertTrue(sheet.confirm.isEnabled)
            sheet.rendering?.cancel()
        }
    }

    func testLinkFeedbackOnlyRepeatsTheAddressWhenEncodingChangesIt() {
        _ = NSApplication.shared
        let sheet = InsertSheet(.link, url: nil, selection: "[Search](api/search.md)")
        XCTAssertEqual(sheet.hint.stringValue, insertString("Path relative to this document."))
        for (input, message) in [("a b.md", "a%20b.md"), ("#intro", ""), ("https://example.org", "")] {
            sheet.address.stringValue = input
            sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sheet.address))
            XCTAssertEqual(sheet.hint.stringValue, message)
            XCTAssertTrue(sheet.confirm.isEnabled)
        }
    }

    func testMermaidTemplatesAndFenceHandling() throws {
        _ = NSApplication.shared
        for key in ["Flowchart", "Sequence", "State"] {
            let source = insertString(key + " Example")
            let markdown = try XCTUnwrap(MarkdownInsertDiagram.markdown(source))
            XCTAssertEqual(EditableFence(markdown)?.body, source)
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

    func testDiagramPreviewFollowsAppearanceWithoutChangingSource() async throws {
        _ = NSApplication.shared
        let sheet = InsertSheet(.mermaid, url: nil, selection: "flowchart LR\nA --> B")
        defer { sheet.panel.orderOut(nil) }
        let source = sheet.code.string
        sheet.panel.appearance = NSAppearance(named: .aqua)
        sheet.panel.orderFront(nil)
        await sheet.rendering?.value
        let light = try XCTUnwrap(sheet.preview.image?.tiffRepresentation)
        sheet.panel.appearance = NSAppearance(named: .darkAqua)
        sheet.panel.displayIfNeeded()
        await sheet.rendering?.value
        let dark = try XCTUnwrap(sheet.preview.image?.tiffRepresentation)
        XCTAssertNotEqual(light, dark)
        XCTAssertEqual(sheet.code.string, source)
        XCTAssertTrue(sheet.warningIcon.isHidden)
        try await captureExploreWindow(sheet.panel, named: "insert-diagram-appearance")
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
        XCTAssertNotNil(sheet.preview.superview)
        defer { sheet.panel.orderOut(nil) }
        try await captureExploreWindow(sheet.panel, named: "insert-image-preview")
        XCTAssertTrue(sheet.confirm.isEnabled)
        sheet.confirm.performClick(nil)
        XCTAssertEqual(sheet.output, "![Trail](Assets/Trail%20profile.svg)")
        sheet.address.stringValue = "https://example.org/remote.png"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sheet.address))
        XCTAssertNil(sheet.preview.image)
        XCTAssertEqual(sheet.hint.stringValue, insertString("Remote images aren’t downloaded for this preview."))
    }

    private func checkDiagramSplit(_ sheet: InsertSheet, in root: NSView) throws {
        let scroll = try XCTUnwrap(sheet.code.enclosingScrollView)
        let editor = scroll.convert(scroll.bounds, to: root)
        let preview = sheet.preview.convert(sheet.preview.bounds, to: root)
        XCTAssertFalse(scroll.documentVisibleRect.isEmpty)
        XCTAssertTrue(root.bounds.contains(editor))
        XCTAssertTrue(root.bounds.contains(preview))
        XCTAssertFalse(editor.intersects(preview))
        XCTAssertEqual(editor.width, preview.width, accuracy: 1)
        XCTAssertEqual(editor.height, preview.height, accuracy: 1)
    }

    func testNarrowEditorKeepsInsertionControlsAndConfirmationVisible() async throws {
        _ = NSApplication.shared
        let available = NSSize(width: 520, height: 340)
        for kind in [MarkdownInsertController.Kind.link, .image, .table, .mermaid, .codeBlock] {
            let sheet = InsertSheet(kind, url: nil, selection: "", available: available)
            defer { sheet.panel.orderOut(nil) }
            await sheet.rendering?.value
            try await captureExploreWindow(sheet.panel, named: "insert-\(kind)-compact")
            let root = try XCTUnwrap(sheet.panel.contentView)
            root.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(root.bounds.width, available.width)
            XCTAssertLessThanOrEqual(root.bounds.height, available.height)
            XCTAssertTrue(root.bounds.contains(sheet.confirm.convert(sheet.confirm.bounds, to: root)))
            XCTAssertGreaterThanOrEqual(sheet.confirm.bounds.width, sheet.confirm.intrinsicContentSize.width)
            switch kind {
            case .link, .image:
                XCTAssertNil(sheet.preview.superview, "An unsaved document cannot preview local images.")
                let end = sheet.address.convert(sheet.address.bounds, to: root)
                XCTAssertTrue(root.bounds.contains(end))
                let row = try XCTUnwrap(sheet.address.superview as? NSStackView)
                let browse = try XCTUnwrap(row.arrangedSubviews.last as? NSButton)
                XCTAssertEqual(row.bounds.width, sheet.label.bounds.width, accuracy: 1)
                XCTAssertFalse(sheet.address.frame.intersects(browse.frame))
                XCTAssertGreaterThanOrEqual(browse.bounds.width, browse.intrinsicContentSize.width)
                XCTAssertGreaterThanOrEqual(end.width, sheet.address.intrinsicContentSize.width)
                let label = sheet.label.convert(sheet.label.bounds, to: root)
                if row.userInterfaceLayoutDirection == .rightToLeft {
                    XCTAssertEqual(label.maxX, end.maxX, accuracy: 1)
                    XCTAssertLessThanOrEqual(browse.frame.maxX, sheet.address.frame.minX)
                } else {
                    XCTAssertEqual(label.minX, end.minX, accuracy: 1)
                    XCTAssertLessThanOrEqual(sheet.address.frame.maxX, browse.frame.minX)
                }
            case .table:
                let grid = try XCTUnwrap(sheet.grid)
                let fields = try XCTUnwrap(grid.firstField?.superview).subviews.compactMap { $0 as? NSTextField }
                XCTAssertEqual(fields.count, 9)
                XCTAssertLessThanOrEqual(fields[2].frame.maxX, grid.scroll.contentSize.width)
            case .codeBlock:
                let field = try XCTUnwrap(sheet.code.enclosingScrollView)
                let form = try XCTUnwrap(field.superview as? NSStackView)
                XCTAssertEqual(field.bounds.width, form.bounds.width - form.edgeInsets.left - form.edgeInsets.right)
                XCTAssertNil(sheet.preview.superview)
            case .mermaid:
                try checkDiagramSplit(sheet, in: root)
            }
        }
    }

    func testSheetGeometryAndSelection() async throws {
        _ = NSApplication.shared
        for kind: MarkdownInsertController.Kind in [.mermaid, .link, .image, .table, .codeBlock] {
            let sheet = InsertSheet(kind, url: nil, selection: "A title")
            await sheet.rendering?.value
            let root = try XCTUnwrap(sheet.panel.contentView)
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(root.bounds.contains(sheet.confirm.convert(sheet.confirm.bounds, to: root)))
            XCTAssertGreaterThanOrEqual(sheet.confirm.bounds.width, sheet.confirm.intrinsicContentSize.width)
            XCTAssertEqual(sheet.confirm.isEnabled, kind == .mermaid || kind == .table || kind == .codeBlock)
            switch kind {
            case .image, .link:
                XCTAssertEqual(sheet.label.stringValue, "A title")
                XCTAssertGreaterThanOrEqual(sheet.address.bounds.width, sheet.address.intrinsicContentSize.width)
                XCTAssertGreaterThanOrEqual(sheet.label.bounds.width, sheet.label.intrinsicContentSize.width)
            case .codeBlock:
                let field = try XCTUnwrap(sheet.code.enclosingScrollView)
                let form = try XCTUnwrap(field.superview as? NSStackView)
                XCTAssertEqual(field.bounds.width, form.bounds.width - form.edgeInsets.left - form.edgeInsets.right)
                XCTAssertNil(sheet.preview.superview)
            case .mermaid:
                try checkDiagramSplit(sheet, in: root)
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

    func testAddingTableCellsRevealsNewContentWithoutLosingPosition() async throws {
        _ = NSApplication.shared
        for style in [NSScroller.Style.legacy, .overlay] {
            for width: CGFloat in [520, 1024] {
                try await exerciseTableResize(style: style, width: width)
            }
        }
    }

    private func exerciseTableResize(style: NSScroller.Style, width: CGFloat) async throws {
        let sheet = InsertSheet(.table, url: nil, selection: "", available: NSSize(width: width, height: 340))
        defer { sheet.panel.orderOut(nil) }
        let grid = try XCTUnwrap(sheet.grid)
        grid.scroll.scrollerStyle = style
        grid.firstField?.stringValue = "Interval"
        sheet.panel.makeKeyAndOrderFront(nil)
        sheet.panel.contentView?.layoutSubtreeIfNeeded()
        let canvas = try XCTUnwrap(grid.firstField?.superview)
        let steppers = grid.controls.arrangedSubviews.compactMap { $0 as? NSStepper }
        let columns = try XCTUnwrap(steppers.first)
        let rows = try XCTUnwrap(steppers.last)
        func grow(_ stepper: NSStepper, to count: Int) throws {
            stepper.integerValue = count
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(stepper.action), to: stepper.target, from: stepper))
            sheet.panel.contentView?.layoutSubtreeIfNeeded()
        }
        try grow(columns, to: 5)
        let lastHeader = try XCTUnwrap(
            canvas.subviews.compactMap { $0 as? NSTextField }.first {
                $0.placeholderString == String(format: insertString("Header %ld"), 5)
            })
        XCTAssertTrue(canvas.visibleRect.contains(lastHeader.frame))
        XCTAssertTrue(canvas.bounds.contains(lastHeader.frame))
        for menu in canvas.subviews.compactMap({ $0 as? NSPopUpButton }) where menu.frame.intersects(canvas.visibleRect)
        {
            XCTAssertTrue(canvas.visibleRect.contains(menu.frame))
        }
        lastHeader.stringValue = "Notes"
        let suffix = (style == .legacy ? "-legacy" : "") + (width == 520 ? "" : "-wide")
        try await captureExploreWindow(sheet.panel, named: "insert-table-column" + suffix)
        let x = canvas.visibleRect.minX
        try grow(rows, to: 8)
        let lastCell = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextField }.last)
        XCTAssertTrue(canvas.visibleRect.contains(lastCell.frame))
        XCTAssertEqual(canvas.visibleRect.minX, x)
        lastCell.stringValue = "Check access"
        let y = canvas.visibleRect.minY
        try grow(columns, to: 6)
        XCTAssertEqual(canvas.visibleRect.minY, y)
        XCTAssertTrue(canvas.visibleRect.contains(lastCell.frame))
        XCTAssertEqual(grid.source.cells[0][0], "Interval")
        XCTAssertEqual(grid.source.cells[0][4], "Notes")
        XCTAssertEqual(grid.source.cells[8][4], "Check access")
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

extension MarkdownInsertTests {
    func testEditPartOfALinkPreservesTargetAndTitle() throws {
        let link = #"[A \[guide\] 🐈](docs/start(v2).md#intro 'Read this')"#
        let source = "🦊 | \(link) | [next](b.md) |"
        for text in ["guide", "🐈", "docs/start(v2).md", "Read this", link] {
            let input = MarkdownWritingInput(source: source, selection: (source as NSString).range(of: text))
            XCTAssertEqual(input.enclosingObject(.link), (source as NSString).range(of: link))
        }
        let sheet = InsertSheet(.link, url: nil, selection: link)
        XCTAssertEqual(sheet.address.stringValue, "docs/start(v2).md#intro")
        XCTAssertEqual(sheet.linkTitle.stringValue, "Read this")
        XCTAssertGreaterThanOrEqual(sheet.linkTitle.bounds.width, sheet.linkTitle.intrinsicContentSize.width)
        sheet.label.stringValue = "Guide | Setup"
        sheet.confirm.performClick(nil)
        XCTAssertEqual(sheet.output, #"[Guide \| Setup](docs/start(v2).md#intro 'Read this')"#)
        let selection = (source as NSString).range(of: "guide\\] 🐈](docs/start(v2).md#intro 'Read this') | [next")
        XCTAssertNotEqual(selection.location, NSNotFound)
        XCTAssertNil(MarkdownWritingInput(source: source, selection: selection).enclosingObject(.link))
    }

    func testBalancedPathsAndImageTitleRoundTrip() throws {
        var link = try XCTUnwrap(MarkdownInsertLink.selected(#"[A \*literal\*](a.md)"#, image: false))
        link.label += "!"
        XCTAssertEqual(link.markdown, #"[A \*literal\*!](a.md)"#)
        let source = #"![Map](<assets/Route (3).png> "A \"walk\"")"#
        var image = try XCTUnwrap(MarkdownInsertLink.selected(source, image: true))
        XCTAssertEqual(image.address, "assets/Route (3).png")
        XCTAssertEqual(image.title, #"A "walk""#)
        XCTAssertEqual(image.markdown, source)
        image.title = "Evening"
        XCTAssertEqual(image.markdown, #"![Map](<assets/Route (3).png> "Evening")"#)
        image.title = ""
        image.address = "other.png"
        XCTAssertEqual(image.markdown, "![Map](other.png)")
        for invalid in ["[a](b(c)", "[a](b 'title)", "[a](javascript:alert(1))", "[a](<x)", "[a](b) tail"] {
            XCTAssertNil(MarkdownInsertLink.selected(invalid, image: false), invalid)
        }
    }
}

extension MarkdownInsertTests {
    func testMalformedLinksDoNotRescanTheLineForEachOpening() {
        let line = String(repeating: "[x](", count: 10_000)
        let caret = NSRange(location: line.utf16.count - 1, length: 0)
        XCTAssertNil(MarkdownWritingInput(source: line, selection: caret).enclosingObject(.link))
    }

    func testEditAnInlineLinkFromItsLabelAndUndoInBothModes() async throws {
        _ = NSApplication.shared
        let source = #"🦊 [Read me](doc(1).md 'Welcome') and [Next](other.md)"#
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data(source.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: owner)
        let host = try XCTUnwrap(writer.host)
        let view = writer.editor
        func fields(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(fields) }
        for mode in 0...1 {
            if mode == 1 { writer.toggleSource(nil) }
            host.makeFirstResponder(view)
            view.setSelectedRange((source as NSString).range(of: "Read"))
            view.breakUndoCoalescing()
            writer.insert(.link)
            let panel = try XCTUnwrap(host.attachedSheet)
            let items = fields(try XCTUnwrap(panel.contentView))
            let label = try XCTUnwrap(items.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Read me" })
            label.stringValue = "Guide"
            let button = try XCTUnwrap(items.compactMap { $0 as? NSButton }.first { $0.title == insertString("Apply") })
            button.performClick(nil)
            for _ in 0..<100 where host.attachedSheet != nil || view.string == source {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(view.string, source.replacingOccurrences(of: "Read me", with: "Guide"))
            view.undoManager?.undo()
            XCTAssertEqual(view.string, source)
        }
    }
}
