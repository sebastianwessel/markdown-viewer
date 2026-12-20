import Foundation
import XCTest

@testable import ReaderApp

final class PullRequestWorkspaceTests: XCTestCase {
    private final class Checkout {
        var branch: String? = "refs/heads/topic"
        var remoteHead: String? = "refs/remotes/origin/main"
        var localBase = "base"
        var remoteCommit = "head"
        var state = "open"
        var repository = "editor/docs"
        var forcePush = false
        var requests: [String] = []
        var comments: [[String: Any]] = []

        func client() -> GitHubReviewClient {
            GitHubReviewClient(root: URL(fileURLWithPath: "/"), run: run)
        }

        func run(_ command: GitHubReviewClient.Command) throws -> Data {
            switch command {
            case .git(let args):
                switch args.first {
                case "config": return Data("git@github.com:editor/docs.git\n".utf8)
                case "rev-parse": return Data((args.last == "HEAD^{commit}" ? "head" : localBase).utf8)
                case "check-ref-format": return Data()
                case "symbolic-ref":
                    guard let ref = args.last == "HEAD" ? branch : remoteHead else {
                        throw GitHubReviewError.cannotRead
                    }
                    return Data(ref.utf8)
                default: XCTFail("Unexpected Git command \(args)")
                }
            case .api(let path, let input):
                XCTAssertNil(input)
                requests.append(path)
                switch path {
                case "user": return Data(#"{"login":"alice"}"#.utf8)
                case "repos/editor/docs/pulls/42/comments?per_page=100&page=1":
                    return try JSONSerialization.data(withJSONObject: Array(comments.prefix(100)))
                case "repos/editor/docs/pulls/42/comments?per_page=100&page=2":
                    return try JSONSerialization.data(withJSONObject: Array(comments.dropFirst(100)))
                case "repos/editor/docs/pulls/42":
                    let body = """
                        {"state":"\(state)","title":"Review","number":42,"head":{"ref":"topic","sha":"\(remoteCommit)"},
                        "base":{"ref":"main","sha":"base","repo":{"full_name":"\(repository)"}}}
                        """
                    if forcePush { remoteCommit = "other" }
                    return Data(body.utf8)
                default: XCTFail("Unexpected GitHub endpoint \(path)")
                }
            }
            throw GitHubReviewError.cannotRead
        }
    }

    private func target(_ input: String = "#42") throws -> PullRequestTarget {
        try PullRequestTarget(input: input, repository: "editor/docs")
    }

    func testInputIsCanonicalizedToThisRepositoryConversation() throws {
        for input in [
            " 42\n", "#42", "Editor/docs#42", "https://github.com/editor/docs/pull/42/files/",
            "https://github.com/editor/docs/pull/42/",
            "https://github.com/Editor/Docs/pull/42/files?ignore=1#discussion_r123",
            "https://github.com/editor/docs/pull/42#issuecomment-330",
        ] {
            let pull = try target(input)
            XCTAssertEqual(pull.number, 42)
            XCTAssertEqual(pull.conversation?.absoluteString, "https://github.com/editor/docs/pull/42")
        }
    }

    func testExternalAndMalformedInputsDoNotBecomeGitHubDestinations() {
        for input in [
            "#", "editor/docs##42", "editor/docs#42#42", "owner/other#42", "0", "-1", "+1", "#1/2",
            "99999999999999999999999999", "https://github.com/editor/docs/pull",
            "http://github.com/editor/docs/pull/42", "https://github.com:8080/editor/docs/pull/42",
            "https://github.com.evil/editor/docs/pull/42", "https://secret@github.com/editor/docs/pull/42",
            "https://github.com/editor/docs/issues/42", "https://github.com/editor/docs/pull/42%2Ffiles",
            "https://github.com/editor/docs/pull/42/unknown", "https://github.com/editor/docs/pull/42/../1",
        ] {
            XCTAssertThrowsError(try target(input), input)
        }
        XCTAssertThrowsError(try target("https://github.com/editor/other/pull/42")) { error in
            XCTAssertEqual(error as? PullRequestWorkspaceError, .wrongRepository)
        }
    }

    func testRepositoryIdentitySurvivesRedirectsAndOriginChanges() async throws {
        let checkout = Checkout()
        let client = checkout.client()
        checkout.repository = "other/docs"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("GitHub redirected this pull to another repository")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        do {
            _ = try await client.inlineComments(target())
            XCTFail("A different repository must not supply comments")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertFalse(checkout.requests.contains(where: { $0.contains("/comments") }))
        checkout.repository = "Editor/Docs"
        let (_, pull) = try await client.comparePullRequest(target())
        checkout.requests = []
        let session = try await client.discover(preferred: pull)
        XCTAssertEqual(session.pulls, [pull])
        XCTAssertEqual(checkout.requests, ["user", "repos/editor/docs/pulls/42"])
        checkout.remoteCommit = "newer"
        do {
            _ = try await client.discover(preferred: pull)
            XCTFail("An updated pull must not be used for a previously selected review")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
    }

    func testPaginationStopsInsteadOfUsingAnIncompleteList() async throws {
        let page = try JSONEncoder().encode(Array(0..<100))
        let client = GitHubReviewClient(root: URL(fileURLWithPath: "/")) { _ in page }
        do {
            let _: [Int] = try await client.pages("test")
            XCTFail("An unfinished page sequence must never be treated as complete")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .tooLarge) }
    }

    func testMatchingCommitAndFetchedBaseReturnTheVerifiedPullAndBranch() async throws {
        let checkout = Checkout()
        let (branch, pull) = try await checkout.client().comparePullRequest(target())
        XCTAssertEqual(branch.ref, "refs/remotes/origin/main")
        XCTAssertEqual(pull.number, 42)
        XCTAssertEqual(pull.head.sha, "head")
        XCTAssertEqual(pull.base.sha, "base")
        XCTAssertEqual(checkout.requests.filter { $0 == "repos/editor/docs/pulls/42" }.count, 2)
    }

    func testDifferentHeadClosedAndStalePullRequestsNeverStartComparison() async throws {
        let checkout = Checkout()
        let client = checkout.client()
        checkout.state = "closed"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected a closed pull request")
        } catch { XCTAssertEqual(error as? PullRequestWorkspaceError, .closed) }
        checkout.state = "open"
        checkout.remoteCommit = "other"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected a different checkout")
        } catch { XCTAssertEqual(error as? PullRequestWorkspaceError, .differentHead) }
        checkout.remoteCommit = "head"
        checkout.forcePush = true
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected a stale pull request")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        checkout.remoteCommit = "head"
        checkout.forcePush = false
        checkout.localBase = "outdated"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected a fetch prompt")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .missingBase) }
    }

