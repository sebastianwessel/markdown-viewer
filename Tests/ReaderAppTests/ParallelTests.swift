#if !APP_STORE
    import AppKit
    import XCTest
    @testable import ReaderApp

    final class ParallelTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private let git = GitInspection()

        @discardableResult private func command(_ args: String...) throws -> String {
            let data = try git.run(["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + args, in: root)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try command("init", "-q", "--initial-branch=main", "--template=")
        }

        override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

        private func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        private func commit(_ note: String) throws -> String {
            try command("add", "-A")
            try command("commit", "-qm", note)
            return try command("rev-parse", "HEAD")
        }

        private func checkoutBytes() throws -> [String: Data] {
            var bytes = [String: Data]()
            let manager = FileManager.default
            for path in try manager.subpathsOfDirectory(atPath: root.path) {
                let item = root.appendingPathComponent(path)
                if try item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    bytes[path] = try Data(contentsOf: item)
                }
            }
            return bytes
        }

        private func localComparison(
            path: String, target: String, head: String, first: String, second: String
        ) throws -> ParallelContext {
            let item = GitChange(root: root, path: path, oldPath: nil, status: .modified)
            let branches = ["main", first, second].map {
                GitComparisonBranch(ref: "refs/heads/" + $0, name: $0, isRemote: false)
            }
            return try XCTUnwrap(
                ParallelContext(
                    options: .init(root: root, source: nil, branches: branches),
                    baseline: .pair(source: branches[1], target: branches[0]),
                    snapshot: .init(
                        change: item, changes: [item], baseCommit: target, currentCommit: head,
                        old: nil, new: nil, diff: "", targetCommit: target), pull: nil))
        }

        @MainActor
        func testReviewTwoBranchesAndInvalidateEarlierFindingsOnRefresh() async throws {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
            _ = NSApplication.shared
            let path = "Contact.md"
            try write(path, "Call reception.")
            try write("Welcome.md", "Welcome.")
            let target = try commit("Published guide")
            try command("checkout", "-qb", "move-contact-details")
            try command("mv", path, "Directory.md")
            let head = try commit("Move contact page")
            try command("checkout", "-qb", "staff-orientation", target)
            try write("Welcome.md", "Read the [phone list](Contact.md).")
            _ = try commit("Link to the phone list")
            let context = try localComparison(
                path: path, target: target, head: head, first: "move-contact-details", second: "staff-orientation")
            let before = try checkoutBytes()
            let host = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 660, height: 565),
                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.center()
            host.makeKeyAndOrderFront(nil)
            defer { host.close() }
            var current = true
            let session = ParallelSheet.present(on: host, context: context) { current }
            let sheet = try XCTUnwrap(host.attachedSheet)
            defer { if sheet.sheetParent === host { host.endSheet(sheet) } }
            try await captureExploreWindow(sheet, named: "parallel-choose")
            let peer = try XCTUnwrap(context.branches.first)
            session.compare(peer)
            let interrupted = try XCTUnwrap(session.task)
            session.stop()
            await interrupted.value
            XCTAssertNil(session.task)
            XCTAssertNil(session.selected)
            XCTAssertNil(session.result)
            session.compare(peer)
            XCTAssertNotNil(session.task)
            await session.task?.value
            let finding = try XCTUnwrap(session.evidence?.findings.first)
            XCTAssertEqual(finding.status(), .combined)
            try await captureExploreWindow(sheet, named: "parallel-result")
            session.draft(finding.id)
            XCTAssertEqual(session.question, "Welcome.md:1 → Contact.md\n" + parallelString("linkQuestion"))
            sheet.setContentSize(ParallelSheet.minimum)
            sheet.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(sheet.contentView?.bounds.size, ParallelSheet.minimum)
            try await captureExploreWindow(sheet, named: "parallel-question")
            let original = try XCTUnwrap(session.question)
            session.revise("    \n", for: finding.id)
            XCTAssertFalse(session.canCopy)
            session.copy("    \n")
            XCTAssertNil(session.task)
            let edited = "Should the welcome page point to the new staff directory?"
            session.revise(edited, for: finding.id)
            XCTAssertTrue(session.canCopy)
            session.copy(original)
            XCTAssertNil(session.task, "A stale button must never copy the earlier wording")
            let index = try XCTUnwrap(finding.observations.lastIndex { !$0.sources.isEmpty })
            let source = try XCTUnwrap(finding.observations[index].sources.first)
            session.source = (index, source.path, source.line)
            XCTAssertFalse(session.canCopy)
            try await captureExploreWindow(sheet, named: "parallel-question-source")
            session.back()
            XCTAssertEqual(session.question, edited)
            try await captureExploreWindow(sheet, named: "parallel-question-return")
            session.back()
            XCTAssertNil(session.question)
            XCTAssertNotNil(session.result)
            session.draft(finding.id)
            XCTAssertEqual(session.question, edited)
            session.back()
            session.compare(peer)
            await session.task?.value
            session.draft(finding.id)
            XCTAssertEqual(session.question, original, "A new check retires wording for the old evidence")
            session.back()
            current = false
            session.compare(peer)
            XCTAssertNil(session.result)
            XCTAssertNil(session.evidence)
            session.draft(finding.id)
            XCTAssertNil(session.question)
            XCTAssertEqual(session.problem, parallelString("stale"))
            try await captureExploreWindow(sheet, named: "parallel-stale")
            XCTAssertEqual(try checkoutBytes(), before)

            // The peer disappears while a question is open. Never copy the old draft.
            let removed = ParallelInspection(context: context) { true }
            removed.compare(peer)
            await removed.task?.value
            removed.draft(finding.id)
            let draft = try XCTUnwrap(removed.question)
            try command("checkout", "-q", "main")
            try command("branch", "-D", "staff-orientation")
            removed.copy(draft)
            await removed.task?.value
            XCTAssertTrue(removed.stale)
            XCTAssertFalse(removed.canRetry)
            XCTAssertFalse(removed.copied)
            XCTAssertNil(removed.question)
            XCTAssertEqual(removed.problem, parallelString("stale"))
        }

        func testIndependentChangesAndTargetDriftLeaveEveryFileUnchanged() throws {
            try write("guide.md", "Intro")
            let origin = try commit("base")
            try command("checkout", "-qb", "feature")
            try write("guide.md", "Revised")
            let a = try commit("A")
            try command("checkout", "-qb", "other", origin)
            try write("docs/peer.md", "Added in B")
            let b = try commit("B")
            try command("checkout", "-q", "main")
            try write("target.md", "Added in target")
            let target = try commit("T")
            try write("guide.md", "staged")
            try command("add", "guide.md")
            try write("guide.md", "unstaged")
            let before = try checkoutBytes()
            let result = try ParallelGit(root: root).compare(target: target, a: a, b: b)
            XCTAssertEqual(result.baseA, origin)
            XCTAssertEqual(result.baseB, origin)
            XCTAssertEqual(result.views.count, 4)
            XCTAssertEqual(result.views.map { $0.texts["guide.md"] }, ["Intro", "Revised", "Intro", "Revised"])
            XCTAssertTrue(result.views.allSatisfy { $0.texts["target.md"] == "Added in target" })
            XCTAssertEqual(result.views.map { $0.texts["docs/peer.md"] }, [nil, nil, "Added in B", "Added in B"])
            XCTAssertEqual(result.results[2].tree, result.results[3].tree)
            XCTAssertFalse(result.partial)
            XCTAssertEqual(try checkoutBytes(), before)
        }

        func testConflictsAndStackedHeadsAreNotCleanPreviews() throws {
            try write("guide.md", "Intro")
            let target = try commit("T")
            try command("checkout", "-qb", "feature")
            try write("guide.md", "Choice A")
            let a = try commit("A")
            try command("checkout", "-qb", "other", target)
            try write("guide.md", "Choice B")
            let b = try commit("B")
            let before = try checkoutBytes()
            let pair = try ParallelGit(root: root).compare(target: target, a: a, b: b)
            XCTAssertEqual(pair.views.count, 3)
            XCTAssertEqual(pair.viewStages, [.baseVersion, .firstChange, .secondChange])
            XCTAssertEqual(pair.stages, [.firstChange, .secondChange, .bothChanges])
            XCTAssertEqual(pair.results.map(\.conflict), [false, false, true, true])
            XCTAssertEqual(pair.results.last?.paths, ["guide.md"])
            XCTAssertEqual(try checkoutBytes(), before)
            try write("extra.md", "child")
            let child = try commit("child")
            XCTAssertThrowsError(try ParallelGit(root: root).compare(target: target, a: b, b: child)) {
                XCTAssertEqual($0 as? ParallelComparison.Failure, .stacked)
            }
        }

        func testUnsafeInputsRefusedBeforeDriverExecution() throws {
            try write("guide.md", "Intro")
            let target = try commit("T")
            try command("checkout", "-qb", "feature")
            try write("guide.md", "Choice A")
            try write(".gitattributes", "*.md merge=driver")
            let a = try commit("A")
            try command("checkout", "-qb", "other", target)
            try write("guide.md", "Choice B")
            let b = try commit("B")
            try command("config", "merge.driver.driver", "touch " + root.appendingPathComponent("driverRan").path)
            let before = try checkoutBytes()
            XCTAssertThrowsError(try ParallelGit(root: root).compare(target: target, a: a, b: b)) {
                XCTAssertEqual($0 as? ParallelComparison.Failure, .unsupported)
            }
            XCTAssertThrowsError(
                try ParallelGit(root: root).compare(target: target, a: a, b: String(repeating: "a", count: 40)))
            XCTAssertEqual(try checkoutBytes(), before)
        }

        @MainActor
        private func inspectExercise(_ context: ParallelContext, _ timing: ParallelFinding) async throws {
            _ = NSApplication.shared
            let host = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 800),
                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.center()
            host.makeKeyAndOrderFront(nil)
            defer { host.close() }
            let session = ParallelSheet.present(on: host, context: context) { true }
            let sheet = try XCTUnwrap(host.attachedSheet)
            defer { if sheet.sheetParent === host { host.endSheet(sheet) } }
            sheet.setContentSize(NSSize(width: 496, height: 680))
            session.compare(try XCTUnwrap(context.branches.first))
            await session.task?.value
            let finding = try XCTUnwrap(session.evidence?.findings.first { $0.id == timing.id })
            session.open = finding.id
            XCTAssertTrue(session.confirmed.isEmpty)
            XCTAssertEqual(finding.status(), .clarify)
            try await captureExploreWindow(sheet, named: "parallel-exercise")
            session.draft(finding.id)
            let unconfirmed = try XCTUnwrap(session.question)
            session.back()
            session.confirmed.insert(finding.id)
            XCTAssertEqual(finding.status(confirmed: session.confirmed.contains(finding.id)), .combined)
            try await captureExploreWindow(sheet, named: "parallel-confirmed")
            session.draft(finding.id)
            let question = try XCTUnwrap(session.question)
            XCTAssertNotEqual(unconfirmed, question)
            XCTAssertTrue(question.contains(finding.subject))
            XCTAssertTrue(question.contains("09:05 UTC"))
            try await captureExploreWindow(sheet, named: "parallel-exercise-question")
            let edited = question + " Which section should we link?"
            session.revise(edited, for: finding.id)
            session.back()
            session.confirmed.remove(finding.id)
            session.draft(finding.id)
            XCTAssertEqual(session.question, edited)
        }

        @MainActor
        func testAtlasRecomputesCountersAndRequiresExerciseConfirmation() async throws {
            let path = "operations/rollback.md"
            let peer = "training/shift-drill.md"
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/" + path)
            let strict = try String(contentsOf: fixture, encoding: .utf8)
            let overview = fixture.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
                "README.md")
            try write("README.md", String(contentsOf: overview, encoding: .utf8))
            for file in ["operations/rollout.md", "diagrams/recovery.mmd", "product/search.md"] {
                try write(file, "# Reference")
            }
            try write(path, strict)
            let target = try commit("strict")
            try command("checkout", "-qb", "policy")
            var inclusive = strict.replacingOccurrences(of: "minutes above 2%", with: "minutes at least 2%")
                .replacingOccurrences(of: "> 0.02", with: #"\ge 0.02"#)
                .replacingOccurrences(of: "exactly 2% breaks", with: "exactly 2% continues")
                .replacingOccurrences(of: "09:07 UTC", with: "09:05 UTC")
                .replacingOccurrences(of: "09:06 bucket", with: "09:04 bucket")
                .replacingOccurrences(
                    of: "One five-minute average would have sounded the alarm too early.",
                    with: "An average cannot prove a streak. Later rows are hypothetical.")
            for (old, new) in [
                ("2.0% | 0", "2.0% | 2"), ("2.5% | 1", "2.5% | 3"), ("3.2% | 2", "3.2% | 4"),
                ("3.0% | 3", "3.0% | 5"), ("3.0% | 4", "3.0% | 6"), ("3.2% | 5", "3.2% | 7"),
            ] { inclusive = inclusive.replacingOccurrences(of: old, with: new) }
            try write(path, inclusive)
            let a = try commit("include equality")
            try command("checkout", "-qb", "training", target)
            let exercise =
                "For the Atlas 2.4 eu-west exercise starting at 09:00 UTC, switch back at 09:07 UTC after five complete minutes."
            try write(peer, exercise)
            try write("other.md", exercise.replacingOccurrences(of: "2.4", with: "2.5"))
            let b = try commit("training")
            let comparison = try ParallelGit(root: root).compare(target: target, a: a, b: b)
            let checks = try ParallelEvidence(comparison)
            let exercises = checks.findings.filter { $0.topic == "training" }
            XCTAssertEqual(exercises.count, 1)
            let timing = try XCTUnwrap(exercises.first)
            XCTAssertEqual(timing.topic, "training")
            XCTAssertEqual(timing.status(), .clarify)
            XCTAssertEqual(timing.status(confirmed: true), .combined)
            XCTAssertEqual(timing.observations.map(\.test), [.absent, .absent, .agrees, .disagrees])
            XCTAssertEqual(timing.observations[3].expected, "09:05 UTC")
            XCTAssertEqual(timing.observations[3].given, "09:07 UTC")
            XCTAssertEqual(timing.observations[3].sources.dropFirst().first?.text, exercise)
            if CGSessionCopyCurrentDictionary() != nil {
                let context = try localComparison(
                    path: path, target: target, head: a, first: "policy", second: "training")
                try await inspectExercise(context, timing)
            }
            var second = comparison.views
            for index in second.indices {
                let rewrite: (String) -> String = {
                    $0.replacingOccurrences(of: "Atlas", with: "Delta").replacingOccurrences(
                        of: "eu-west", with: "ap-south"
                    )
                    .replacingOccurrences(of: "2.4", with: "7.1").replacingOccurrences(of: " 2%", with: " 4%")
                    .replacingOccurrences(of: "0.02", with: "0.04").replacingOccurrences(
                        of: " | 600 |", with: " | 300 |"
                    )
                    .replacingOccurrences(of: " | 700 |", with: " | 350 |").replacingOccurrences(
                        of: " | 500 |", with: " | 250 |")
                }
                second[index] = ParallelView(
                    tree: second[index].tree,
                    blobs: ["manual.md": "one", "project.md": "two"],
                    texts: [
                        "manual.md": rewrite(try XCTUnwrap(second[index].texts[path])),
                        "project.md": rewrite(try XCTUnwrap(second[index].texts["README.md"])),
                    ])
                if index >= 2 {
                    second[index] = ParallelView(
                        tree: second[index].tree,
                        blobs: second[index].blobs.merging(["lesson.md": "three"]) { _, rhs in rhs },
                        texts: second[index].texts.merging(["lesson.md": rewrite(exercise)]) { _, rhs in rhs })
                }
            }
            let scenario = try ParallelDrill.findings(second, changed: ["manual.md", "lesson.md"])
            XCTAssertEqual(scenario.first { $0.topic == "training" }?.status(confirmed: true), .combined)
            var controls = comparison.views
            controls[1].texts[path] = inclusive.replacingOccurrences(of: #"\ge 0.02"#, with: "> 0.02")
            controls[3].texts[path] = controls[1].texts[path]
            let independent = try ParallelDrill.findings(controls, changed: [path, peer])
            XCTAssertEqual(independent.first { $0.topic == "formula" }?.status(), .onlyA)
            XCTAssertFalse(independent.contains { $0.status(confirmed: true) == .combined })
            controls[1].texts[path] = inclusive.replacingOccurrences(of: "12 | 600", with: "0 | 0")
            controls[3].texts[path] = controls[1].texts[path]
            let invalid = try ParallelDrill.findings(controls, changed: [path, peer])
            XCTAssertFalse(invalid.contains { $0.status(confirmed: true) == .combined })
        }

        func testLinksDistinguishIndependentExistingAndCombinedCausesAndIgnoreCode() throws {
            try write("ready.md", "Ready")
            try write("start.md", "[Old](lost.md)")
            let target = try commit("T")
            try command("checkout", "-qb", "feature")
            try command("rm", "ready.md")
            try write("start.md", "[Old](lost.md)\n[From A](a.md)")
            let a = try commit("A")
            try command("checkout", "-qb", "docs", target)
            try write("intro/tour.md", "[Start](../ready.md)\n[From B](b.md)\n\n`[sample](unreal.md)`")
            let b = try commit("B")
            let result = try ParallelGit(root: root).compare(target: target, a: a, b: b)
            let evidence = try ParallelEvidence(result)
            let causes = Dictionary(uniqueKeysWithValues: evidence.findings.map { ($0.subject, $0.status()) })
            XCTAssertEqual(causes, ["lost.md": .existing, "a.md": .onlyA, "intro/b.md": .onlyB, "ready.md": .combined])
            XCTAssertEqual(evidence.findings.first?.observations.last?.sources.first?.path, "intro/tour.md")
        }

        func testBrokenLinkOnlyExcludesItsOwnLineFromRelatedWording() throws {
            let link = "[Register the emergency shelter before opening](missing.md)"
            let policy = "Register the emergency shelter by noon."
            try write("rules.md", "# Shelter")
            let base = try commit("base")
            try command("checkout", "-qb", "policy")
            try write("rules.md", "# Shelter\n\n" + link + "\n\n" + policy)
            let a = try commit("working hours")
            try command("checkout", "-qb", "staff", base)
            try write("desk.md", "Register the emergency shelter before opening at midnight.")
            let b = try commit("night shift")
            let comparison = try ParallelGit(root: root).compare(target: base, a: a, b: b)
            let evidence = try ParallelEvidence(comparison)
            let broken = try XCTUnwrap(evidence.findings.first { $0.topic == "link" })
            XCTAssertEqual(broken.status(), .onlyA)
            XCTAssertEqual(broken.observations[1].sources.first?.line, 3)
            let related = try XCTUnwrap(evidence.findings.first { $0.topic == "related" })
            XCTAssertEqual(related.status(), .clarify)
            XCTAssertEqual(related.observations[1].sources.first?.line, 5)
            XCTAssertEqual(related.observations[1].sources.first?.text, policy)
        }

        @MainActor
        func testReadOnlyPRPeerSelectionUsesLocalObjectsAndRejectsRetargeting() async throws {
            let path = "guide.md"
            try write(path, "The regional authentication gateway waits for 15 seconds before retrying.")
            let target = try commit("target")
            try command("checkout", "-qb", "feature")
            try write(path, "The regional authentication gateway waits for 30 seconds before retrying.")
            let a = try commit("A")
            try command("checkout", "-qb", "other", target)
            try write("training.md", "Wait for 15 seconds before retrying the regional authentication gateway.")
            let b = try commit("B")
            let before = try checkoutBytes()
            let origin = "editor/docs"
            func response(_ number: Int, _ head: String, base: String = "main") -> String {
                """
                {"number":\(number),"title":"Test","state":"open",
                 "head":{"ref":"topic-\(number)","sha":"\(head)","repo":{"full_name":"editor/docs"}},
                 "base":{"ref":"\(base)","sha":"\(target)","repo":{"full_name":"editor/docs"}}}
                """
            }
            let first = response(1, a)
            let second = response(2, b).replacingOccurrences(
                of: #""title":"Test""#, with: #""title":"Training at the ticket office","user":{"login":"riley"}"#)
            let duplicate = response(3, a)
            let otherTarget = response(4, b, base: "maintenance")
            let unmodified = response(5, target)
            let alternative = response(6, String(repeating: "f", count: 40))
                .replacingOccurrences(of: #""title":"Test""#, with: #""title":"Café opening hours""#)
            var offered = [first, duplicate, otherTarget, unmodified]
            let pull = try JSONDecoder().decode(GitHubReviewClient.Pull.self, from: Data(first.utf8))
            let item = GitChange(root: root, path: path, oldPath: nil, status: .modified)
            let context = try XCTUnwrap(
                ParallelContext(
                    options: .init(root: root, source: nil, branches: []),
                    baseline: .pair(
                        source: .init(ref: "refs/pull/1/head", name: "topic-1", isRemote: true, pinnedCommit: a),
                        target: .init(
                            ref: "refs/remotes/origin/main", name: "origin/main", isRemote: true, pinnedCommit: target)),
                    snapshot: .init(
                        change: item, changes: [item], baseCommit: target, currentCommit: a,
                        old: nil, new: nil, diff: "", targetCommit: target), pull: pull))
            var missingCommit: String?
            func fixture(_ current: @autoclosure @escaping () -> String) -> GitHubReviewClient {
                GitHubReviewClient(root: root) { command in
                    switch command {
                    case .git(let args) where args.first == "config":
                        return Data("git@github.com:editor/docs.git\n".utf8)
                    case .git(let args):
                        if let missingCommit, args.last == missingCommit + "^{commit}" {
                            throw GitInspectionError.failed
                        }
                        return try self.git.run(args, in: self.root)
                    case .api(let path, nil):
                        if path == "user" { return Data(#"{"login":"reviewer"}"#.utf8) }
                        if path == "repos/\(origin)/pulls/1" { return Data(first.utf8) }
                        if path == "repos/\(origin)/pulls/2" { return Data(current().utf8) }
                        guard path.hasPrefix("repos/\(origin)/pulls?state=open") else { throw GitHubReviewError.stale }
                        return Data("[\(offered.joined(separator: ","))]".utf8)
                    default:
                        XCTFail("No network writes")
                        throw GitHubReviewError.rejected
                    }
                }
            }
            var currentPeer = second
            let host = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 590, height: 565),
                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.center()
            host.makeKeyAndOrderFront(nil)
            defer { host.close() }
            let session = ParallelSheet.present(on: host, context: context, client: fixture(currentPeer)) { true }
            let sheet = try XCTUnwrap(host.attachedSheet)
            defer { if sheet.sheetParent === host { host.endSheet(sheet) } }
            XCTAssertNil(session.choices)
            try await captureExploreWindow(sheet, named: "parallel-before-load")
            session.load()
            await session.task?.value
            XCTAssertTrue(try XCTUnwrap(session.choices).isEmpty)
            try await captureExploreWindow(sheet, named: "parallel-no-peers")
            offered.append(contentsOf: [second, alternative])
            session.load()
            await session.task?.value
            let login = try XCTUnwrap(session.login)
            let choices = try XCTUnwrap(session.choices)
            XCTAssertEqual(choices.compactMap { $0.pull?.number }, [2, 6])
            try await captureExploreWindow(sheet, named: "parallel-pulls")
            for query in [" @Riley ", "ticket", "#2", "topic-2"] {
                session.filter = query
                XCTAssertEqual(session.matches.compactMap { $0.pull?.number }, [2])
            }
            session.filter = "cafe"
            XCTAssertEqual(session.matches.compactMap { $0.pull?.number }, [6])
            sheet.setContentSize(ParallelSheet.minimum)
            try await captureExploreWindow(sheet, named: "parallel-filter")
            session.filter = "No matching branch"
            XCTAssertTrue(session.matches.isEmpty)
            try await captureExploreWindow(sheet, named: "parallel-no-match")
            session.filter = "@riley"
            let peer = try XCTUnwrap(session.matches.first)
            for (id, number) in [(a, 1), (b, 2)] {
                missingCommit = id
                session.compare(peer)
                await session.task?.value
                XCTAssertNil(session.result)
                XCTAssertTrue(session.canRetry)
                XCTAssertEqual(session.problem, "#\(number) · " + GitHubReviewError.missingRevisions.message)
            }
            try await captureExploreWindow(sheet, named: "parallel-missing")
            missingCommit = nil
            session.compare(peer)
            await session.task?.value
            let result = try XCTUnwrap(session.result)
            XCTAssertEqual(result.viewStages, [.baseVersion, .firstChange, .secondChange, .bothChanges])
            let topic = try XCTUnwrap(session.evidence?.findings.first)
            XCTAssertEqual(topic.topic, "related")
            XCTAssertEqual(topic.evidenceIndices, [1, 2])
            let quotes = topic.evidenceIndices.flatMap { topic.observations[$0].sources }
            XCTAssertEqual(quotes.map(\.path), ["guide.md", "training.md"])
            XCTAssertTrue(try XCTUnwrap(quotes.first).text.contains("30 seconds"))
            XCTAssertEqual(topic.status(), .clarify)
            session.draft(topic.id)
            session.back()
            session.back()
            XCTAssertNil(session.result)
            XCTAssertEqual(session.filter, "@riley")
            XCTAssertEqual(session.matches.compactMap { $0.pull?.number }, [2])
            try await captureExploreWindow(sheet, named: "parallel-back")
            session.compare(peer)
            await session.task?.value
            for replacement in [response(2, a), response(2, b, base: "other")] {
                do {
                    _ = try await context.verify(peer, expected: b, login: login, client: fixture(replacement))
                    XCTFail("Stale evidence")
                } catch GitHubReviewError.stale {}
            }

            let refreshed = ParallelInspection(context: context, client: fixture(currentPeer)) { true }
            refreshed.load()
            await refreshed.task?.value
            let otherBase = try JSONDecoder().decode(
                GitHubReviewClient.Pull.self, from: Data(response(2, b, base: "other").utf8))
            refreshed.compare(.init(branch: peer.branch, pull: otherBase))
            await refreshed.task?.value
            XCTAssertEqual(refreshed.problem, parallelString("target"))
            XCTAssertFalse(refreshed.canRetry)
            XCTAssertNotNil(refreshed.selected)
            refreshed.load()
            XCTAssertNil(refreshed.selected)
            XCTAssertNil(refreshed.result)
            await refreshed.task?.value
            XCTAssertEqual(refreshed.choices?.count, 2)
            offered = [first, duplicate, otherTarget, unmodified]
            refreshed.load()
            await refreshed.task?.value
            XCTAssertTrue(try XCTUnwrap(refreshed.choices).isEmpty)
            offered = [second]
            refreshed.load()
            await refreshed.task?.value
            XCTAssertTrue(refreshed.stale)
            XCTAssertNil(refreshed.choices)

            // The PR closes between drafting and copying. Back must never restore the old report.
            try await captureExploreWindow(sheet, named: "parallel-pull-result")
            sheet.setContentSize(NSSize(width: 520, height: 480))
            try await captureExploreWindow(sheet, named: "parallel-pull-wide")
            session.draft(topic.id)
            XCTAssertTrue(try XCTUnwrap(session.question).contains(topic.subject))
            session.revise("Could we use one definition?", for: topic.id)
            let question = try XCTUnwrap(session.question)
            currentPeer = second.replacingOccurrences(of: #""state":"open""#, with: #""state":"closed""#)
            session.copy(question)
            await session.task?.value
            XCTAssertTrue(session.stale)
            XCTAssertFalse(session.copied)
            XCTAssertNil(session.question)
            session.revise(question, for: topic.id)
            XCTAssertNil(session.question)
            XCTAssertNil(session.evidence)
            XCTAssertNil(session.result)
            session.back()
            session.draft(topic.id)
            session.copy(question)
            XCTAssertNil(session.task)
            XCTAssertNil(session.question)
            XCTAssertEqual(session.problem, parallelString("stale"))
            XCTAssertEqual(try checkoutBytes(), before)
        }
    }
#endif
