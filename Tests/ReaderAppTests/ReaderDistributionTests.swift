import XCTest

@testable import ReaderApp

final class ReaderDistributionTests: XCTestCase {
    func testPackageControlsExternalTools() {
        XCTAssertTrue(ReaderDistribution.direct.supportsExternalTools)
        XCTAssertFalse(ReaderDistribution.appStore.supportsExternalTools)
        #if APP_STORE
            XCTAssertEqual(ReaderDistribution.current, .appStore)
        #else
            XCTAssertEqual(ReaderDistribution.current, .direct)
        #endif
    }

    @MainActor
    func testFileRootDoesNotExpandToRepositoryInSandbox() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("docs", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("Guide.md")
        #if APP_STORE
            XCTAssertEqual(ReaderWindow.inferredRoot(for: file).path, folder.path)
        #else
            XCTAssertEqual(ReaderWindow.inferredRoot(for: file).path, root.path)
        #endif
    }
}
