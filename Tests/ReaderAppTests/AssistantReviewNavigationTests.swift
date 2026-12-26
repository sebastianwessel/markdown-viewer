import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantReviewNavigationTests: XCTestCase {
    func testIdenticalVisibleExcerptsRemainBoundToTheirFileRangeAndRevision() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("Origin.md")
        let panel = AssistantPanel(document: document)
        let navigation = AssistantReviewNavigation(panel: panel, document: document)
        defer {
            navigation.close()
            panel.close()
        }
        let visible = "Wait 30 s."
        func select(_ folder: String, _ text: String, offset: Int) throws -> AssistantMemory.Key {
            let directory = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("Guide.md")
            let bytes = Data(text.utf8)
            try bytes.write(to: file)
            let passage = AssistantPassage(
                url: file, bytes: bytes, range: NSRange(location: offset, length: visible.utf16.count))
            let project = try XCTUnwrap(AssistantProject(passages: [passage]))
            navigation.detach()
            navigation.activate(
                scope: .project, provider: .onDevice, project: project, source: project.source,
                isCurrent: project.current, configure: { _ in })
            return try XCTUnwrap(navigation.memoryKey)
        }

        let source = visible + "\n" + visible
        let original = try select("one", source, offset: 0)
        XCTAssertNotEqual(original, try select("two", source, offset: 0))
        XCTAssertNotEqual(original, try select("one", source, offset: visible.utf16.count + 1))
        XCTAssertNotEqual(original, try select("one", source + "\nRevised", offset: 0))
        XCTAssertEqual(original, try select("one", source, offset: 0))
    }
}
