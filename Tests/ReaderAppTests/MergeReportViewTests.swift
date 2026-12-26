#if !APP_STORE
    import SwiftUI
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class MergeReportViewTests: XCTestCase {
        private func wait(until ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(25))
            while !ready() {
                guard ContinuousClock.now < deadline else { throw CocoaError(.userCancelled) }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        private func descendants(in view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants(in: $0) }
        }

        /// Exercise the actual report host at both widths. Measure horizontal
        /// overflow independently from scrolling down the decision or diff.
        private func inspect(_ window: NSWindow, name: String, compact: Bool) async throws {
            let size = NSSize(width: compact ? 368 : 920, height: compact ? 720 : 920)
            window.appearance = NSAppearance(named: compact ? .darkAqua : .aqua)
            window.setContentSize(size)
            let host = try XCTUnwrap(window.contentView)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(180))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, size.width, accuracy: 1, name)
            let views = descendants(in: host).filter { !$0.isHiddenOrHasHiddenAncestor }
            let scrolls = views.compactMap { $0 as? NSScrollView }
            let primary = try XCTUnwrap(scrolls.max { $0.bounds.width < $1.bounds.width }, name)
            let document = try XCTUnwrap(primary.documentView)
            XCTAssertGreaterThan(document.bounds.height, 120, name)
            XCTAssertLessThanOrEqual(document.bounds.width, host.bounds.width + 1, name)
            for button in views.compactMap({ $0 as? NSButton })
            where button.identifier?.rawValue == "MergeReasoningAction" {
                let frame = button.convert(button.bounds, to: host)
                XCTAssertGreaterThanOrEqual(frame.minX, -1, name)
                XCTAssertLessThanOrEqual(frame.maxX, size.width + 1, name)
                XCTAssertGreaterThan(frame.height, 12, name)
                XCTAssertEqual(button.accessibilityLabel(), mergeReasoningString("explain"))
            }
            try await captureExploreWindow(window, named: "merge-" + name + (compact ? "-narrow-dark" : ""))
        }

        /// Find the reader's own Compare passages button, never a global
        /// accessibility target or a screen coordinate in another window.
        private func compareButton(in node: any NSAccessibilityProtocol, depth: Int = 0)
            -> (any NSAccessibilityProtocol)?
        {
            guard depth < 24 else { return nil }
            if node.accessibilityRole() == .button,
                node.accessibilityLabel() == evidenceString("compare")
                    || node.accessibilityTitle() == evidenceString("compare")
            {
                return node
            }
            for child in node.accessibilityChildren() ?? [] {
                if let element = child as? any NSAccessibilityProtocol,
                    let result = compareButton(in: element, depth: depth + 1)
                {
                    return result
                }
            }
            return nil
        }

        private func inspectEvidence(
            _ pages: EvidencePages, conflict: MergeConflict, plan: MergePlan, root: URL
        ) async throws {
            let items = [pages.source] + pages.related
            let versions = [
                (plan.head, conflict.proposed, conflict.line),
                (plan.target, conflict.team, conflict.teamLine),
                (plan.base, conflict.original, conflict.originalLine),
            ]
            XCTAssertEqual(pages.revision, plan.head)
            XCTAssertEqual(pages.citations.count, versions.count)
            XCTAssertEqual(items.count, versions.count)
            let papers = EvidencePapers(
                source: pages.source, related: pages.related, focus: nil, revision: pages.revision)
            XCTAssertEqual(papers.pages, [[0], [1], [2]])
            for (index, (commit, excerpt, line)) in versions.enumerated() {
                let item = try XCTUnwrap(items.indices.contains(index) ? items[index] : nil)
                let citation = try XCTUnwrap(pages.citations.indices.contains(index) ? pages.citations[index] : nil)
                let bytes = try GitInspection().run(["show", commit + ":" + conflict.path], in: root)
                XCTAssertEqual(item.bytes, bytes)
                XCTAssertEqual(item.sourceLine, line)
                XCTAssertEqual(item.url, root.appendingPathComponent(conflict.path))
                XCTAssertEqual(item.quote, excerpt)
                XCTAssertEqual(citation.kind, .revision)
                XCTAssertEqual(citation.location, String(commit.prefix(8)) + " · \(line)")
                let document = try XCTUnwrap(papers.document(at: index))
                XCTAssertTrue(document.text.utf8.elementsEqual(bytes))
                XCTAssertEqual((document.text as NSString).substring(with: document.active), excerpt)
            }

            var closed = false
            let canvas = pages.canvas(
                returningTo: mergeText("decision"), close: { closed = true },
                open: { _ in XCTFail("No working file should open while inspecting revisions") })
            let view = NSHostingView(rootView: canvas)
            view.sizingOptions = []
            let window = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderFront(nil)
            defer { window.close() }
            func viewport() -> EvidenceViewport? {
                descendants(in: view).compactMap { $0 as? EvidenceViewport }.first
            }
            try await wait { viewport()?.pageFrames.count == 3 }
            let board = try XCTUnwrap(viewport())
            XCTAssertTrue(board.pageFrames.values.allSatisfy { !$0.isEmpty })
            XCTAssertEqual(board.accessibilityLabel(), evidenceString("compare"))
            try await captureExploreWindow(window, named: "merge-evidence")
            board.read(1)
            try await wait { view.rootView.backTitle == localized("Back") + " · " + evidenceString("compare") }
            try await captureExploreWindow(window, named: "merge-evidence-target")
            view.rootView.goBack()
            XCTAssertFalse(closed)
            view.rootView.goBack()
            XCTAssertTrue(closed)
        }

        func testEmphasisIsReadableWhileDifferentDestinationsAndMarkupStayExplicit() {
            let pair = MergeWording.passages("Make **three** copies.", "Make **two** copies.")
            XCTAssertEqual(String(pair.0.characters), "Make three copies.")
            XCTAssertEqual(String(pair.1.characters), "Make two copies.")
            for (proposed, prior) in [
                ("[Directions](gate-a.md)", "[Directions](gate-b.md)"),
                ("**Check** the seal", "Check **the seal**"),
                ("<img src='photo'>", "Photo"),
            ] {
                let difference = MergeWording.passages(proposed, prior)
                XCTAssertEqual(String(difference.0.characters), proposed)
                XCTAssertEqual(String(difference.1.characters), prior)
                XCTAssertNil(difference.0.link)
                XCTAssertNil(difference.0.imageURL)
            }
        }

        func testAccountChangeRejectsStalePreviewAndKeepsChoicesPrivate() async throws {
            let fixture = try MergeDeliveryTests.Fixture(atlas: true)
            defer { try? FileManager.default.removeItem(at: fixture.folder) }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let pull = try XCTUnwrap(fixture.pull)
            func load() async throws -> MergeReview {
                let review = MergeReview(
                    pull: pull, root: fixture.root, grant: fixture.root, defaults: defaults,
                    delivery: fixture.delivery())
                review.start(explicit: true)
                try await wait { review.activity == nil }
                XCTAssertTrue(review.canDecide)
                return review
            }
            let owner = try await load()
            let decision = try XCTUnwrap(owner.outstanding.first)
            owner.begin()
            owner.choose(decision.team, for: decision)
            try await wait { owner.activity == nil }
            XCTAssertTrue(owner.canSend)
            let original = fixture.account
            fixture.account += 1
            owner.publish()
            try await wait { owner.activity == nil }
            XCTAssertTrue(owner.stale)
            XCTAssertFalse(owner.canSend)
            XCTAssertNil(owner.receipt)
            let other = try await load()
            XCTAssertTrue(other.choices.isEmpty)
            XCTAssertEqual(other.outstanding.first?.id, decision.id)
            fixture.account = original
            let resumed = try await load()
            XCTAssertEqual(resumed.choices[decision.id], decision.team)
            XCTAssertNil(resumed.candidate)
            XCTAssertFalse(resumed.canSend)
            XCTAssertTrue(fixture.submitted.isEmpty)
        }

        func testReopeningRestoresPrivateTextOnlyAfterVerifyingScopeAccountAndRevisions() async throws {
            let fixture = try MergeDeliveryTests.Fixture(atlas: true)
            defer { try? FileManager.default.removeItem(at: fixture.folder) }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let pull = try XCTUnwrap(fixture.pull)
            let review = MergeReview(
                pull: pull, root: fixture.root, grant: fixture.root, defaults: defaults, delivery: fixture.delivery())
            XCTAssertTrue(review.matchesScope(root: fixture.root, grant: fixture.root))
            XCTAssertFalse(review.matchesScope(root: fixture.root, grant: nil))
            XCTAssertFalse(
                review.matchesScope(root: fixture.root, grant: fixture.root.appendingPathComponent("operations")))
            review.start()
            try await wait { review.activity == nil }
            let item = try XCTUnwrap(review.outstanding.first)
            review.show(item)
            review.draft("Unsent **wording**", for: item.id)
            review.summary = "Private summary"

            review.start()
            XCTAssertNil(review.plan)
            XCTAssertTrue(review.drafts.isEmpty)
            review.cancel()
            XCTAssertNil(review.plan)
            XCTAssertNil(review.readiness)
            XCTAssertFalse(review.canSend)
            review.start()
            review.show(item)
            try await wait { review.activity == nil }
            XCTAssertEqual(review.route, .decide(item.id))
            XCTAssertEqual(review.drafts[item.id], "Unsent **wording**")
            XCTAssertEqual(review.summary, "Private summary")

            fixture.account += 1
            review.start()
            try await wait { review.activity == nil }
            XCTAssertEqual(review.readiness?.pin.account, fixture.account)
            XCTAssertNil(review.drafts[item.id])
            XCTAssertNotEqual(review.summary, "Private summary")
            review.checkAccount("different-viewer")
            XCTAssertNil(review.plan)
            XCTAssertFalse(review.canDecide)
            XCTAssertNil(review.receipt)
            XCTAssertTrue(fixture.submitted.isEmpty)
        }

        func testSelectionReturnsToThePinnedReportFromAnotherTab() async throws {
            _ = NSApplication.shared
            let fixture = try MergeDeliveryTests.Fixture(atlas: true)
            defer { try? FileManager.default.removeItem(at: fixture.folder) }
            let pull = try XCTUnwrap(fixture.pull)
            let file = fixture.root.appendingPathComponent("operations/rollback.md")
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let review = MergeReview(
                pull: pull, root: fixture.root, grant: fixture.root, defaults: defaults, delivery: fixture.delivery())
            review.start(explicit: true)
            try await wait { review.activity == nil }
            let conflict = try XCTUnwrap(review.outstanding.first)
            // Disable remote discovery before mounting the production reader.
            // Feedback refresh must never contact GitHub for a synthetic PR.
            try fixture.git("remote", "remove", "origin")
            let owner = try ReaderWindow(root: fixture.root)
            let sibling = try ReaderWindow(root: fixture.root)
            defer {
                owner.onOpenEmptyTab = nil
                sibling.close()
                owner.close()
            }
            owner.mergeReview = review
            let window = try XCTUnwrap(owner.window)
            let tab = try XCTUnwrap(sibling.window)
            for reader in [owner, sibling] {
                reader.localReview.cancel()
                reader.localReview.ready = { false }
                reader.window?.setFrameAutosaveName("")
                reader.window?.setContentSize(NSSize(width: 1280, height: 800))
            }
            window.makeKeyAndOrderFront(nil)
            let target = GitComparisonBranch(
                ref: "refs/remotes/origin/main", name: pull.base.ref, isRemote: true, pinnedCommit: pull.base.sha)
            owner.beginPullReview(in: fixture.root, target: target, pull: pull)
            try await wait { owner.pullReport?.merge === review && review.activity == nil }
            let host = try XCTUnwrap(owner.reviewContent as? InspectorHost<PullReviewReportView>)
            owner.onOpenEmptyTab = {
                window.addTabbedWindow(tab, ordered: .above)
                sibling.showWindow(nil)
                return sibling
            }
            host.rootView.openFile(file)
            try await wait { sibling.comparison.isReady && window.tabGroup?.selectedWindow === tab }
            XCTAssertTrue(sibling.mergeSourceWindow === owner)
            XCTAssertNil(sibling.mergeReview)
            let surface = sibling.comparison.focusedReader
            let text = surface.textView
            let range = (text.string as NSString).range(of: "at or above 2%")
            XCTAssertNotEqual(range.location, NSNotFound)
            guard range.location != NSNotFound else { return }
            text.setSelectedRange(range)
            let action = try XCTUnwrap(surface.selectionConflict?())
            XCTAssertEqual(action.title, mergeReasoningString("reviewConflict"))
            text.setSelectedRange((text.string as NSString).range(of: "Record and verify"))
            XCTAssertNil(surface.selectionConflict?())
            action.perform()
            XCTAssertEqual(review.route, .overview)
            text.setSelectedRange(range)
            action.perform()
            try await wait { window.tabGroup?.selectedWindow === window }
            XCTAssertTrue(owner.reviewContent === host)
            XCTAssertEqual(review.route, .decide(conflict.id))
            XCTAssertTrue(fixture.submitted.isEmpty)
        }

        func testAtlasOverviewDecisionAndResult() async throws {
            _ = NSApplication.shared
            let fixture = try MergeDeliveryTests.Fixture(atlas: true)
            defer { try? FileManager.default.removeItem(at: fixture.folder) }
            let pull = try XCTUnwrap(fixture.pull)
            let file = fixture.root.appendingPathComponent("operations/rollback.md")
            let bytes = try Data(contentsOf: file)
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let source = GitComparisonBranch(
                ref: "refs/pull/42/head", name: pull.head.ref, isRemote: true, pinnedCommit: pull.head.sha)
            let target = GitComparisonBranch(
                ref: "refs/remotes/origin/main", name: pull.base.ref, isRemote: true, pinnedCommit: pull.base.sha)
            let snapshot = try await GitInspection().snapshot(
                for: file, baseline: .pair(source: source, target: target),
                context: GitComparisonOptions(root: fixture.root, source: nil, branches: []))
            let report = PullReviewReport(pull: pull, input: .init(id: UUID(), snapshot: snapshot))
            let review = MergeReview(
                pull: pull, root: fixture.root, grant: fixture.root, defaults: defaults, delivery: fixture.delivery())
            report.merge = review
            var inspected: EvidencePages?
            review.inspect = { pages in inspected = pages }
            var feedback = PullRequestComments(
                target: try PullRequestTarget(input: "#42", repository: fixture.repository), pull: pull,
                canCompare: true, isCheckedOut: true, items: [], login: fixture.login)
            feedback.conversation = PullConversation(
                comments: [
                    .init(
                        id: 1, user: .init(login: "author"), state: nil,
                        body: "Should exactly 2% count for the Atlas 2.4 drill in eu-west?",
                        createdAt: nil, submittedAt: nil)
                ], reviews: [])
            report.update(feedback, failed: false)
            let summary = ReviewSummaryModel()
            summary.update(report.input)
            summary.pullNumber = pull.number
            let host = InspectorHost(
                rootView: PullReviewReportView(
                    report: report, summary: summary, openFile: { _ in }, comments: {}, inspect: { _ in },
                    analyze: nil, reply: { _, _ in XCTFail("No message was approved") },
                    reviewDecision: { _ in }, refresh: {}, changeResolution: { _ in }, close: {}))
            host.sizingOptions = []
            let window = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 920, height: 920), styleMask: [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            defer {
                review.cancel()
                window.close()
            }

            review.start(explicit: true)
            try await wait { review.activity == nil && summary.brief != nil }
            let plan = try XCTUnwrap(review.plan, review.failure ?? "No local plan")
            let conflict = try XCTUnwrap(plan.conflicts.first)
            XCTAssertEqual(review.route, .overview)
            XCTAssertEqual(review.outstanding.count, 1)
            XCTAssertEqual(review.readiness?.allowed, true)
            XCTAssertEqual(review.impact[conflict.id]?.proposed, "09:05 UTC")
            XCTAssertEqual(review.impact[conflict.id]?.team, "09:07 UTC")
            for compact in [false, true] { try await inspect(window, name: "overview", compact: compact) }

            review.begin()
            XCTAssertEqual(review.route, .decide(conflict.id))
            XCTAssertTrue(review.choices.isEmpty)
            try await inspect(window, name: "decision", compact: false)
            let pages = try XCTUnwrap(conflict.evidence(in: plan, root: fixture.root))
            let stale = MergeConflict(
                id: conflict.id, path: conflict.path, original: conflict.original, proposed: conflict.proposed,
                team: conflict.team, originalLine: conflict.originalLine, line: conflict.line + 1,
                teamLine: conflict.teamLine)
            XCTAssertNil(stale.evidence(in: plan, root: fixture.root))
            if let button = compareButton(in: host) {
                XCTAssertTrue(button.accessibilityPerformPress())
            } else {
                // Some noninteractive XCTest sessions have no SwiftUI AX tree.
                print("Compare passages unavailable through AX. Exercising the report callback directly.")
                review.inspect?(pages)
            }
            try await wait { inspected != nil }
            try await inspectEvidence(XCTUnwrap(inspected), conflict: conflict, plan: plan, root: fixture.root)
            XCTAssertEqual(review.route, .decide(conflict.id))
            XCTAssertTrue(review.choices.isEmpty)
            try await inspect(window, name: "decision", compact: true)
            review.choose(conflict.team, for: conflict)
            try await wait { review.activity == nil }
            XCTAssertEqual(review.route, .result)
            let candidate = try XCTUnwrap(review.candidate, review.failure ?? "No candidate")
            XCTAssertFalse(candidate.update.isEmpty)
            XCTAssertFalse(candidate.remaining.isEmpty)
            let combined = try XCTUnwrap(candidate.combined[conflict.path])
            let text = String(decoding: combined, as: UTF8.self)
            XCTAssertTrue(text.contains("minutes above 2%"))
            XCTAssertTrue(text.contains("Each minute must include at least one eligible search."))
            XCTAssertTrue(text.contains("Confirm the destination and switch traffic."))
            XCTAssertTrue(text.contains("Record and verify two complete"))
            for compact in [false, true] { try await inspect(window, name: "result", compact: compact) }

            review.back()
            XCTAssertEqual(review.route, .overview)
            review.show(conflict)
            XCTAssertEqual(review.choices[conflict.id], conflict.team)
            review.choose(conflict.proposed, for: conflict)
            try await wait { review.activity == nil }
            XCTAssertTrue(review.requiresExplanation)
            XCTAssertFalse(review.canSend)
            try await inspect(window, name: "result-check", compact: false)
            XCTAssertTrue(fixture.submitted.isEmpty)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertEqual(try fixture.git("rev-parse", "HEAD"), pull.head.sha)
        }
    }
#endif
