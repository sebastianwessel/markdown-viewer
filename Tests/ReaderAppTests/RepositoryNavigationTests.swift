import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

final class RepositoryNavigationTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/sample")
    private let local = GitComparisonBranch(ref: "refs/heads/origin/main", name: "origin/main", isRemote: false)
    private let remote = GitComparisonBranch(ref: "refs/remotes/origin/main", name: "origin/main", isRemote: true)
    private let pull = GitHubReviewClient.Pull(
        number: 42, title: "Shorten deployment timeout", state: "open",
        head: .init(ref: "timeouts", sha: "abc", repo: nil),
        base: .init(ref: "main", sha: "def", repo: .init(name: "org/docs")))

    @MainActor
    private func mount(in directory: URL? = nil) throws -> (RepoFilesSidebar, NSOutlineView) {
        _ = NSApplication.shared
        let files = RepoFilesSidebar()
        let navigation = files.repositoryNavigation
        XCTAssertFalse(files.isViewLoaded)
        navigation.readBranches = { _ in
            XCTFail("Unrequested branch lookup")
            throw GitInspectionError.unavailable
        }
        navigation.readPulls = { _, _ in
            XCTFail("Unrequested GitHub lookup")
            return []
        }
        let root = directory ?? self.root
        let file = root.appendingPathComponent("Guide.md")
        files.setRoot(root, changes: [file.path: .modified], changedOnly: true)
        files.view.frame = NSRect(x: 0, y: 0, width: 205, height: 360)
        files.view.layoutSubtreeIfNeeded()
        let scrolls = files.view.subviews.compactMap { $0 as? NSScrollView }
        XCTAssertEqual(scrolls.count, 1)
        let outline = try XCTUnwrap(scrolls.first?.documentView as? NSOutlineView)
        XCTAssertFalse(outline.floatsGroupRows)
        XCTAssertEqual(outline.numberOfRows, 1)
        navigation.update(root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        XCTAssertEqual(outline.numberOfRows, 4)
        XCTAssertTrue(outline.isItemExpanded(navigation.files))
        files.reveal(file)
        XCTAssertEqual(outline.selectedRow, 3)
        return (files, outline)
    }

    @MainActor
    private func button(_ row: Int, in outline: NSOutlineView) throws -> NSButton {
        try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSButton)
    }

    @MainActor
    private func waitForRows(_ count: Int, in outline: NSOutlineView) async throws {
        for _ in 0..<100 where outline.numberOfRows != count { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(outline.numberOfRows, count)
    }

    @MainActor
    func testChangingOriginOnlyReplacesPullSectionAndKeepsFileSelection() async throws {
        let (files, outline) = try mount()
        let navigation = files.repositoryNavigation
        let selected = try XCTUnwrap(outline.item(atRow: outline.selectedRow) as? NSObject)
        navigation.update(root: root, gitHubOrigin: nil, baseline: .workingTree, pullNumber: nil)
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertEqual(outline.selectedRow, 2)
        XCTAssertTrue(outline.item(atRow: 1) as? NSObject === navigation.files)
        navigation.update(root: root, gitHubOrigin: "org/atlas", baseline: .workingTree, pullNumber: nil)
        XCTAssertEqual(outline.numberOfRows, 4)
        XCTAssertEqual(outline.selectedRow, 3)
        let pulls = try XCTUnwrap(outline.item(atRow: 1))
        var lookups = [String]()
        navigation.readPulls = { _, origin in
            lookups.append(origin)
            return []
        }
        outline.expandItem(pulls)
        for _ in 0..<100 where lookups.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(lookups, ["org/atlas"])
        navigation.update(root: root, gitHubOrigin: "org/other", baseline: .workingTree, pullNumber: nil)
        XCTAssertFalse(outline.isItemExpanded(pulls))
        XCTAssertEqual(outline.numberOfRows, 4)
        XCTAssertTrue(outline.item(atRow: outline.selectedRow) as? NSObject === selected)
        XCTAssertEqual(lookups, ["org/atlas"])
    }

    @MainActor
    func testOpeningBranchesWhileTheDocumentDirectoryLoadsKeepsTheFilterVisible() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("README.md")
        try Data().write(to: file)
        let files = RepoFilesSidebar()
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 205, height: 360))
        files.view.frame = host.bounds
        host.addSubview(files.view)
        defer { withExtendedLifetime((host, files)) {} }
        let navigation = files.repositoryNavigation
        let choices = Array(repeating: remote, count: 40)
        navigation.readBranches = { root in
            GitComparisonOptions(root: root, source: "work", branches: choices)
        }
        files.setRoot(directory, changes: [:], changedOnly: false)
        navigation.update(root: directory, gitHubOrigin: nil, baseline: .workingTree, pullNumber: nil)
        let outline = files.keyboardTarget
        host.layoutSubtreeIfNeeded()
        files.reveal(file)
        outline.expandItem(try XCTUnwrap(outline.item(atRow: 0)))
        for _ in 0..<100 where outline.selectedRow != 43 { try await Task.sleep(for: .milliseconds(5)) }
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(outline.selectedRow, 43)
        XCTAssertTrue(outline.visibleRect.intersects(outline.rect(ofRow: 1)))
    }

    @MainActor
    func testDeferredFileRevealRespectsScrollingBackToTheBranchFilter() async throws {
        let (files, outline) = try mount()
        let host = NSView(frame: files.view.frame)
        host.addSubview(files.view)
        defer { withExtendedLifetime((host, files)) {} }
        let choices = Array(repeating: remote, count: 40)
        files.repositoryNavigation.readBranches = { root in
            GitComparisonOptions(root: root, source: "work", branches: choices)
        }
        outline.expandItem(try XCTUnwrap(outline.item(atRow: 0)))
        try await waitForRows(45, in: outline)
        host.layoutSubtreeIfNeeded()
        files.revealSelectedRow()
        XCTAssertFalse(outline.visibleRect.intersects(outline.rect(ofRow: 1)))
        outline.scrollRowToVisible(0)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(outline.visibleRect.intersects(outline.rect(ofRow: 1)))
        XCTAssertEqual(outline.selectedRow, 44)
    }

    @MainActor
    func testBranchesLoadOnExpansionAndIdenticalNamesKeepFileSelection() async throws {
        let (files, outline) = try mount()
        defer { withExtendedLifetime(files) {} }
        let navigation = files.repositoryNavigation
        let choices = [remote, local]
        navigation.readBranches = { root in GitComparisonOptions(root: root, source: "work", branches: choices) }
        var compared: [GitComparisonBranch] = []
        navigation.onCompare = { compared.append($0) }
        let section = try XCTUnwrap(outline.item(atRow: 0))
        outline.expandItem(section)
        try await waitForRows(8, in: outline)
        XCTAssertEqual((0..<8).map { outline.level(forRow: $0) }, [0, 1, 2, 1, 2, 0, 0, 1])
        navigation.update(root: root, gitHubOrigin: "org/docs", baseline: .branch(remote.ref), pullNumber: nil)
        let inactive = try button(2, in: outline)
        let active = try button(4, in: outline)
        XCTAssertNotNil(active.image)
        XCTAssertFalse(inactive.image === active.image)
        active.performClick(nil)
        XCTAssertEqual(compared, [remote])
        XCTAssertEqual(outline.selectedRow, 7)
        navigation.update(
            root: root, gitHubOrigin: "org/docs", baseline: .pair(source: local, target: remote), pullNumber: 42)
        XCTAssertFalse(try button(4, in: outline).image === active.image)
        active.performClick(nil)
        XCTAssertEqual(compared, [remote], "A replaced button must never select the new row at its old index")
        try button(2, in: outline).performClick(nil)
        XCTAssertEqual(compared, [remote, local])
        outline.collapseItem(section)
        XCTAssertEqual(outline.numberOfRows, 4)
        XCTAssertEqual(outline.selectedRow, 3)
    }

    @MainActor
    func testManualEntryWorksDuringLoadingAndPullSelectionPinsRevisions() async throws {
        let (files, outline) = try mount()
        defer { withExtendedLifetime(files) {} }
        let navigation = files.repositoryNavigation
        var results: [GitHubReviewClient.Pull?] = []
        navigation.onOpenPull = { results.append($0) }
        let fixture = pull
        navigation.readPulls = { _, _ in [fixture, fixture] }
        try button(1, in: outline).performClick(nil)
        try button(2, in: outline).performClick(nil)
        XCTAssertEqual(results, [nil])
        try await waitForRows(7, in: outline)
        let entry = try button(3, in: outline)
        XCTAssertTrue(entry.attributedTitle.string.contains("#42"))
        XCTAssertTrue(entry.attributedTitle.string.contains("timeouts → main"))
        entry.performClick(nil)
        XCTAssertEqual(results, [nil, pull])
        navigation.isEnabled = false
        XCTAssertFalse(try button(3, in: outline).isEnabled)
        XCTAssertTrue(outline.isEnabled)
        let updated = fixture.withHead(String(repeating: "d", count: 40))
        navigation.readPulls = { _, _ in [updated, updated] }
        navigation.refreshAfterGitChange(branchesChanged: false)
        navigation.isEnabled = true
        try await waitForRows(7, in: outline)
        entry.performClick(nil)
        XCTAssertEqual(results, [nil, pull], "The previous PR entry should be invalidated")
        try button(3, in: outline).performClick(nil)
        XCTAssertEqual(results, [nil, pull, updated])
        navigation.update(root: nil, gitHubOrigin: nil, baseline: .workingTree, pullNumber: nil)
        entry.performClick(nil)
        XCTAssertEqual(results, [nil, pull, updated], "An old PR cannot be opened after leaving its repository")
        XCTAssertEqual(outline.numberOfRows, 1)
        XCTAssertEqual(outline.selectedRow, 0)
    }

    @MainActor
    func testRetryAfterFailureIsExplicitAndLongListsShareTheFileScroller() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "# Guide".write(to: directory.appendingPathComponent("Guide.md"), atomically: true, encoding: .utf8)
        let (files, outline) = try mount(in: directory)
        defer { withExtendedLifetime(files) {} }
        let navigation = files.repositoryNavigation
        var attempts = 0
        var setupRequests = 0
        navigation.onSetup = { setupRequests += 1 }
        let fixture = pull
        navigation.readPulls = { _, _ in
            attempts += 1
            if attempts == 1 { throw GitHubReviewError.signIn }
            return Array(repeating: fixture, count: 30)
        }
        let section = try XCTUnwrap(outline.item(atRow: 1) as? RepositoryNavigation.Item)
        outline.expandItem(section)
        await section.task?.value
        for width: CGFloat in [205, 400, 205] {
            files.view.frame.size.width = width
            files.view.layoutSubtreeIfNeeded()
            let reason = try XCTUnwrap(outline.view(atColumn: 0, row: 3, makeIfNecessary: true) as? NSTextField)
            XCTAssertEqual(reason.stringValue, GitHubReviewError.signIn.message)
            let messageSize = try XCTUnwrap(reason.cell).cellSize(
                forBounds: NSRect(x: 0, y: 0, width: reason.bounds.width, height: .greatestFiniteMagnitude))
            XCTAssertEqual(
                reason.bounds.height, max(ReaderChrome.actionSize, ceil(messageSize.height)), accuracy: 1,
                "\(reason.frame) at \(width)")
            XCTAssertLessThanOrEqual(outline.rect(ofRow: 3).maxY, outline.rect(ofRow: 4).minY)
        }
        let setup = try button(4, in: outline)
        let retry = try button(5, in: outline)
        let window = NSWindow(contentViewController: files)
        defer { window.close() }
        window.setContentSize(NSSize(width: 205, height: 360))
        try await captureExploreWindow(window, named: "files-sign-in-required")
        XCTAssertEqual(retry.toolTip, GitHubReviewError.signIn.message)
        XCTAssertEqual(setup.accessibilityLabel(), assistantString("setup.open"))
        XCTAssertEqual(setupRequests, 0)
        setup.performClick(nil)
        XCTAssertEqual(setupRequests, 1)
        XCTAssertEqual(attempts, 1)
        retry.performClick(nil)
        await section.task?.value
        XCTAssertEqual(outline.numberOfRows, 35)
        setup.performClick(nil)
        XCTAssertEqual(setupRequests, 1, "Expired setup actions must not affect the current list.")
        retry.performClick(nil)
        await Task.yield()
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(outline.selectedRow, 34)
        outline.collapseItem(section)
        XCTAssertEqual(outline.numberOfRows, 4)
        outline.expandItem(section)
        await section.task?.value
        XCTAssertEqual(outline.numberOfRows, 35)
        XCTAssertEqual(attempts, 3)
    }

    @MainActor
    func testOfflinePullRequestsOfferRetryWithoutSendingUsersToSetup() async throws {
        let (files, outline) = try mount()
        let navigation = files.repositoryNavigation
        navigation.onSetup = { XCTFail("An outage does not require credentials.") }
        navigation.readPulls = { _, _ in throw GitHubReviewError.offline }
        let section = try XCTUnwrap(outline.item(atRow: 1) as? RepositoryNavigation.Item)
        outline.expandItem(section)
        await section.task?.value
        let actions = section.children.compactMap { item -> NSButton? in
            let row = outline.row(forItem: item)
            return outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSButton
        }
        XCTAssertFalse(actions.contains { $0.title == assistantString("setup.open") })
        XCTAssertTrue(actions.contains { $0.toolTip == GitHubReviewError.offline.message })
    }

    @MainActor
    func testSwitchingRepositoriesCancelsAndDiscardsOldPullRequestRows() async throws {
        let (files, outline) = try mount()
        defer { withExtendedLifetime(files) {} }
        let navigation = files.repositoryNavigation
        var started = false
        var cancelled = false
        let fixture = pull
        navigation.readPulls = { _, _ in
            started = true
            do { try await Task.sleep(for: .seconds(5)) } catch { cancelled = true }
            return [fixture]
        }
        outline.expandItem(try XCTUnwrap(outline.item(atRow: 1)))
        for _ in 0..<100 where !started { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(started)
        navigation.update(
            root: URL(fileURLWithPath: "/other"), gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        for _ in 0..<100 where !cancelled { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(outline.numberOfRows, 4)
    }

    @MainActor
    func testEmptyFileScopesKeepRepositorySectionsAndRespectCollapse() throws {
        let (files, outline) = try mount()
        let navigation = files.repositoryNavigation
        files.setRoot(root, changes: [:], changedOnly: true)
        XCTAssertEqual(outline.numberOfRows, 4)
        XCTAssertEqual(try button(2, in: outline).title, sidebarString("Changed files"))
        let message = try XCTUnwrap(outline.view(atColumn: 0, row: 3, makeIfNecessary: true) as? NSTextField)
        XCTAssertEqual(message.stringValue, sidebarString("No changed files."))
        outline.collapseItem(navigation.files)
        files.setRoot(root, changes: [root.appendingPathComponent("Guide.md").path: .modified], changedOnly: true)
        XCTAssertEqual(outline.numberOfRows, 3)
        files.showShortcuts([], in: root, changes: [:], title: "Favorites", emptyText: "None", forceReload: false)
        XCTAssertEqual(try button(2, in: outline).title, "Favorites")
        XCTAssertEqual(outline.numberOfRows, 4)
    }
}

extension RepositoryNavigationTests {
    @MainActor
    func testResumeOnlyUsesFreshOpenPullInTheVerifiedRepositoryAndRespectsClearMenu() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sidebar = ReviewSidebar(defaults: defaults)
        let navigation = sidebar.repositoryNavigation
        _ = sidebar.view
        let outline = sidebar.fileList
        navigation.readPulls = { _, _ in
            XCTFail("Restoration must stay offline")
            return []
        }
        navigation.update(root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        navigation.remember(pull)
        await Task.yield()
        let stored = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.values.first as? Int, pull.number)
        XCTAssertFalse(stored.description.contains("org/docs"))
        XCTAssertFalse(stored.description.contains(root.path))
        XCTAssertTrue(WorkspaceFiles.hasRecents(defaults: defaults))

        func fresh(_ number: Int, _ repo: String = "org/docs") -> GitHubReviewClient.Pull {
            .init(
                number: number, title: "Current title", state: "open",
                head: .init(ref: "latest", sha: "xyz", repo: nil),
                base: .init(ref: "main", sha: "123", repo: .init(name: repo)))
        }
        let section = try XCTUnwrap(outline.item(atRow: 1))
        let resume = String(format: localized("resume", table: "RepositoryNavigation"), 42, "Current title")
        let updated = fresh(42)
        var opened: GitHubReviewClient.Pull?
        navigation.onOpenPull = { opened = $0 }
        navigation.update(root: nil, gitHubOrigin: nil, baseline: .workingTree, pullNumber: nil)
        navigation.update(root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        func show(_ list: [GitHubReviewClient.Pull]) async throws -> NSButton {
            navigation.readPulls = { _, _ in list }
            outline.collapseItem(section)
            outline.expandItem(section)
            for _ in 0..<100 {
                if let row = outline.item(atRow: 3) as? RepositoryNavigation.Item, case .pull = row.kind {
                    return try button(3, in: outline)
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw GitHubReviewError.noPull
        }
        let other = try await show([fresh(42, "other/project")])
        XCTAssertFalse(other.title.hasPrefix(resume))
        let closed = try await show([fresh(3)])
        XCTAssertTrue(closed.title.hasPrefix("#3"))
        let entry = try await show([fresh(3), updated])
        XCTAssertTrue(entry.title.hasPrefix(resume), entry.title)
        XCTAssertNil(opened)
        entry.performClick(nil)
        XCTAssertEqual(opened, updated)
        navigation.update(root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: 42)
        XCTAssertTrue(try button(3, in: outline).title.hasPrefix("#42  Current title"))
        navigation.update(root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        WorkspaceFiles.clearRecents(defaults: defaults)
        XCTAssertFalse(WorkspaceFiles.hasRecents(defaults: defaults))
        XCTAssertTrue(try button(3, in: outline).title.hasPrefix("#42  Current title"))
        let cleared = try await show([fresh(3), updated])
        XCTAssertTrue(cleared.title.hasPrefix("#3"))
    }

    #if !APP_STORE
        @MainActor
        func testBranchFilterInBusyCheckoutKeepsFocusFileAndExactRef() async throws {
            _ = NSApplication.shared
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let file = root.appendingPathComponent("README.md")
            let git = GitInspection()
            _ = try git.run(["init", "-q", "-b", "main"], in: root)
            func commit(_ title: String) throws {
                try Data("# \(title)\n".utf8).write(to: file)
                _ = try git.run(["add", "README.md"], in: root)
                _ = try git.run(
                    ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", title],
                    in: root)
            }
            try commit("Before")
            let refs = (0..<300).map { String(format: "create refs/remotes/origin/release-%03d HEAD\n", $0) }.joined()
            _ = try git.run(
                ["update-ref", "--stdin"], in: root,
                input: Data((refs + "create refs/heads/origin/release-175 HEAD\n").utf8))
            try commit("After")
            let controller = try ReaderWindow(url: file)
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window)
            window.makeKeyAndOrderFront(nil)
            let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
            let outline = sidebar.fileList
            XCTAssertEqual(sidebar.repositoryNavigation.sections.count, 2)
            let section = try XCTUnwrap(outline.item(atRow: 0))
            outline.expandItem(section)
            for _ in 0..<200 where outline.numberOfRows < 300 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(outline.numberOfRows, 307)
            let content = try XCTUnwrap(window.contentView)
            content.layoutSubtreeIfNeeded()
            XCTAssertTrue(outline.visibleRect.intersects(outline.rect(ofRow: 1)))
            let field = try XCTUnwrap(outline.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSSearchField)
            let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: content.superview)
            let hit = try XCTUnwrap(content.hitTest(point))
            XCTAssertTrue(hit === field || hit.isDescendant(of: field))
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            func type(_ text: String) {
                editor.insertText(text, replacementRange: NSRange(0..<editor.string.utf16.count))
                outline.layoutSubtreeIfNeeded()
                XCTAssertTrue(field.currentEditor() === editor)
            }
            type("no matches")
            XCTAssertEqual(outline.numberOfRows, 5)
            type("RELEASE-175")
            XCTAssertEqual(outline.numberOfRows, 8)
            XCTAssertEqual(try button(3, in: outline).title, "origin/release-175")
            XCTAssertEqual(try button(5, in: outline).title, "origin/release-175")
            XCTAssertEqual(outline.selectedRow, 7)
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            let first = try button(3, in: outline)
            XCTAssertTrue(window.firstResponder === first)
            XCTAssertEqual(first.contentTintColor, .controlAccentColor)
            func key(_ code: UInt16, on view: NSView) throws {
                let event = try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: "",
                        charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: code))
                view.keyDown(with: event)
            }
            try key(125, on: first)
            let second = try button(5, in: outline)
            XCTAssertTrue(window.firstResponder === second)
            try key(53, on: second)
            XCTAssertTrue(field.currentEditor() === editor)
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            XCTAssertEqual(outline.numberOfRows, 307)
            type("release-077")
            XCTAssertEqual(outline.numberOfRows, 6)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            let session = try XCTUnwrap(
                split.splitViewItems.compactMap { $0.viewController as? DocumentReviewSession }.first)
            for _ in 0..<200 where !session.isReady { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(session.baseline, .branch("refs/remotes/origin/release-077"))
            XCTAssertTrue(session.isReady)
            XCTAssertEqual(controller.documentURL, file)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# After\n")
            XCTAssertEqual(try git.run(["branch", "--show-current"], in: root), Data("main\n".utf8))
        }
    #endif
}
