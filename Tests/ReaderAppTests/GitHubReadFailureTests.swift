import Foundation
import XCTest

@testable import ReaderApp

final class GitHubReadFailureTests: XCTestCase {
    func testReadErrorsSeparateAuthenticationAccessConnectionAndRateLimits() throws {
        let samples: [(String, Int32, GitHubReviewError)] = [
            ("", 4, .signIn),
            ("To get started with GitHub CLI, please run: gh auth login", 1, .signIn),
            ("HTTP/2 401 Unauthorized\n\n{}", 1, .signIn),
            ("HTTP/2 403 Forbidden\n\n{}", 1, .insufficientAccess),
            ("HTTP/1.1 403 Forbidden\r\nX-RateLimit-Remaining: 0\r\n\r\n{}", 1, .rateLimited),
            ("HTTP/2 403 Forbidden\nRetry-After: 30\n\n{}", 1, .rateLimited),
            ("HTTP/2 404 Not Found\n\n{}", 1, .notFound),
            ("HTTP/2 429 Too Many Requests\n\n{}", 1, .rateLimited),
            ("HTTP/2 503 Service Unavailable\n\n{}", 1, .offline),
            ("error connecting to api.github.com", 1, .offline),
            ("HTTP/2 200 OK\n\n{}", 1, .cannotRead),
            ("HTTP/2 200 OK", 0, .cannotRead),
            ("No status line", 0, .cannotRead),
            ("Unrecognized tool failure", 1, .cannotRead),
        ]
        for (diagnostic, exit, expected) in samples {
            let input = Data((diagnostic + " private-account").utf8)
            XCTAssertThrowsError(try GitHubReviewClient.getResponse(input, exitStatus: exit)) {
                XCTAssertEqual($0 as? GitHubReviewError, expected)
                XCTAssertFalse(expected.message.contains("private-account"))
                XCTAssertNotEqual(expected.message, expected.rawValue)
            }
        }
        let payload = #"{"body":"HTTP/2 401 Unauthorized"}"#
        for separator in ["\r\n", "\n"] {
            let data = Data(["HTTP/2 200 OK", "X-Test: private", "", payload].joined(separator: separator).utf8)
            XCTAssertEqual(try GitHubReviewClient.getResponse(data, exitStatus: 0), Data(payload.utf8))
        }
    }

    func testDiscoveryNeverConvertsTransportFailuresToSignInOrMissingOrigin() async {
        let root = URL(fileURLWithPath: "/never-read")
        for reason in [GitHubReviewError.missingCLI, .signIn, .offline, .rateLimited, .insufficientAccess, .notFound] {
            let client = GitHubReviewClient(root: root) { command in
                switch command {
                case .git: return Data("git@github.com:example/project.git".utf8)
                case .api(_, let body):
                    XCTAssertNil(body)
                    throw reason
                }
            }
            do {
                _ = try await client.discover()
                XCTFail("No session should be available")
            } catch { XCTAssertEqual(error as? GitHubReviewError, reason) }
            do {
                _ = try await client.openPulls(in: "example/project")
                XCTFail("An unavailable list is not an empty list")
            } catch { XCTAssertEqual(error as? GitHubReviewError, reason) }
        }
        let noGit = GitHubReviewClient(root: root) { _ in throw GitInspectionError.unavailable }
        do {
            _ = try await noGit.origin()
            XCTFail("Git is unavailable")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .missingGit) }
        let cancelled = GitHubReviewClient(root: root) { _ in throw CancellationError() }
        do {
            _ = try await cancelled.discover()
            XCTFail("Session should have stopped")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
