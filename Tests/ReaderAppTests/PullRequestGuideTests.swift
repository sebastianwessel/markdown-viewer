#if !APP_STORE
    import SwiftUI
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class PullRequestGuideTests: XCTestCase {
        func testUnavailableToolsAndWrongFoldersStopBeforeLookup() async throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let installed = ToolLocation.installed(folder)
            let git = await PullRequestGuide.prepare(
                folder: nil, git: { .missing },
                github: {
                    XCTFail("No further tools needed")
                    return .missing
                })
            XCTAssertEqual(git, .help(.git))
            let gh = await PullRequestGuide.prepare(folder: nil, git: { installed }, github: { .unverified })
            XCTAssertEqual(gh, .help(.github))
            let ready = await PullRequestGuide.prepare(folder: nil, git: { installed }, github: { installed })
            XCTAssertEqual(ready, .choose)
            let invalid = await PullRequestGuide.prepare(
                folder: folder, git: { installed }, github: { installed },
                origin: {
                    _ in
                    XCTFail("No Git origin for an ordinary folder")
                    return ""
                })
            XCTAssertEqual(invalid, .help(.folder))
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent(".git"), withIntermediateDirectories: false)
            let nested = folder.appendingPathComponent("docs")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            let local = await PullRequestGuide.prepare(
                folder: nested, git: { installed }, github: { installed },
                origin: { _ in
                    throw GitHubReviewError.noOrigin
                })
            XCTAssertEqual(local, .help(.origin))
            let valid = await PullRequestGuide.prepare(
                folder: nested, git: { installed }, github: { installed },
                origin: {
                    root in
                    XCTAssertEqual(root.path, folder.resolvingSymlinksInPath().path)
                    return "owner/project"
                })
            XCTAssertEqual(valid, .open(folder.resolvingSymlinksInPath()))
        }

        func testGuidesHaveTwoStepsAndFitBothWindowLayouts() throws {
            _ = NSApplication.shared
            XCTAssertEqual(PullRequestGuide.Issue(.signIn), .login)
            XCTAssertEqual(PullRequestGuide.Issue(.insufficientAccess), .access)
            XCTAssertEqual(PullRequestGuide.Issue(.offline), .offline)
            XCTAssertEqual(PullRequestGuide.Issue(.rateLimited), .limit)
            XCTAssertNil(PullRequestGuide.Issue(.uncertain))
            for issue in PullRequestGuide.Issue.allCases {
                for key in ["title", "reason", "step1", "step2", "link"] {
                    XCTAssertNotEqual(issue.text(key), issue.rawValue + "." + key)
                }
                XCTAssertEqual(issue.help?.scheme, "https")
                for compact in [true, false] {
                    let host = NSHostingView(rootView: PullRequestGuide(issue: issue, compact: compact) { _ in })
                    let size = host.fittingSize
                    XCTAssertEqual(size.width, compact ? 390 : 608, accuracy: 1)
                    XCTAssertLessThan(size.height, 470)
                    XCTAssertGreaterThan(size.height, 135)
                }
            }
        }
    }
#endif
