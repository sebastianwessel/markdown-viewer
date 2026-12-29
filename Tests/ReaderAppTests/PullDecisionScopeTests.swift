#if !APP_STORE
    import AppKit
    import XCTest
    @testable import ReaderApp

    final class PullDecisionScopeTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private var page: URL { root.appendingPathComponent("Intake.md") }
        private var companion: URL { root.appendingPathComponent("Termin.md") }
        private var rules: URL { root.appendingPathComponent("Rules.md") }
        private var unrelated: URL { root.appendingPathComponent("Bikes.md") }
        private let intake = """
            # Registration

            Please reserve your ticket within three working days.
            See [the invitation](Termin.md) and [the policy](Rules.md).
            """
        private let notice = "# Einladung\n\nBitte reservieren Sie innerhalb von drei Werktagen."
        private var base = ""
        private var head = ""

        @discardableResult
        private func git(_ args: String...) throws -> String {
            let bytes = try GitInspection().run(
                ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + args, in: root)
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try git("init", "-q", "-b", "main")
            try git("remote", "add", "origin", "git@github.com:editor/docs.git")
            try Data("# Policy\n\nMembers have three working days to reserve a ticket.".utf8).write(to: rules)
            try git("add", ".")
            try git("commit", "-qm", "Rules")
            base = try git("rev-parse", "HEAD")
            try git("checkout", "-qb", "invitations")
            try Data(intake.utf8).write(to: page)
            try Data(notice.utf8).write(to: companion)
            try Data("# Cycling\n\nUse the repair station by the river.".utf8).write(to: unrelated)
            try git("add", ".")
            try git("commit", "-qm", "Publish invitations")
            head = try git("rev-parse", "HEAD")
        }

        override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

        private var pull: GitHubReviewClient.Pull {
            let repo = GitHubReviewClient.Pull.Branch.Repository(name: "editor/docs")
            return GitHubReviewClient.Pull(
                number: 12, title: "Invitations", state: "open",
                head: .init(ref: "invitations", sha: head, repo: repo), base: .init(ref: "main", sha: base, repo: repo))
        }

        private func scope(path: String = "Intake.md", current: Bool = false, scan: Bool = false) async throws
            -> PullDecisionScope
        {
            let snapshot = try await GitInspection().snapshot(for: page, baseline: .branch("refs/heads/main"))
            func comment(_ id: Int, _ body: String, replyTo: Int? = nil) -> PullRequestComment {
                .init(
                    id: id, path: path, body: body, user: nil, line: current ? 3 : nil, originalLine: 3,
                    side: "RIGHT", commit: current ? head : base, startLine: nil, startSide: nil,
                    kind: "line", inReplyTo: replyTo)
            }
            return try await PullDecisionScope.load(
                root: root, pull: pull, snapshot: snapshot, reply: comment(10, "Allow five working days.", replyTo: 9),
                question: comment(9, "How long do we hold a ticket?"), relatedRoot: scan ? root : nil)
        }

        func testOutdatedThreadUsesCurrentFilesAndExplicitApprovalForExtraPages() async throws {
            let changed = try await scope()
            XCTAssertTrue(changed.outdated)
            XCTAssertEqual(changed.files, [page, companion, unrelated])
            XCTAssertEqual(changed.suggested, [page, companion])
            XCTAssertEqual(changed.sizes[companion], notice.utf8.count)
            XCTAssertFalse(changed.canSelect([page, rules]))
            XCTAssertFalse(changed.canSelect([companion]))

            let expanded = try await scope(current: true, scan: true)
            XCTAssertFalse(expanded.outdated)
            XCTAssertTrue(expanded.related.contains(rules))
            XCTAssertFalse(expanded.suggested.contains(rules))
            let project = try await expanded.project(selecting: [page, companion, rules])
            XCTAssertEqual(project.files.map(\.url), [page, companion, rules])
            XCTAssertEqual(project.files.first?.bytes, Data(intake.utf8))
            XCTAssertTrue(project.current)
        }

        private func reject(_ reason: PullUpdateError, operation: () async throws -> Void) async throws {
            do {
                try await operation()
                XCTFail("Accepted stale evidence")
            } catch let error as PullUpdateError {
                XCTAssertEqual(error, reason)
            }
        }

        func testRevalidatesExactBytesIndexAndBranchAtSameHead() async throws {
            let initial = try await scope()
            try Data("Local edit".utf8).write(to: companion)
            try await reject(.updateChanged) { _ = try await initial.project(selecting: [self.page, self.companion]) }
            try git("add", "Termin.md")
            try Data(notice.utf8).write(to: companion)
            try await reject(.updateChanged) { _ = try await initial.project(selecting: [self.page, self.companion]) }
            let reduced = try await scope()
            XCTAssertTrue(reduced.partial)
            XCTAssertFalse(reduced.files.contains(companion))
            _ = try await initial.project(selecting: [page])
            try git("checkout", "-qb", "another")
            try await reject(.checkoutRequired) { _ = try await initial.project(selecting: [self.page]) }
        }

        @MainActor
        func testBranchRecoveryDistinguishesOpenEditorsFromAnOutdatedReview() {
            let editor = PullDecisionReview.recovery(for: PullRequestWorkspaceError.checkoutWriter, canCheckout: true)
            XCTAssertEqual(editor.message, pullRequestString("checkoutWriter"))
            XCTAssertEqual(editor.action, .retry)

            let changed = PullDecisionReview.recovery(for: PullCheckoutError.checkoutChanged, canCheckout: true)
            XCTAssertEqual(changed.message, pullRequestString("checkoutChanged"))
            XCTAssertNil(changed.action)

            let interrupted = PullDecisionReview.recovery(for: PullCheckoutError.checkoutFetchFailed, canCheckout: true)
            XCTAssertEqual(interrupted.message, pullRequestString("checkoutFetchFailed"))
            XCTAssertEqual(interrupted.action, .retry)
        }

        @MainActor
        func testRetryAfterCheckoutMismatchIsReadOnlyAndKeepsOnlyPreviouslyChosenFiles() async throws {
            _ = NSApplication.shared
            let snapshot = try await GitInspection().snapshot(for: page, baseline: .branch("refs/heads/main"))
            func entry(_ id: Int, _ text: String, replyTo: Int? = nil) -> PullRequestComment {
                .init(
                    id: id, path: page.lastPathComponent, body: text, user: nil, line: 3, originalLine: 3,
                    side: "RIGHT", commit: head, startLine: nil, startSide: nil, kind: "line", inReplyTo: replyTo)
            }
            let answer = entry(10, "Allow five working days.", replyTo: 9)
            let discussion = try XCTUnwrap(
                PullDiscussion(
                    PullRequestComments(
                        target: try PullRequestTarget(input: "#12", repository: "editor/docs"),
                        pull: pull, canCompare: true, isCheckedOut: true,
                        items: [entry(9, "When do we confirm?"), answer], login: "editor"),
                    root: 9))
            let writers = WritingSessions()
            var current = true
            let model = PullDecisionReview(
                discussion: discussion, reply: answer, root: root, relatedRoot: root, snapshot: snapshot,
                destination: "Local", writers: writers, current: { current })
            func waitForCompletion() async throws {
                for _ in 0..<600 where model.loading { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertFalse(model.loading)
            }
            model.load()
            XCTAssertEqual(model.activity, .files)
            XCTAssertTrue(model.canCancel)
            model.close()
            try await waitForCompletion()
            XCTAssertNil(model.scope)
            XCTAssertNil(model.message)
            let host = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 680),
                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.makeKeyAndOrderFront(nil)
            defer {
                model.close()
                host.close()
            }
            model.present(on: host) { result in XCTAssertNil(result) }
            let panel = try XCTUnwrap(host.attachedSheet)
            try await waitForCompletion()
            XCTAssertNotNil(model.scope)
            try await captureExploreWindow(panel, named: "pull-decision-documents")
            XCTAssertGreaterThanOrEqual(panel.contentLayoutRect.height, panel.contentMinSize.height)
            panel.setContentSize(NSSize(width: 380, height: 340))
            try await captureExploreWindow(panel, named: "pull-decision-compact")
            XCTAssertLessThanOrEqual(panel.frame.width, host.frame.width)
            let key = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            _ = panel.performKeyEquivalent(with: key)
            XCTAssertFalse(model.loading)
            XCTAssertTrue(host.attachedSheet === panel)
            model.selected = [page]
            try git("checkout", "-qb", "another")
            model.suggest()
            try await waitForCompletion()
            XCTAssertEqual(model.recovery, .checkout)
            XCTAssertNil(model.scope)
            try await captureExploreWindow(panel, named: "pull-decision-checkout")
            model.load()
            try await waitForCompletion()
            XCTAssertEqual(try git("branch", "--show-current"), "another")
            XCTAssertEqual(model.recovery, .checkout)
            try git("checkout", "-q", "invitations")
            model.load()
            try await waitForCompletion()
            XCTAssertNil(model.recovery)
            XCTAssertNotNil(model.scope)
            XCTAssertEqual(model.selected, [page])

            current = false
            model.suggest()
            XCTAssertFalse(model.loading)
            XCTAssertNil(model.scope)
            XCTAssertNil(model.recovery)
            XCTAssertEqual(model.message, decisionString("stale"))
            try await captureExploreWindow(panel, named: "pull-decision-stale")
        }

        @MainActor
        func testDecisionOpensWorkingCopiesInSiblingTabsAndPreservesPullForPublication() async throws {
            try await exerciseDecision(changedDuringApproval: false)
        }

        @MainActor
        func testDecisionChangedDuringApprovalCannotOpenAnyDraft() async throws {
            try await exerciseDecision(changedDuringApproval: true)
        }

        @MainActor
        private func exerciseDecision(changedDuringApproval: Bool) async throws {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit sheets require a desktop session.")
            _ = NSApplication.shared
            let scope = try await scope()
            let project = try await scope.project(selecting: [page, companion])
            // beginPullReview can fetch feedback. Keep this test entirely local.
            try git("remote", "remove", "origin")
            let sessions = WritingSessions()
            let owner = try ReaderWindow(root: root, document: page)
            let host = try XCTUnwrap(owner.window)
            host.setContentSize(NSSize(width: 1280, height: 780))
            owner.writingSessions = sessions
            var siblings = [ReaderWindow]()
            defer {
                owner.onOpenSourceTab = nil
                owner.activeAssistant?.proposalReview?.close()
                for sibling in siblings { sibling.close() }
                owner.close()
            }
            owner.onOpenSourceTab = { [root] url in
                guard let reader = try? ReaderWindow(root: root, document: url), let window = reader.window else {
                    return nil
                }
                reader.writingSessions = sessions
                reader.onEditMarkdown = { _, _, _ in }
                host.addTabbedWindow(window, ordered: .above)
                reader.showWindow(nil)
                siblings.append(reader)
                return reader
            }
            func waitForState(_ condition: () -> Bool, line: UInt = #line) async throws {
                // A fixture watchdog only. The assertions concern user-visible state.
                let deadline = ContinuousClock.now.advanced(by: .seconds(15))
                while !condition() && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertTrue(condition(), line: line)
            }
            owner.showWindow(nil)
            let target = GitComparisonBranch(ref: "refs/heads/main", name: "main", isRemote: false, pinnedCommit: base)
            owner.beginPullReview(in: root, target: target, pull: pull)
            try await waitForState { owner.reviewContent != nil && owner.activeAssistant?.panel.ready == true }
            owner.closeReviewBrief()
            let chat = try XCTUnwrap(owner.activeAssistant)
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            chat.services.defaults = defaults
            chat.services.availability = { .available }
            chat.services.discover = { [] }
            chat.services.confirm = { _, _ in .cancel }
            chat.services.answer = { _, _ in throw CocoaError(.fileReadNoPermission) }
            chat.services.localAnswer = { prompt in
                XCTAssertTrue(prompt.contains("Allow five working days"))
                return """
                    {"summary":"Longer reservation window","changes":[
                    {"file":1,"before":"three working days","after":"five working days","reason":"Ticket policy"},
                    {"file":2,"before":"drei Werktagen","after":"fünf Werktagen","reason":"Einladung"}]}
                    """
            }
            chat.rescan()
            try await waitForState { chat.panel.ready }
            let picker = chat.panel.providers
            picker.selectItem(withTitle: AssistantModel.onDevice.title)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            try await waitForState { chat.decisionDestination != nil }
            var threadCurrent = true
            chat.proposeDecision(
                question: "How long do we hold a ticket?", answer: "Allow five working days.",
                project: project, check: { threadCurrent })
            try await waitForState { chat.proposalReview != nil }
            let review = try XCTUnwrap(chat.proposalReview)
            // This verified discussion does not grant ordinary editing rights in a PR preview.
            XCTAssertFalse(chat.allowsProposals)
            XCTAssertTrue(chat.analysis.canReviewEdit(at: 0))
            XCTAssertFalse(chat.analysis.canAdjust(0))
            XCTAssertEqual(Set(review.files.map(\.id)), [page, companion])
            XCTAssertTrue(siblings.isEmpty)
            let selection = review.selected
            review.close(.OK)
            XCTAssertEqual(review.verificationState, .checking)
            XCTAssertFalse(review.canConfirm)
            review.stopChecking()
            await Task.yield()
            XCTAssertEqual(review.verificationState, .stopped)
            XCTAssertEqual(review.selected, selection)
            XCTAssertTrue(review.canConfirm)
            XCTAssertFalse(chat.analysis.stale)
            XCTAssertTrue(siblings.isEmpty)
            threadCurrent = !changedDuringApproval
            review.close(.OK)
            if changedDuringApproval {
                try await waitForState { chat.analysis.stale }
                XCTAssertTrue(siblings.isEmpty)
            } else {
                try await waitForState { siblings.count == 2 && siblings.allSatisfy { $0.writer?.hasChanges == true } }
                XCTAssertEqual(Set(siblings.compactMap(\.documentURL)), [page, companion])
                for sibling in siblings {
                    let writer = try XCTUnwrap(sibling.writer)
                    XCTAssertTrue(writer.reviewOrigin === owner)
                    XCTAssertEqual(writer.reviewPull, pull)
                    XCTAssertTrue(
                        writer.editor.string.contains(
                            sibling.documentURL == page ? "five working days" : "fünf Werktagen"))
                    XCTAssertNil(sibling.window?.attachedSheet)
                }
            }
            XCTAssertNil(owner.writer)
            XCTAssertEqual(owner.documentURL, page)
            XCTAssertEqual(owner.activePull, pull)
            XCTAssertTrue(owner.activeAssistant === chat)
            XCTAssertTrue(project.current)
            for sibling in siblings {
                let writer = try XCTUnwrap(sibling.writer)
                var saved: Bool?
                writer.save(asCopy: false) { saved = $0 }
                try await waitForState { saved != nil }
                XCTAssertEqual(saved, true)
                XCTAssertTrue(writer.reviewOrigin === owner)
                XCTAssertEqual(writer.reviewPull, pull)
                XCTAssertFalse(writer.hasChanges)
                let file = try XCTUnwrap(writer.draft.fileURL)
                XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), writer.editor.string)
            }
        }

        func testSelectionUsesCombinedByteBudgetAndRejectsChangedFileMode() async throws {
            try Data(repeating: 65, count: AssistantProject.maxBytes - intake.utf8.count + 1).write(to: companion)
            try git("add", "Termin.md")
            try git("commit", "-qm", "Expand invitation")
            head = try git("rev-parse", "HEAD")
            let result = try await scope()
            XCTAssertTrue(result.files.contains(companion))
            XCTAssertFalse(result.canSelect([page, companion]))
            XCTAssertTrue(result.canSelect([page]))
            XCTAssertEqual(result.suggested, [page])
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: page.path)
            try await reject(.updateChanged) { _ = try await result.project(selecting: [self.page]) }
        }

        func testRejectsDeletedPrimaryAndDoesNotFollowReplacedCompanion() async throws {
            try FileManager.default.removeItem(at: companion)
            try FileManager.default.createSymbolicLink(at: companion, withDestinationURL: rules)
            let reduced = try await scope()
            XCTAssertFalse(reduced.files.contains(companion))
            XCTAssertTrue(reduced.partial)
            try git("rm", "-qf", "Rules.md")
            try git("commit", "-qm", "Remove policy")
            head = try git("rev-parse", "HEAD")
            try await reject(.updateChanged) { _ = try await self.scope(path: "Rules.md") }
        }
    }
#endif
