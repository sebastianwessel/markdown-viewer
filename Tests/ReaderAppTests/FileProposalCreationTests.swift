#if !APP_STORE
    import XCTest
    @testable import ReaderApp

    final class FileProposalCreationTests: XCTestCase {
        func testCreatesOnlyReviewedFileFromVerifiedBase() async throws {
            let base = String(repeating: "a", count: 40)
            let blob = String(repeating: "b", count: 40)
            let tree = String(repeating: "c", count: 40)
            let commit = String(repeating: "d", count: 40)
            var requests: [(String, [String: Any])] = []
            let client = GitHubReviewClient(root: URL(fileURLWithPath: "/")) { command in
                switch command {
                case .git(let args):
                    return Data((args.first == "config" ? "git@github.com:editor/docs.git" : base).utf8)
                case .api(let path, let input):
                    if let input {
                        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String: Any])
                        requests.append((path, body))
                        let response: String
                        if path.hasSuffix("/git/blobs") {
                            response = "{\"sha\":\"\(blob)\"}"
                        } else if path.hasSuffix("/git/trees") {
                            response = "{\"sha\":\"\(tree)\"}"
                        } else if path.hasSuffix("/git/commits") {
                            response = "{\"sha\":\"\(commit)\"}"
                        } else if path.hasSuffix("/git/refs") {
                            return try gitHubBranchResponse("markdown-viewer/test", commit)
                        } else {
                            response =
                                "{\"number\":5,\"state\":\"open\",\"title\":\"Docs\",\"head\":{\"ref\":\"markdown-viewer/test\",\"sha\":\"\(commit)\",\"repo\":{\"full_name\":\"Editor/docs\"}},\"base\":{\"ref\":\"main\",\"sha\":\"\(base)\",\"repo\":{\"full_name\":\"Editor/docs\"}}}"
                        }
                        return Data(response.utf8)
                    }
                    if path == "user" { return Data("{\"login\":\"editor\"}".utf8) }
                    if path.contains("/git/ref/") { return try gitHubBranchResponse("main", base) }
                    return Data("{\"tree\":{\"sha\":\"\(tree)\"}}".utf8)
                }
            }
            let proposal = FileProposal(
                repository: "editor/docs", branch: "main", path: "docs/New.md", markdown: "# Hi 🐈\n",
                url: URL(string: "https://github.com/editor/docs/new/main")!, baseCommit: base)
            let url = try await client.createFileProposal(proposal, branch: "markdown-viewer/test", login: "editor")
            XCTAssertEqual(url.absoluteString, "https://github.com/editor/docs/pull/5")
            XCTAssertEqual(requests.count, 5)
            XCTAssertEqual(requests[0].1["content"] as? String, Data(proposal.markdown.utf8).base64EncodedString())
            let entries = try XCTUnwrap(requests[1].1["tree"] as? [[String: String]])
            XCTAssertEqual(requests[1].1["base_tree"] as? String, tree)
            XCTAssertEqual(entries.count, 1)
            XCTAssertEqual(entries[0]["path"], proposal.path)
            XCTAssertEqual(entries[0]["sha"], blob)
            XCTAssertEqual(requests[2].1["parents"] as? [String], [base])
            XCTAssertEqual(requests[4].1["base"] as? String, "main")
        }
        func testUncertainRefReportsBranchAndDoesNotCreatePull() async throws {
            try await assertUncertainRef(response: nil)
            let wrongRef = try gitHubBranchResponse("markdown-viewer/another", String(repeating: "a", count: 40))
            try await assertUncertainRef(response: wrongRef)
        }

        private func assertUncertainRef(response: Data?) async throws {
            let sha = String(repeating: "a", count: 40)
            var paths: [String] = []
            let client = GitHubReviewClient(root: URL(fileURLWithPath: "/")) { command in
                switch command {
                case .git(let args):
                    if args.first == "config" { return Data("git@github.com:editor/docs.git".utf8) }
                    return Data(sha.utf8)
                case .api(let path, let input):
                    if input != nil {
                        paths.append(path)
                        if path.hasSuffix("/git/refs") {
                            guard let response else { throw GitHubReviewError.uncertain }
                            return response
                        }
                        return Data("{\"sha\":\"\(sha)\"}".utf8)
                    }
                    if path == "user" { return Data("{\"login\":\"editor\"}".utf8) }
                    if path.contains("/git/ref/") { return try gitHubBranchResponse("main", sha) }
                    return Data("{\"tree\":{\"sha\":\"\(sha)\"}}".utf8)
                }
            }
            let proposal = FileProposal(
                repository: "editor/docs", branch: "main", path: "New.md", markdown: "# Hi",
                url: URL(string: "https://github.com/editor/docs/new/main")!, baseCommit: sha)
            do {
                _ = try await client.createFileProposal(proposal, branch: "markdown-viewer/test", login: "editor")
                XCTFail("Expected uncertain result")
            } catch let failure as GitHubReviewClient.ProposalCreationFailure {
                XCTAssertEqual(failure.branch, "markdown-viewer/test")
            }
            XCTAssertEqual(paths.count, 4)
            XCTAssertFalse(paths.contains { $0.hasSuffix("/pulls") })
        }
    }
#endif
