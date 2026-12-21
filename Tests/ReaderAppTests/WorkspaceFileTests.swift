import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class WorkspaceFileTests: XCTestCase {
    func testRenameShowsTheFolderFromTheWorkspaceRoot() {
        let root = URL(fileURLWithPath: "/private/temporary/Atlas")
        for folder in ["Atlas", "Atlas/api", "Atlas/operations/archive"] {
            let file = root.deletingLastPathComponent().appendingPathComponent(folder + "/README.md")
            XCTAssertEqual(WorkspaceFileActions.folderLabel(for: file, in: root), folder)
        }
    }

    private let bytes = Data("# Rollout\r\n\r\nKeep café open 🎬\r\n".utf8)

    private func fixture() throws -> (URL, URL) {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Original.md")
        try bytes.write(to: url)
        return (folder, url)
    }

    func testRenameRefreshesEveryReaderSelectionAndHistory() async throws {
        let (root, url) = try fixture()
        let sibling = root.appendingPathComponent("Other.md")
        try bytes.write(to: sibling)
        let readers = try (1...3).map { _ in try ReaderWindow(url: url) }
        defer { for reader in readers { reader.close() } }
        let actions = WorkspaceFileActions(writing: WritingSessions()) { readers }
        readers[2].navigate(to: sibling)
        let selection = (readers[0].reader.textView.string as NSString).range(of: "café")
        readers[0].reader.textView.setSelectedRange(selection)
        let target = root.appendingPathComponent("Über uns.md")
        try await actions.apply(WorkspaceFile(url, in: root), renameTo: "Über uns")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        XCTAssertEqual(readers[0].reader.textView.selectedRange(), selection)
        XCTAssertEqual(readers[2].documentURL, sibling)
        readers[2].goBack(nil)
        for reader in readers {
            XCTAssertEqual(reader.documentURL, target)
            XCTAssertEqual(reader.window?.representedURL, target)
            XCTAssertEqual(reader.window?.title, FileManager.default.displayName(atPath: target.path))
            XCTAssertNotNil(reader.sharingPicker)
            XCTAssertFalse(reader.reader.textView.string.isEmpty)
        }
    }

    func testTrashReturnsToPreviousDocumentOrEmptyProjectAndNeverDeletesOnDenial() throws {
        let (root, url) = try fixture()
        let file = try WorkspaceFile(url, in: root)
        XCTAssertThrowsError(try file.perform(renameTo: nil) { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let empty = try ReaderWindow(url: url)
        let other = root.appendingPathComponent("Previous.md")
        try Data("# Previous".utf8).write(to: other)
        let previous = try ReaderWindow(url: other)
        defer {
            empty.close()
            previous.close()
        }
        previous.navigate(to: url)
        let trash = root.appendingPathComponent("Mock Trash")
        XCTAssertNil(try file.perform(renameTo: nil) { try FileManager.default.moveItem(at: $0, to: trash) })
        for reader in [empty, previous] { reader.fileMoved(from: url, to: nil) }
        XCTAssertEqual(try Data(contentsOf: trash), bytes)
        XCTAssertNil(empty.documentURL)
        XCTAssertNil(empty.window?.representedURL)
        XCTAssertNil(empty.sharingPicker)
        XCTAssertEqual(empty.window?.toolbar?.identifier, "DocumentationProject")
        XCTAssertTrue(empty.window?.firstResponder is NSOutlineView)
        empty.navigate(to: other)
        XCTAssertEqual(empty.window?.toolbar?.identifier, "DocumentationReader")
        XCTAssertFalse(empty.reader.textView.string.contains("Rollout"))
        XCTAssertEqual(previous.documentURL, other)
        XCTAssertEqual(previous.window?.representedURL, other)
        previous.goForward(nil)
        XCTAssertEqual(previous.documentURL, other)
    }

    func testRejectsChangedFilesBeforeAndDuringConfirmation() throws {
        let (root, url) = try fixture()
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let file = try WorkspaceFile(url, in: root)
        try reader.checkMove(file)
        try bytes.write(to: url, options: .atomic)
        XCTAssertThrowsError(try reader.checkMove(WorkspaceFile(url, in: root)))
        XCTAssertThrowsError(try file.perform(renameTo: nil) { _ in XCTFail("Trashed replacement") })
        XCTAssertThrowsError(try file.perform(renameTo: "Replacement.md"))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testRejectsEscapesAndOverwritesAndAllowsCaseRename() throws {
        let (root, url) = try fixture()
        let file = try WorkspaceFile(url, in: root)
        let link = root.appendingPathComponent("Link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertThrowsError(try WorkspaceFile(link, in: root))
        XCTAssertThrowsError(try WorkspaceFile(url, in: root.appendingPathComponent("Other")))
        for invalid in [
            "", " ", ".hidden", "../outside.md", "bad:name", "bad\nname", "script.sh",
            String(repeating: "a", count: 260),
        ] {
            XCTAssertThrowsError(try file.destination(named: invalid), invalid)
        }
        let other = root.appendingPathComponent("Other.md")
        try Data("keep".utf8).write(to: other)
        XCTAssertThrowsError(try file.perform(renameTo: "Other"))
        XCTAssertThrowsError(try file.perform(renameTo: "Link.md"))
        XCTAssertEqual(try Data(contentsOf: other), Data("keep".utf8))
        XCTAssertEqual(try file.perform(renameTo: "Original"), url)
        let changed = try XCTUnwrap(file.perform(renameTo: "original.md"))
        XCTAssertEqual(try Data(contentsOf: changed), bytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).contains("original.md"))
    }

    func testEditingAndPendingSavesBlockMovesUntilReleased() async throws {
        let (root, url) = try fixture()
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let sessions = WritingSessions()
        let actions = WorkspaceFileActions(writing: sessions) { [reader] }
        let file = try WorkspaceFile(url, in: root)
        try await sessions.reserveFiles([try file.destination(named: "Other")]) {
            do {
                try await actions.apply(file, renameTo: "Other")
                XCTFail("Renamed to a pending save destination")
            } catch WorkspaceFile.Failure.busy {}
        }
        XCTAssertFalse(actions.isMoving)
        sessions.show(try MarkdownDraft(contentsOf: url), owner: reader)
        do {
            try await actions.apply(file, renameTo: "Other")
            XCTFail("Renamed a file being edited")
        } catch WorkspaceFile.Failure.busy {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
}
