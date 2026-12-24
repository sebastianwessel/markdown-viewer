import XCTest

@testable import ReaderApp

@MainActor
final class ReaderRepositoryStatusTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/Atlas", isDirectory: true)

    func testPublicationOverviewOnlyShowsReadyLocalFilesForThisCheckout() {
        let status = ReaderRepositoryStatus()
        let a = GitChange(root: root, path: "A.md", oldPath: nil, status: .untracked)
        let b = GitChange(root: root, path: "B.md", oldPath: nil, status: .modified)
        let changes = ProjectChanges(markdown: [b, a], other: ["private.txt": .modified])
        status.display(changes, in: root, baseline: .workingTree, loading: false)
        XCTAssertEqual(status.localChanges(in: root), [a, b])
        XCTAssertTrue(status.localChanges(in: root.appendingPathComponent("sibling")).isEmpty)
        status.display(changes, in: root, baseline: .branch("someone"), loading: false)
        XCTAssertTrue(status.localChanges(in: root).isEmpty)
        status.display(changes, in: root, baseline: .workingTree, loading: true)
        XCTAssertTrue(status.localChanges(in: root).isEmpty)
    }

    func testSharedRefreshCannotReplaceAnotherCheckoutOrNewerBaseline() {
        let status = ReaderRepositoryStatus()
        let first = status.beginSharedRefresh(in: root)
        XCTAssertTrue(status.acceptsSharedRefresh(in: root, revision: first))
        XCTAssertFalse(status.acceptsSharedRefresh(in: root.appendingPathComponent("nested"), revision: first))
        let second = status.beginSharedRefresh(in: root)
        XCTAssertFalse(status.acceptsSharedRefresh(in: root, revision: first))
        XCTAssertTrue(status.acceptsSharedRefresh(in: root, revision: second))
        let renamed = GitChange(root: root, path: "deploy.md", oldPath: "rollout.md", status: .renamed)
        status.display(.init(markdown: [renamed], other: [:]), in: root, baseline: .branch("pilot"), loading: false)
        XCTAssertFalse(status.acceptsSharedRefresh(in: root, revision: second))
        XCTAssertEqual(status.change(at: root.appendingPathComponent("rollout.md")), renamed)
        XCTAssertEqual(status.change(at: renamed.url), renamed)
        XCTAssertEqual(status.baseline, .branch("pilot"))
    }

    func testOnlyTheCurrentClickOrReviewIsConsumedOnce() {
        let status = ReaderRepositoryStatus()
        let file = root.appendingPathComponent("deploy.md")
        let other = root.appendingPathComponent("rollback.md")
        status.display(nil, in: root, baseline: .workingTree, loading: true)
        status.deferSelection(at: file)
        XCTAssertNil(status.takeDestination(for: file))
        status.deferSelection(at: other)
        status.display(.init(markdown: [], other: [:]), in: root, baseline: .workingTree, loading: false)
        guard case .sidebar(let selected) = status.takeDestination(for: other) else { return XCTFail() }
        XCTAssertEqual(selected, other)
        XCTAssertNil(status.takeDestination(for: other))
        status.deferReview(at: file)
        status.deferSelection(at: other)
        guard case .review(let reviewed, nil) = status.takeDestination(for: file) else { return XCTFail() }
        XCTAssertEqual(reviewed, file)
        XCTAssertNil(status.takeDestination(for: other))
        status.deferSelection(at: file)
        XCTAssertNil(status.takeDestination(for: other))
        XCTAssertNil(status.takeDestination(for: file))
        status.deferSelection(at: file)
        status.display(nil, in: root, baseline: .workingTree, loading: false)
        XCTAssertEqual(status.phase, .unavailable)
        XCTAssertNil(status.takeDestination(for: file))
    }

    func testCancelledScanCannotPublishOverReplacement() async {
        let status = ReaderRepositoryStatus()
        let completed = expectation(description: "Latest scan delivered")
        status.refresh(
            in: root, scan: { _ in .init(markdown: [], other: [:]) },
            completion: { _ in
                XCTFail("Cancelled status was delivered")
            })
        XCTAssertTrue(status.scanning)
        status.refresh(
            in: root, scan: { _ in .init(markdown: [], other: ["config.yml": .added]) },
            completion: { result in
                XCTAssertFalse(status.scanning)
                XCTAssertEqual(result?.other, ["config.yml": .added])
                completed.fulfill()
            })
        await fulfillment(of: [completed], timeout: 2)
    }
}