    func testOriginChangeStopsLookupBeforeContactingGitHub() async throws {
        let checkout = Checkout()
        let other = try PullRequestTarget(input: "42", repository: "other/docs")
        do {
            _ = try await checkout.client().comparePullRequest(other)
            XCTFail("Expected a repository mismatch")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertTrue(checkout.requests.isEmpty)
    }

    func testCreationOnlyBuildsACompareURLForTheCheckedOutBranch() async throws {
        let checkout = Checkout()
        checkout.branch = "refs/heads/docs/issue#42&draft=1"
        let client = checkout.client()
        let creation = try await client.preparePullRequest()
        XCTAssertEqual(creation.branch, "docs/issue#42&draft=1")
        XCTAssertEqual(
            creation.url.absoluteString,
            "https://github.com/editor/docs/compare/main...docs/issue%2342%26draft%3D1?quick_pull=1")
        checkout.remoteHead = nil
        checkout.branch = "refs/heads/topic"
        let noBase = try await client.preparePullRequest()
        XCTAssertEqual(noBase.url.absoluteString, "https://github.com/editor/docs/compare/topic?quick_pull=1")
        checkout.branch = nil
        do {
            _ = try await client.preparePullRequest()
            XCTFail("Expected a detached checkout")
        } catch { XCTAssertEqual(error as? PullRequestWorkspaceError, .detached) }
        XCTAssertTrue(checkout.requests.isEmpty)
    }

    private var comment: [String: Any] {
        [
            "id": 19, "body": "Clarify this paragraph", "user": ["login": "ravi"],
            "path": "docs/Guide.md", "commit_id": "head", "line": 7, "side": "RIGHT",
            "html_url": "https://untrusted.invalid/",
        ]
    }

    func testReadOnlyCommentsPaginateFilterAndBuildCanonicalDeepLinks() async throws {
        let checkout = Checkout()
        checkout.comments = Array(repeating: comment, count: 100)
        checkout.comments.append([
            "id": 20, "body": "Removed?", "path": "old.md", "commit_id": "head",
            "line": 8, "side": "LEFT",
        ])
        let comments = try await checkout.client().inlineComments(target())
        XCTAssertEqual(comments.items.count, 2)
        XCTAssertEqual(checkout.requests.count, 3)
        XCTAssertEqual(comments.matching("RAVI").map(\.id), [19])
        XCTAssertEqual(comments.matching("paragraph").map(\.id), [19])
        XCTAssertEqual(comments.matching("old.md").map(\.id), [20])
        XCTAssertTrue(comments.matching("unmatched").isEmpty)
        let first = try XCTUnwrap(comments.items.first)
        XCTAssertEqual(
            first.destination(for: comments.target)?.absoluteString,
            "https://github.com/editor/docs/pull/42#discussion_r19")
        let current = try XCTUnwrap(first.anchor(in: comments))
        XCTAssertEqual(current.path, "docs/Guide.md")
        XCTAssertEqual(current.line, 7)
        XCTAssertFalse(current.previous)
        let previous = try XCTUnwrap(comments.items.last?.anchor(in: comments))
        XCTAssertTrue(previous.previous)
        XCTAssertEqual(previous.line, 8)
    }

    func testAmbiguousAndUnsafeReferencesAreBrowserOnly() async throws {
        let checkout = Checkout()
        let changes: [[String: Any]] = [
            ["path": "../bad.md"], ["path": "/etc/readme.md"], ["path": "docs//bad.md"],
            ["path": ".git/config.md"], ["path": "script.swift"], ["commit_id": "stale"],
            ["side": "UNKNOWN"], ["start_line": 6], ["line": 0], ["line": NSNull(), "original_line": 7],
            ["subject_type": "file"],
        ]
        checkout.comments = changes.enumerated().map { index, change in
            var item = comment.merging(change) { _, value in value }
            item["id"] = index + 1
            return item
        }
        let comments = try await checkout.client().inlineComments(target())
        XCTAssertEqual(comments.items.count, changes.count)
        for item in comments.items {
            XCTAssertNil(item.anchor(in: comments))
            XCTAssertNotNil(item.destination(for: comments.target))
        }
        checkout.comments = [comment]
        checkout.remoteCommit = "other"
        let other = try await checkout.client().inlineComments(target())
        XCTAssertFalse(other.matchesCheckout)
        XCTAssertEqual(other.items.count, 1)
        XCTAssertNil(other.items.first?.anchor(in: other))
    }
}
