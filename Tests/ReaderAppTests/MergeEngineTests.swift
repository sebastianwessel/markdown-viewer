#if !APP_STORE
    import Foundation
    import XCTest
    @testable import ReaderApp

    final class MergeEngineTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private let git = GitInspection()
        private var engine: MergeEngine { MergeEngine(root: root) }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try command("init", "--template=", "-q", "--initial-branch=main")
        }

        override func tearDownWithError() throws {
            try FileManager.default.removeItem(at: root)
        }

        @discardableResult private func command(_ args: String...) throws -> String {
            let options = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
            let data = try git.run(options + args, in: root)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        private func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        private func commit(_ subject: String) throws -> String {
            try command("add", "-A")
            try command("commit", "-qm", subject)
            return try command("rev-parse", "HEAD")
        }

        private func checkout() throws -> [String: Data] {
            var files = [String: Data]()
            for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
                let item = root.appendingPathComponent(path)
                if try item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    files[path] = try Data(contentsOf: item)
                }
            }
            return files
        }

        func testAtlasPreservesUnrelatedChangesAndRecoversOnlyTheReviewedCommit() throws {
            let path = "operations/rollback.md"
            let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/" + path)
            let original = try String(contentsOf: example, encoding: .utf8)
            func inclusive(_ text: String) -> String {
                text.replacingOccurrences(of: "minutes above 2%", with: "minutes at or above 2%")
            }
            func clarified(_ text: String) -> String {
                text.replacingOccurrences(
                    of: "in eu-west. Count", with: "in eu-west. Each minute must include an eligible search. Count")
            }
            func checklist(_ text: String) -> String {
                text.replacingOccurrences(of: "Verify two complete", with: "Record and verify two complete")
            }
            func instruction(_ text: String) -> String {
                text.replacingOccurrences(of: "Switch traffic.", with: "Confirm the destination and switch traffic.")
            }

            try write(path, original)
            try write("policy.md", "Review the decision.\n")
            try write("old.md", "Outdated.\n")
            let base = try commit("Atlas")
            try command("checkout", "-qb", "request")
            try write(path, inclusive(checklist(original)))
            try write("request.txt", "From the author.\n")
            let head = try commit("Make the threshold inclusive")
            try command("checkout", "-q", "main")
            try write(path, clarified(instruction(original)))
            try write("team.md", "From the team.\n")
            try command("rm", "-q", "old.md")
            let target = try commit("Clarify eligibility")

            // No current checkout content, index state or refs belong in the plan.
            try write(path, "Staged only\n")
            try command("add", path)
            try write(path, "Newer unsaved work\n")
            try write("local.md", "Never part of the resolution.\n")
            let before = try checkout()
            let plan = try engine.inspect(head: head, target: target)
            XCTAssertEqual(plan.base, base)
            XCTAssertEqual(plan.disposition, .conflicted)
            XCTAssertEqual(plan.paths, [path])
            XCTAssertEqual(plan.records.stages.map(\.number), [1, 2, 3])
            XCTAssertEqual(plan.conflicts.count, 1)
            XCTAssertFalse(plan.partial)
            XCTAssertNil(plan.combined[path])
            XCTAssertNil(plan.combined["local.md"])
            let conflict = try XCTUnwrap(plan.conflicts.first)
            XCTAssertEqual(conflict.originalLine, 13)
            XCTAssertEqual(conflict.line, 13)
            XCTAssertEqual(conflict.teamLine, 13)
            XCTAssertEqual(inclusive(conflict.original), conflict.proposed)
            XCTAssertEqual(clarified(conflict.original), conflict.team)
            let wording = try XCTUnwrap(conflict.suggested)
            XCTAssertEqual(wording, inclusive(clarified(conflict.original)))
            let choices = [conflict.id: wording]
            let expected = inclusive(clarified(checklist(instruction(original))))
            XCTAssertEqual(try plan.resolving(choices)[path], Data(expected.utf8))
            let correction = Data("Review the inclusive decision.\n".utf8)
            let candidate = try engine.preview(plan, choices: choices, corrections: ["policy.md": correction])
            XCTAssertEqual(candidate.update.map(\.path), ["old.md", path, "policy.md", "team.md"])
            XCTAssertEqual(candidate.remaining.map(\.path), [path, "policy.md", "request.txt"])
            XCTAssertEqual(candidate.update.first?.before, Data("Outdated.\n".utf8))
            XCTAssertNil(candidate.update.first?.after)
            XCTAssertEqual(candidate.combined[path], Data(expected.utf8))
            XCTAssertEqual(candidate.combined["policy.md"], correction)
            XCTAssertEqual(candidate.remaining.last?.after, Data("From the author.\n".utf8))

            let login = "reader"
            let email = "42+reader@users.noreply.github.com"
            let summary = "Reconcile la règle du seuil"
            var scratch: URL?
            let (id, pack) = try engine.withCommit(candidate, login: login, email: email, summary: summary) {
                directory, id in
                scratch = directory
                let metadata = try git.run(["show", "-s", "--format=%T%n%P%n%an <%ae>%n%s", id], in: directory)
                XCTAssertEqual(
                    metadata, Data("\(candidate.tree)\n\(head) \(target)\n\(login) <\(email)>\n\(summary)\n".utf8))
                XCTAssertEqual(try git.run(["show", id + ":" + path], in: directory), Data(expected.utf8))
                let merge = try git.run(["merge-tree", "--write-tree", id, target], in: directory)
                XCTAssertEqual(merge, Data((candidate.tree + "\n").utf8))
                let revisions = Data("\(id)\n^\(head)\n^\(target)\n".utf8)
                return (id, try git.run(["pack-objects", "--stdout", "--revs"], in: directory, input: revisions))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(scratch).path))
            XCTAssertThrowsError(try command("cat-file", "-e", id))
            func recover(_ data: Data, _ first: String, _ second: String, _ message: String) throws -> Data {
                try engine.withRecoveredCommit(
                    data, commit: id, tree: candidate.tree, head: first, target: second,
                    login: login, email: email, summary: message
                ) { directory in
                    try git.run(["show", id + ":" + path], in: directory)
                }
            }
            XCTAssertEqual(try recover(pack, head, target, summary), Data(expected.utf8))
            XCTAssertThrowsError(try recover(pack, target, head, summary))
            XCTAssertThrowsError(try recover(pack, head, target, summary.decomposedStringWithCanonicalMapping))
            XCTAssertThrowsError(try recover(pack.dropLast(), head, target, summary))
            XCTAssertEqual(try checkout(), before)
        }

        func testMultipleRegionsAndPagesRequireEveryExactChoice() throws {
            let middle = (1...16).map { "Step \($0)\r\n" }.joined()
            let file = "book/Facts with spaces.md"
            try write(file, "A\r\n" + middle + "B")
            try write("other.md", "C\n")
            let base = try commit("Base")
            for side in ["Source", "Team"] {
                try command("checkout", "-qb", side, base)
                try write(file, "\(side) A\r\n" + middle + "\(side) B")
                try write("other.md", "\(side) C\n")
                _ = try commit(side)
            }
            let head = try command("rev-parse", "Source")
            let target = try command("rev-parse", "Team")
            let plan = try engine.inspect(head: head, target: target)
            XCTAssertEqual(plan.conflicts.map(\.path), [file, file, "other.md"])
            XCTAssertEqual(plan.conflicts.map(\.line), [1, 18, 1])
            XCTAssertEqual(plan.conflicts.map(\.proposed), ["Source A\r\n", "Source B", "Source C\n"])
            guard plan.conflicts.count == 3 else { return }
            let first = plan.conflicts[0]
            let second = plan.conflicts[1]
            let third = plan.conflicts[2]
            var choices = [first.id: first.team, second.id: second.proposed]
            XCTAssertThrowsError(try plan.resolving(choices))
            choices[third.id] = "Custom C\n"
            let expected = "Team A\r\n" + middle + "Source B"
            let result = try plan.resolving(choices)
            XCTAssertEqual(result[file], Data(expected.utf8))
            XCTAssertEqual(result["other.md"], Data("Custom C\n".utf8))
            let revised = Data(expected.replacingOccurrences(of: "Step 6", with: "Six").utf8)
            let preview = try engine.preview(plan, choices: choices, corrections: [file: revised])
            XCTAssertEqual(preview.combined[file], revised)
            // The final decision has no terminator. Neither a matching
            // prefix nor an added newline is the approved final line.
            for suffix in [" changed", "\n", "\r\n"] {
                XCTAssertThrowsError(try plan.resolving(choices, corrections: [file: Data((expected + suffix).utf8)]))
            }
            // A companion edit cannot replace the decision and point at a
            // different occurrence, even if only one survives afterwards.
            let moved = "Changed A\r\n" + middle.replacingOccurrences(of: "Step 6", with: "Team A") + "Source B"
            XCTAssertThrowsError(try plan.resolving(choices, corrections: [file: Data(moved.utf8)]))
            var duplicate = choices
            duplicate[first.id] = "Step 6\r\n"
            XCTAssertNoThrow(try plan.resolving(duplicate))
            XCTAssertThrowsError(try plan.resolving(duplicate, corrections: [file: Data(expected.utf8)]))
            XCTAssertThrowsError(try plan.resolving(choices, corrections: [file: Data("Removed all choices".utf8)]))
            XCTAssertThrowsError(try plan.resolving(choices, corrections: ["../elsewhere.md": Data()]))
            var invalid = choices
            invalid["extra"] = "Unrelated"
            XCTAssertThrowsError(try plan.resolving(invalid))
            for text in ["<<<<<<< HEAD\n", "A\0B\n", "Missing newline before next step"] {
                invalid = choices
                invalid[first.id] = text
                XCTAssertThrowsError(try plan.resolving(invalid))
            }
            try write("other.md", "Revised team rule\n")
            let next = try engine.inspect(head: head, target: commit("Another revision"))
            XCTAssertEqual(next.conflicts.prefix(2).map(\.id), [first.id, second.id])
            XCTAssertNotEqual(next.conflicts.last?.id, third.id)
            XCTAssertThrowsError(try next.resolving(choices))
        }

        func testCleanRenameAndLinkRemainAvailableForAnIntegrityCheck() throws {
            try write("returns.md", "Return here.")
            let base = try commit("Published guide")
            try command("checkout", "-qb", "request")
            try command("mv", "returns.md", "refunds.md")
            let head = try commit("Move the page")
            try command("checkout", "-q", "main")
            try write("intro.md", "[Read](returns.md)")
            let target = try commit("New introduction")
            let plan = try engine.inspect(head: head, target: target)
            XCTAssertEqual(plan.disposition, .clean)
            XCTAssertTrue(plan.conflicts.isEmpty)
            XCTAssertNil(plan.combined["returns.md"])
            XCTAssertEqual(plan.combined["intro.md"], Data("[Read](returns.md)".utf8))
            XCTAssertEqual(plan.combined["refunds.md"], plan.original["returns.md"])
            let report = try MergeReviewCheck(root: root, plan: plan, pages: plan.combined)
            XCTAssertFalse(report.partial)
            let broken = try XCTUnwrap(report.findings.first { $0.path == "intro.md" && $0.title == "returns.md" })
            let option = try XCTUnwrap(broken.options.first)
            let repair = try MergeReviewCheck.correcting(option, in: plan.combined, root: root)
            XCTAssertEqual(repair["intro.md"], Data("[Read](refunds.md)".utf8))
            let corrected = try plan.resolving([:], corrections: repair)
            let checked = try MergeReviewCheck(root: root, plan: plan, pages: corrected)
            XCTAssertTrue(checked.findings.isEmpty)
            XCTAssertEqual(try engine.inspect(head: base, target: target).disposition, .alreadyIncluded)
            XCTAssertEqual(try engine.inspect(head: head, target: base).disposition, .clean)
            XCTAssertThrowsError(try engine.preview(plan, choices: [:]))
            XCTAssertThrowsError(try engine.inspect(head: "HEAD", target: target))
            XCTAssertThrowsError(try engine.inspect(head: String(repeating: "f", count: 40), target: target))
            try command("tag", "-a", "label", "-m", "Annotation", head)
            XCTAssertThrowsError(try engine.inspect(head: command("rev-parse", "label"), target: target))
            let tree = try command("rev-parse", "HEAD^{tree}")
            let a = try command("commit-tree", tree, "-p", target, "-p", head, "-m", "First")
            let b = try command("commit-tree", tree, "-p", head, "-p", target, "-m", "Second")
            XCTAssertThrowsError(try engine.inspect(head: a, target: b), "Multiple equally good common ancestors")
        }

        func testOmittedDiagramIsUnknownEvenIfTheCheckoutContainsAReadableCopy() throws {
            try write("flow.mmd", "flowchart TD\n A --> B\n")
            try write("limit.mermaid", String(repeating: "A", count: 512 * 1024 + 1))
            let base = try commit("Two diagrams")
            try command("checkout", "-qb", "request")
            try write("intro.md", "[Flow](flow.mmd) and [details](limit.mermaid).")
            let head = try commit("Link to the diagrams")
            try write("limit.mermaid", "flowchart TD\n X --> Y\n")
            let plan = try engine.inspect(head: head, target: base)
            XCTAssertEqual(plan.disposition, .clean)
            XCTAssertTrue(plan.partial)
            for pages in [plan.original, plan.proposed, plan.team, plan.combined] {
                XCTAssertEqual(pages["flow.mmd"], Data("flowchart TD\n A --> B\n".utf8))
                XCTAssertNil(pages["limit.mermaid"])
            }
            let report = try MergeReviewCheck(root: root, plan: plan, pages: plan.combined)
            XCTAssertTrue(report.partial)
            XCTAssertFalse(report.findings.contains { $0.title == "limit.mermaid" })
        }

        func testMixedStructuralUnsupportedAndAmbiguousFilesDoNotHideUsefulDecisions() throws {
            try write("retired.md", "Old")
            try write("good.md", "Old")
            try write("marked.md", "<<<<<<< example\nOld")
            try write("plain.txt", "Old")
            try write("binary.md", "Old")
            let base = try commit("Base")
            for side in ["Source", "Team"] {
                try command("checkout", "-qb", side, base)
                if side == "Team" {
                    try command("rm", "-q", "retired.md")
                } else {
                    try write("retired.md", side)
                }
                try write("good.md", side)
                try write("marked.md", "<<<<<<< example\n" + side)
                try write("plain.txt", side)
                try write("added.md", side)
                try write("binary.md", "\0" + side)
                _ = try commit(side)
            }
            let head = try command("rev-parse", "Source")
            let target = try command("rev-parse", "Team")
            let plan = try engine.inspect(head: head, target: target)
            XCTAssertEqual(plan.disposition, .unsupported)
            XCTAssertEqual(plan.paths, ["added.md", "binary.md", "good.md", "marked.md", "plain.txt", "retired.md"])
            XCTAssertTrue(plan.records.groups.contains { $0.type == "CONFLICT (modify/delete)" })
            XCTAssertEqual(plan.conflicts.map(\.path), ["good.md"])
            XCTAssertTrue(plan.combined.isEmpty)
            XCTAssertTrue(plan.partial)
            let conflict = try XCTUnwrap(plan.conflicts.first)
            XCTAssertThrowsError(try plan.resolving([conflict.id: conflict.proposed]))
            XCTAssertThrowsError(try engine.preview(plan, choices: [conflict.id: conflict.proposed]))
        }

        func testUnsafeRepositoryAndIncompleteHistoryCannotProduceAResolution() throws {
            try write("guide.md", "Original")
            let base = try commit("Base")
            try write("guide.md", "Team")
            let target = try commit("Team")
            try command("checkout", "-qb", "request", base)
            try write("guide.md", "Proposal")
            try write(".gitattributes", "*.md merge=malicious\n")
            try command("config", "merge.malicious.driver", "touch " + root.appendingPathComponent("executed").path)
            let head = try commit("Attempt to select a driver")
            let before = try checkout()
            XCTAssertThrowsError(try engine.inspect(head: head, target: target))
            XCTAssertEqual(try checkout(), before)
            try command("rm", "-q", ".gitattributes")
            let clean = try commit("No driver selected")
            try write(".git/shallow", base + "\n")
            XCTAssertThrowsError(try engine.inspect(head: clean, target: target))
        }

        func testTruncatedStructuredRecordsNeverBecomeAValidPlan() throws {
            let id = String(repeating: "a", count: 40)
            let tree = id + "\0"
            let stage = "100644 " + id + " 2\tpage.md\0"
            for record in [tree, tree + stage, tree + stage + "\0" + "1\0page.md\0CONFLICT (contents)\0"] {
                XCTAssertThrowsError(try MergeTree(Data(record.utf8), status: 1))
            }
            let directory = tree + "\0" + "2\0book\0archive\0CONFLICT (directory rename split)\0details\0"
            let report = try MergeTree(Data(directory.utf8), status: 1)
            XCTAssertEqual(report.paths, ["archive", "book"])
            XCTAssertThrowsError(try MergeTree(Data(directory.utf8), status: 0))
        }
    }
#endif
