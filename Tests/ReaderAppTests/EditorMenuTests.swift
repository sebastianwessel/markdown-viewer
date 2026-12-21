import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class EditorMenuTests: XCTestCase {
    func testChooserAndExplicitEditorSurviveMissingRegistrationsWithoutListingTheReader() throws {
        _ = NSApplication.shared
        let menu = NSMenu()
        let editor = EditorMenu(file: URL(fileURLWithPath: "/sample-docs/Guide.md"))
        let other = URL(fileURLWithPath: "/sample-apps/Editor.app")
        let reader = Bundle.main.bundleURL
        editor.populate(menu, candidates: [reader, other], preferred: reader)
        XCTAssertEqual(menu.items.map(\.title), [localized("Choose Editor…")])

        editor.populate(menu, candidates: [reader, other, other], preferred: other)
        let first = try XCTUnwrap(menu.items.first)
        XCTAssertEqual(first.representedObject as? URL, other)
        XCTAssertEqual(first.state, .on)
        XCTAssertEqual(first.toolTip, other.path)
        XCTAssertNotNil(menu.items.last?.image)
        XCTAssertEqual(menu.numberOfItems, 3)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertEqual(menu.items.last?.title, localized("Choose Editor…"))
    }

    func testTextEditIsOnlySuggestedForTypesItEdits() throws {
        _ = NSApplication.shared
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            throw XCTSkip("Requires Launch Services with TextEdit registered")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let alias = root.appendingPathComponent("Preferred.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: app)
        let menu = NSMenu()
        for ext in ["txt", "png"] {
            let file = root.appendingPathComponent("Document.\(ext)")
            try Data().write(to: file)
            EditorMenu(file: file).populate(menu, candidates: [app], preferred: nil)
            XCTAssertEqual(menu.items.compactMap { $0.representedObject as? URL }, ext == "txt" ? [app] : [])
            EditorMenu(file: file).populate(menu, candidates: [app, alias], preferred: alias)
            XCTAssertEqual(menu.items.compactMap { $0.representedObject as? URL }, [alias])
        }
    }
}
