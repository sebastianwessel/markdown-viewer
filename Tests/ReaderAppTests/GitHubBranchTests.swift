import XCTest
@testable import ReaderApp

/// Keep the same wire format for individual refs and matching-ref lookups.
func gitHubBranchResponse(_ branch: String, _ sha: String, type: String = "commit", list: Bool = false) throws -> Data {
    let ref: [String: Any] = ["ref": "refs/heads/" + branch, "object": ["sha": sha, "type": type]]
    if list { return try JSONSerialization.data(withJSONObject: [ref]) }
    return try JSONSerialization.data(withJSONObject: ref)
}

final class GitHubBranchTests: XCTestCase {
    func testRemoteRevisionRequiresExactBranchAndCommit() async throws {
        let branch = "docs/café"
        let head = String(repeating: "a", count: 40)
        func read(_ bytes: Data) async throws -> String {
            let client = GitHubReviewClient(root: URL(fileURLWithPath: "/")) { command in
                guard case .api(let path, nil) = command else {
                    XCTFail("Unexpected command")
                    throw GitHubReviewError.cannotRead
                }
                XCTAssertEqual(path, "repos/editor/docs/git/ref/heads/docs/caf%C3%A9")
                return bytes
            }
            return try await client.remoteRevision(repository: "editor/docs", branch: branch)
        }
        let verified = try await read(gitHubBranchResponse(branch, head))
        XCTAssertEqual(verified, head)
        for bytes in try [
            gitHubBranchResponse("docs/cafe\u{301}", head),
            gitHubBranchResponse("main", head),
            gitHubBranchResponse(branch, head, type: "tree"),
            gitHubBranchResponse(branch, "HEAD"),
            gitHubBranchResponse(branch, String(repeating: "0", count: 40)),
        ] {
            do {
                _ = try await read(bytes)
                XCTFail("Accepted an unverified branch")
            } catch GitHubReviewError.stale {}
        }
        do {
            _ = try await read(Data(#"{"object":{"sha":"\#(head)"}}"#.utf8))
            XCTFail("Accepted a response containing only a commit identifier")
        } catch GitHubReviewError.cannotRead {}
    }
}
