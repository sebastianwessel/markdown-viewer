import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class ContentsSidebarTests: XCTestCase {
    func testOutlineUpdatesAreSilentAndReturnRevisitsTheSelectedHeading() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        try reader.showDocument("# First\n\n## Repeat\n\n## Repeat", at: URL(fileURLWithPath: "/sample.md"))
        let sidebar = ContentsSidebar()
        let root = sidebar.view
        let table = try XCTUnwrap(root.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        let headings = reader.headings
        XCTAssertEqual(headings.count, 3)
        var navigation: [String] = []
        sidebar.navigate = { navigation.append($0) }
        sidebar.update(headings, selected: headings[2].id)
        sidebar.update(headings, selected: headings[1].id)
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertTrue(navigation.isEmpty)

        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: "\r", charactersIgnoringModifiers: "\r",
                                                   isARepeat: false, keyCode: 36))
        table.keyDown(with: enter)
        XCTAssertEqual(navigation, [headings[1].id])

        sidebar.update([], status: localized("comparison.loading"))
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertEqual(navigation, [headings[1].id])
        XCTAssertTrue(root.subviews.compactMap { $0 as? NSTextField }.contains {
            !$0.isHidden && $0.stringValue == localized("comparison.loading")
        })
    }
}
