#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class PullReviewTabTests: XCTestCase {
        private struct Project {
            let folder: URL
            let checkout: URL
            let docs: URL
            let file: URL
            let target: GitComparisonBranch
            let pull: GitHubReviewClient.Pull
        }

        private func project() throws -> Project {
            _ = NSApplication.shared
            let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            let checkout = folder.appendingPathComponent("Manual", isDirectory: true)
            let docs = checkout.appendingPathComponent("docs", isDirectory: true)
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
            // Both the parent and child are repositories. Neither has a remote.
            let git = GitInspection()
            _ = try git.run(["init", "-q", "-b", "main"], in: folder)
            @discardableResult
            func run(_ arguments: String...) throws -> String {
                let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
                let output = try git.run(identity + arguments, in: checkout)
                return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
            }
            let file = docs.appendingPathComponent("Runbook.md")
            try run("init", "-q", "-b", "main")
            try Data("Wait 30 seconds.\n".utf8).write(to: file)
            try run("add", "docs/Runbook.md")
            try run("commit", "-qm", "Start")
            let base = try run("rev-parse", "HEAD")
            try run("checkout", "-qb", "limits")
            try Data("Wait 45 seconds.\n".utf8).write(to: file)
            try run("commit", "-qam", "Update the delay")
            let head = try run("rev-parse", "HEAD")
            try run("checkout", "-q", "main")
            let target = GitComparisonBranch(ref: "refs/heads/main", name: "main", isRemote: false, pinnedCommit: base)
            let pull = GitHubReviewClient.Pull(
                number: 42, title: "Update the delay", state: "open",
                head: .init(ref: "limits", sha: head, repo: nil),
                base: .init(ref: "main", sha: base, repo: .init(name: "author/manual")))
            return Project(folder: folder, checkout: checkout, docs: docs, file: file, target: target, pull: pull)
        }

        func testReviewFromSavedFileDraftUsesNestedCheckoutAndPreservesParentGrant() async throws {
            try await exerciseReview(untitled: false)
        }

        func testReviewBesideUntitledDraftKeepsNarrowFolderAndUndo() async throws {
            try await exerciseReview(untitled: true)
        }

        private func exerciseReview(untitled: Bool) async throws {
            let project = try project()
            let root = untitled ? project.docs : project.folder
            let owner = try ReaderWindow(root: root, document: untitled ? nil : project.file)
            let sessions = WritingSessions()
            let draft = try untitled ? MarkdownDraft() : MarkdownDraft(contentsOf: project.file)
            let writer = sessions.show(draft, directory: project.docs, owner: owner)
            let original = writer.editor.string
            XCTAssertTrue(writer.editor.insertLiteral("Private draft. ", replacing: NSRange()))
            let text = writer.editor.string
            let selection = writer.editor.selectedRange()
            owner.showWorkspace(.comments)
            let window = try XCTUnwrap(owner.window)
            var children = [ReaderWindow]()
            defer {
                owner.onOpenReviewTab = nil
                for child in children { child.close() }
                owner.close()
            }
            owner.onOpenEmptyTab = {
                XCTFail("An ordinary empty tab would use the wrong checkout")
                return nil
            }
            owner.onOpenReviewTab = { [weak owner] folder in
                XCTAssertEqual(folder, untitled ? project.docs : project.checkout)
                guard let child = try? ReaderWindow(root: folder), let tab = child.window else { return nil }
                child.inheritProjectAccess(from: owner)
                child.localReview.cancel()
                child.localReview.ready = { false }
                window.addTabbedWindow(tab, ordered: .above)
                children.append(child)
                return child
            }
            owner.beginPullReview(in: project.folder, target: project.target, pull: project.pull)
            XCTAssertTrue(children.isEmpty)
            owner.beginPullReview(in: project.checkout, target: project.target, pull: project.pull)
            XCTAssertEqual(children.count, 1)
            let child = try XCTUnwrap(children.first)
            for _ in 0..<300 where child.activePull == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(child.activePull, project.pull)
            XCTAssertEqual(child.repositoryRoot, project.checkout)
            XCTAssertEqual(child.documentURL, project.file)
            XCTAssertEqual(child.openedProjectRoot, root)
            XCTAssertEqual(child.projectIdentity, owner.projectIdentity)
            XCTAssertEqual(child.comparison.summaryInput?.snapshot.new, Data("Wait 45 seconds.\n".utf8))
            XCTAssertEqual(owner.workspaceDestination, .comments)
            XCTAssertTrue(owner.writer === writer)
            XCTAssertEqual(owner.treeRoot, root)
            XCTAssertEqual(owner.documentURL, untitled ? nil : project.file)
            XCTAssertTrue(writer.hasChanges)
            XCTAssertEqual(writer.editor.string, text)
            XCTAssertEqual(writer.editor.selectedRange(), selection)
            XCTAssertEqual(try Data(contentsOf: project.file), Data("Wait 30 seconds.\n".utf8))
            owner.showWorkspace(.work)
            try XCTUnwrap(writer.editor.undoManager).undo()
            XCTAssertEqual(writer.editor.string, original)
        }

        func testLocalSaveIsNamedInWorkCommentsAndPullRequestsBeforeAnyWrite() async throws {
            let project = try project()
            _ = try GitInspection().run(
                ["remote", "add", "origin", "https://github.com/author/manual.git"], in: project.checkout)
            let owner = try ReaderWindow(root: project.docs, document: project.file)
            let sessions = WritingSessions()
            defer {
                owner.close()
                withExtendedLifetime(sessions) {}
            }
            owner.onOpenReviewTab = { _ in nil }
            let window = try XCTUnwrap(owner.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: 940, height: 610))
            owner.showWindow(nil)
            for _ in 0..<300 where !owner.canReviewGitHub { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(owner.gitHubOrigin, "author/manual")
            let original = try Data(contentsOf: project.file)
            let writer = try sessions.show(MarkdownDraft(contentsOf: project.file), owner: owner)
            XCTAssertTrue(writer.editor.insertLiteral("Please ", replacing: NSRange()))
            let review = NSMenu()
            for destination in [ReaderWorkspaceDestination.work, .comments, .reviews] {
                owner.showWorkspace(destination)
                XCTAssertEqual(owner.workspaceDestination, destination)
                owner.populateReviewMenu(review)
                let open = try XCTUnwrap(review.items.first { $0.action == #selector(ReaderWindow.reviewPullRequest) })
                XCTAssertTrue(owner.validateMenuItem(open))
                let create = try XCTUnwrap(
                    review.items.first { $0.action == #selector(ReaderWindow.createPullFromFiles) })
                XCTAssertTrue(owner.validateMenuItem(create))
                XCTAssertEqual(create.title, workspaceAction("saveCreate"))
                let update = try XCTUnwrap(
                    review.items.first { $0.action == #selector(ReaderWindow.updatePullRequest) })
                XCTAssertTrue(owner.validateMenuItem(update))
                XCTAssertEqual(update.title, workspaceAction("saveUpdate"))
                XCTAssertEqual(try Data(contentsOf: project.file), original)
            }
            try await captureExploreWindow(window, named: "pull-start-draft")
            let saved = await withCheckedContinuation { result in
                writer.write(to: project.file) { result.resume(returning: $0) }
            }
            XCTAssertTrue(saved)
            XCTAssertEqual(owner.workspaceDestination, .reviews)
            let create = try XCTUnwrap(review.items.first { $0.action == #selector(ReaderWindow.createPullFromFiles) })
            XCTAssertTrue(owner.validateMenuItem(create))
            XCTAssertEqual(create.title, pullRequestString("createFromFiles"))
            XCTAssertFalse(writer.hasChanges)
        }

        func testLateFolderLookupCannotNavigateOverANewUntitledDraft() async throws {
            let project = try project()
            let owner = try ReaderWindow(root: project.checkout)
            defer { owner.close() }
            owner.beginPullReview(in: project.checkout, target: project.target, pull: project.pull)
            let sessions = WritingSessions()
            let writer = sessions.show(directory: project.docs, owner: owner)
            XCTAssertTrue(writer.editor.insertLiteral("Private text", replacing: NSRange()))
            for _ in 0..<300 where owner.repositoryStatus.scanning {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(owner.repositoryStatus.scanning)
            XCTAssertFalse(owner.repositoryStatus.isLoading)
            XCTAssertTrue(owner.writer === writer)
            XCTAssertNil(owner.documentURL)
            XCTAssertFalse(owner.comparison.isActive)
            XCTAssertEqual(writer.editor.string, "Private text")
        }
    }
#endif
