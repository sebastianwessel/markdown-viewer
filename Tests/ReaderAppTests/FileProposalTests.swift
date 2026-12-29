#if !APP_STORE
    import AppKit
    import XCTest
    import ReaderRendering

    @testable import ReaderApp

    final class FileProposalTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private let content = "# Rollback 🧭\n\nPrivate text that must never appear in the URL.\n"

        @discardableResult
        private func git(_ arguments: String...) throws -> Data {
            try GitInspection().run(
                ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + arguments, in: root)
        }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
            try git("init", "-q", "-b", "main")
            try git("remote", "add", "origin", "git@github.com:editor/docs.git")
            try Data("Ignored.md\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
            try Data("Existing".utf8).write(to: root.appendingPathComponent("Existing.md"))
            try git("add", ".")
            try git("commit", "-qm", "Initial")
            try git("update-ref", "refs/remotes/origin/main", "HEAD")
            try git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
            try git("switch", "-qc", "local/topic")
        }

        override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

        private func saved(_ path: String, data: Data? = nil) throws -> WorkspaceFile {
            let url = root.appendingPathComponent(path)
            try (data ?? Data(content.utf8)).write(to: url, options: .atomic)
            return try WorkspaceFile(url, in: root)
        }

        @MainActor
        func testChangedFilesMenuLimitsProposalsToTheOpenWorkspace() throws {
            _ = NSApplication.shared
            let inside = try saved("docs/Inside.md").url
            let outside = try saved("Outside.md").url
            let sidebar = ReviewSidebar()
            var proposed: URL?
            sidebar.onProposeFile = { proposed = $0 }
            sidebar.setRepositoryRoot(root.appendingPathComponent("docs"))
            let files = try XCTUnwrap(sidebar.fileList.delegate as? RepoFilesSidebar)
            let menu = try XCTUnwrap(files.fileMenu)
            XCTAssertNil(menu(inside, false)?.item(withTitle: FileProposal.title))
            sidebar.repositoryNavigation.update(root: root, gitHubOrigin: nil, baseline: .workingTree, pullNumber: nil)
            XCTAssertNil(menu(inside, false)?.item(withTitle: FileProposal.title))
            sidebar.repositoryNavigation.update(
                root: root, gitHubOrigin: "editor/docs", baseline: .workingTree, pullNumber: nil)
            let nested = root.appendingPathComponent("docs/Nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try git("-C", nested.path, "init", "-q")
            let nestedFile = try saved("docs/Nested/Test.md").url
            XCTAssertNil(menu(nestedFile, false)?.item(withTitle: FileProposal.title))
            sidebar.setChangedFiles([(inside, .added), (outside, .added)], root: root, showChanges: true)
            XCTAssertNil(menu(outside, false)?.item(withTitle: FileProposal.title))
            let item = try XCTUnwrap(menu(inside, false)?.item(withTitle: FileProposal.title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(proposed, inside)
        }

        @MainActor
        func testProposalPreviewAndApprovalUseOnlyTheSelectedNewFile() async throws {
            _ = NSApplication.shared
            let file = try saved("docs/Übersicht #2 & +.md")
            let client = GitHubReviewClient(root: root)
            let before = try git("status", "--porcelain")
            let proposal = try await client.fileProposal(file, home: root, xdg: nil)
            XCTAssertEqual(proposal.repository, "editor/docs")
            XCTAssertEqual(proposal.branch, "main")
            let base = String(decoding: try git("rev-parse", "origin/main"), as: UTF8.self)
            XCTAssertEqual(proposal.baseCommit, base.trimmingCharacters(in: .newlines))
            XCTAssertEqual(proposal.path, "docs/Übersicht #2 & +.md")
            let parts = try XCTUnwrap(URLComponents(url: proposal.url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.scheme, "https")
            XCTAssertEqual(parts.host, "github.com")
            XCTAssertEqual(parts.path, "/editor/docs/new/main")
            XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "filename", value: proposal.path)])
            XCTAssertFalse(proposal.url.absoluteString.contains("+"))
            XCTAssertNil(parts.fragment)
            let sheet = try FileProposalSheet(
                proposal: proposal, file: file.url, branch: "markdown-viewer/test", login: "editor")
            XCTAssertTrue(sheet.destination.stringValue.contains("markdown-viewer/test → main"))
            XCTAssertTrue(sheet.destination.stringValue.contains("editor"))
            let source = try XCTUnwrap(sheet.source.documentView as? NSTextView)
            XCTAssertEqual(source.string, content)
            XCTAssertFalse(sheet.rendered.allowsRemoteImages)
            XCTAssertFalse(source.isEditable)
            XCTAssertTrue(sheet.source.isHidden)
            XCTAssertFalse(sheet.rendered.isHidden)
            XCTAssertTrue(sheet.copyAndOpen.keyEquivalent.isEmpty)
            try await captureExploreWindow(sheet.panel, named: "file-proposal-rendered")
            for mode in [DocumentChangesView.RenderMode.raw, .rendered] {
                sheet.choice.selectedSegment = mode.rawValue
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(sheet.choice.action), to: sheet, from: sheet.choice))
                XCTAssertEqual(sheet.source.isHidden, mode == .rendered)
                XCTAssertEqual(sheet.rendered.isHidden, mode == .raw)
                XCTAssertEqual(source.string, content)
                if mode == .raw { try await captureExploreWindow(sheet.panel, named: "file-proposal-source") }
            }
            sheet.panel.orderOut(nil)
            let fallback = try FileProposalSheet(
                proposal: proposal, file: file.url, branch: "markdown-viewer/test", login: nil)
            XCTAssertTrue(fallback.publish.isHidden)
            XCTAssertTrue(fallback.copyAndOpen.keyEquivalent.isEmpty)
            XCTAssertEqual(fallback.copyAndOpen.title, localized("continue", table: "FileProposal"))
            XCTAssertFalse(fallback.destination.stringValue.contains("markdown-viewer/test"))
            try await captureExploreWindow(fallback.panel, named: "file-proposal-manual")
            fallback.panel.orderOut(nil)
            var copied: String?
            var opened: URL?
            try proposal.continueOnGitHub(
                current: proposal,
                copy: {
                    copied = $0
                    return true
                },
                open: { url in
                    opened = url
                    return true
                }
            )
            XCTAssertEqual(opened, proposal.url)
            XCTAssertEqual(copied, content)
            XCTAssertThrowsError(
                try proposal.continueOnGitHub(current: proposal, copy: { _ in false }) { _ in
                    XCTFail("Opened GitHub after clipboard failure")
                    return true
                })
            XCTAssertEqual(try git("status", "--porcelain"), before)
            XCTAssertEqual(try Data(contentsOf: file.url), Data(content.utf8))
        }

        @MainActor
        func testConfirmationRoutesOnlyDeliberateKeyboardCommands() async throws {
            _ = NSApplication.shared
            let file = try saved("docs/Steps.md")
            let client = GitHubReviewClient(root: root)
            let proposal = try await client.fileProposal(file, home: root, xdg: nil)
            let host = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 640), styleMask: [.titled],
                backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.makeKeyAndOrderFront(nil)
            defer { host.close() }
            for expected: FileProposalSheet.Decision? in [.publish, .copyAndOpen, nil] {
                let login = expected == .publish ? "editor" : nil
                let sheet = try FileProposalSheet(
                    proposal: proposal, file: file.url, branch: "docs/update", login: login)
                let panel = sheet.panel
                let ended = expectation(description: "Confirmation sheet dismissed")
                host.beginSheet(panel) { response in
                    XCTAssertEqual(response, expected == nil ? .cancel : .OK)
                    ended.fulfill()
                }
                panel.contentView?.layoutSubtreeIfNeeded()
                func send(_ modifiers: NSEvent.ModifierFlags = [], escape: Bool = false) throws -> Bool {
                    let text = escape ? "\u{1b}" : "\r"
                    let key = try XCTUnwrap(
                        NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                            windowNumber: panel.windowNumber, context: nil, characters: text,
                            charactersIgnoringModifiers: text, isARepeat: false, keyCode: escape ? 53 : 36))
                    return panel.performKeyEquivalent(with: key)
                }
                XCTAssertFalse(try send())
                XCTAssertTrue(host.attachedSheet === panel)
                switch expected {
                case .publish:
                    XCTAssertTrue(try send(.command))
                case .copyAndOpen:
                    XCTAssertFalse(try send(.command))
                    sheet.copyAndOpen.performClick(nil)
                case nil:
                    XCTAssertFalse(try send(.command))
                    XCTAssertTrue(try send(escape: true))
                }
                XCTAssertEqual(sheet.decision, expected)
                await fulfillment(of: [ended], timeout: 5)
                XCTAssertNil(host.attachedSheet)
            }
        }

        @MainActor
        func testSuccessfulProposalWithUnavailableBrowserOffersOnlyTheCreatedAddress() async throws {
            _ = NSApplication.shared
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let url = try XCTUnwrap(URL(string: "https://github.com/editor/docs/pull/42"))
            let alert = FileProposal.creationReceipt(url, pasteboard: board)
            alert.layout()
            defer { alert.window.orderOut(nil) }
            XCTAssertEqual(alert.buttons.map(\.title), [sidebarString("Done")])
            let link = try XCTUnwrap(alert.accessoryView as? CopyableAlertValue)
            XCTAssertEqual(link.field.stringValue, url.absoluteString)
            XCTAssertNil(board.string(forType: .string))
            try await captureExploreWindow(alert.window, named: "file-proposal-created")
            link.button.performClick(nil)
            XCTAssertEqual(board.string(forType: .string), url.absoluteString)
        }

        @MainActor
        func testUnconfirmedProposalKeepsTheBranchWhenCheckingGitHubFails() async throws {
            _ = NSApplication.shared
            let proposal = FileProposal(
                repository: "editor/docs", branch: "main", path: "Private.md", markdown: content,
                url: try XCTUnwrap(URL(string: "https://github.com/editor/docs/new/main?filename=Private.md")),
                baseCommit: String(repeating: "a", count: 40))
            let branch = "markdown-viewer/docs-abc123"
            for check in [false, true] {
                var pages: [URL] = []
                var dialogs: [NSAlert] = []
                await proposal.checkUnconfirmedCreation(
                    branch: branch,
                    open: { url in
                        pages.append(url)
                        return false
                    },
                    present: { alert in
                        dialogs.append(alert)
                        return check ? .alertFirstButtonReturn : .alertSecondButtonReturn
                    })
                let warning = try XCTUnwrap(dialogs.first)
                XCTAssertEqual(warning.buttons.last?.title, sidebarString("Done"))
                XCTAssertEqual(warning.buttons.last?.keyEquivalent, "\u{1b}")
                XCTAssertTrue(warning.informativeText.contains(branch))
                XCTAssertTrue(warning.informativeText.contains(localized("creationUncertain", table: "FileProposal")))
                XCTAssertEqual(dialogs.count, check ? 2 : 1)
                let address = "https://github.com/editor/docs/branches"
                XCTAssertEqual(pages.map(\.absoluteString), check ? [address] : [])
                if check {
                    let fallback = try XCTUnwrap(dialogs.last)
                    let link = try XCTUnwrap(fallback.accessoryView as? CopyableAlertValue)
                    XCTAssertEqual(link.field.stringValue, address)
                    XCTAssertEqual(fallback.informativeText, warning.informativeText)
                    try await captureAlert(warning, named: "file-proposal-unconfirmed")
                    try await captureAlert(fallback, named: "file-proposal-check-browser")
                }
            }
        }

        @MainActor
        func testChangedFilesAndDestinationsInvalidateApproval() async throws {
            let client = GitHubReviewClient(root: root)
            let file = try saved("docs/Guide.md")
            let proposal = try await client.fileProposal(file, home: root, xdg: nil)
            try git("remote", "set-url", "origin", "https://github.com/editor/other")
            let other = try await client.fileProposal(file, home: root, xdg: nil)
            XCTAssertThrowsError(
                try proposal.continueOnGitHub(
                    current: other,
                    copy: { _ in
                        XCTFail("Copied for a different repository")
                        return false
                    }
                ) { _ in
                    XCTFail("Opened a different repository")
                    return true
                })
            try Data("A newer draft".utf8).write(to: file.url, options: .atomic)
            do {
                _ = try await client.fileProposal(file, home: root, xdg: nil)
                XCTFail("Proposed a replacement without review")
            } catch FileProposal.Failure.changed {}
        }

        func testRefusesPrivateIgnoredBinaryTrackedAndCollidingPaths() async throws {
            let client = GitHubReviewClient(root: root)
            try git("rm", "-q", "Existing.md")
            try git("commit", "-qm", "Remove on topic only")
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(".hidden"), withIntermediateDirectories: false)
            for file in try [
                saved(".hidden/Plan.md"), saved(".Private.md"), saved("Ignored.md"), saved("Existing.md"),
                saved("Binary.md", data: Data([65, 0, 66])), saved("Bad.md", data: Data([255])),
                saved("Empty.md", data: Data()), saved("Tracked.md"),
            ] {
                if file.url.lastPathComponent == "Tracked.md" { try git("add", "Tracked.md") }
                do {
                    _ = try await client.fileProposal(file, home: root, xdg: nil)
                    XCTFail(file.url.lastPathComponent)
                } catch FileProposal.Failure.invalid, FileProposal.Failure.existing {}
            }
            let alias = root.appendingPathComponent("link.md")
            try FileManager.default.createSymbolicLink(
                at: alias, withDestinationURL: root.appendingPathComponent("Tracked.md"))
            XCTAssertThrowsError(try WorkspaceFile(alias, in: root))
        }

        func testAncestorCollisionAndUserIgnoreFiles() async throws {
            let client = GitHubReviewClient(root: root)
            try git("rm", "-q", "Existing.md")
            try git("commit", "-qm", "Remove on topic only")
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Existing.md"), withIntermediateDirectories: false)
            let collision = try saved("Existing.md/Plan.md")
            let file = try saved("docs/Plan.md")
            let home = root.appendingPathComponent(".home")
            let xdg = home.appendingPathComponent("settings")
            let gitDirectory = xdg.appendingPathComponent("git")
            try FileManager.default.createDirectory(at: gitDirectory, withIntermediateDirectories: true)
            let ignore = gitDirectory.appendingPathComponent("ignore")
            func expectRejected(_ candidate: WorkspaceFile) async throws {
                do {
                    _ = try await client.fileProposal(candidate, home: home, xdg: xdg)
                    XCTFail(candidate.url.path)
                } catch FileProposal.Failure.existing {}
            }
            try await expectRejected(collision)
            _ = try await client.fileProposal(file, home: home, xdg: xdg)
            try Data("Plan.md\n".utf8).write(to: ignore)
            try await expectRejected(file)
            try FileManager.default.moveItem(at: ignore, to: home.appendingPathComponent("private-ignore"))
            try Data("[core]\nexcludesFile = ~/private-ignore\n".utf8).write(
                to: home.appendingPathComponent(".gitconfig"))
            try await expectRejected(file)
        }

        func testUserIncludesHideNewFilesAndBrokenPolicyStopsDiscovery() async throws {
            let home = root.appendingPathComponent(".home")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
            let user = GitUserSettings(home: home, xdg: nil)
            let secret = try saved("docs/Private.md")
            _ = try saved("docs/Public.md")
            let policy = home.appendingPathComponent("project-policy")
            let include = "[includeIf \"onbranch:local/topic\"]\npath = ~/project-policy\n"
            try Data(include.utf8).write(to: home.appendingPathComponent(".gitconfig"))
            try Data("[core]\nexcludesFile = ~/private-ignore\n".utf8).write(to: policy)
            try Data("Private.md\n".utf8).write(to: home.appendingPathComponent("private-ignore"))
            let files = try PullUpdateGit.untrackedFiles(in: root, user: user)
            let paths = String(decoding: files, as: UTF8.self).split(separator: "\0")
            XCTAssertTrue(paths.contains("docs/Public.md"))
            XCTAssertFalse(paths.contains("docs/Private.md"))
            do {
                _ = try await GitHubReviewClient(root: root).fileProposal(secret, home: home, xdg: nil)
                XCTFail("Offered an ignored file")
            } catch FileProposal.Failure.existing {}
            try Data("[invalid".utf8).write(to: policy)
            XCTAssertThrowsError(try PullUpdateGit.untrackedFiles(in: root, user: user))
        }
    }
#endif
