#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    struct PublicationFolder {
        let root: URL
        let folder: URL
        let guide: URL
        let policy: URL
        let grant: ReviewSources.Scope
        let draft: PullUpdatePreview
        let original = "Keep maintenance records for 15 days."
        let changed = "Keep maintenance records for 45 days."

        init(policyHeader: String = "") throws {
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            self.root = root
            folder = root.appendingPathComponent("Staff", isDirectory: true)
            guide = folder.appendingPathComponent("Quick start.md")
            policy = folder.appendingPathComponent("Policy.md")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            @discardableResult
            func git(_ args: String...) throws -> String {
                let bytes = try GitInspection().run(
                    ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + args, in: root)
                return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
            }
            try git("init", "-q", "-b", "main")
            for file in [
                guide, policy, root.appendingPathComponent("Outside.md"), folder.appendingPathComponent(".hidden.md"),
            ] {
                let text = file == policy ? policyHeader + original : original
                try Data(text.utf8).write(to: file)
            }
            try git("add", ".")
            try git("commit", "-qm", "Prepare handbooks")
            let head = try git("rev-parse", "HEAD")
            try Data(changed.utf8).write(to: guide)
            try Data((policyHeader + changed).utf8).write(to: policy)
            grant = ReviewSources.Scope(root: root, grant: folder)
            draft = PullUpdatePreview(
                root: root,
                files: [
                    PullUpdateFile(path: "Staff/Quick start.md", original: original, current: changed),
                    PullUpdateFile(
                        path: "Staff/Policy.md", original: policyHeader + original, current: policyHeader + changed),
                ], selection: [0], repository: "team/handbook", number: 42, branch: "records", head: head,
                login: "sam", email: "sam@example.invalid", pendingCommit: nil, pendingMessage: nil,
                base: .init(ref: "main", sha: head, repo: .init(name: "team/handbook")))
        }

        func remove() throws { try FileManager.default.removeItem(at: root) }
    }

    final class PullUpdateIntegrityTests: XCTestCase {
        func testUnselectedSavedPolicyCannotHideNewContradictionOrExpandScope() throws {
            let project = try PublicationFolder()
            defer { try? project.remove() }
            var draft = project.draft
            let check = try PullUpdateIntegrity.check(draft, scope: project.grant)
            XCTAssertFalse(check.report.partial)
            XCTAssertEqual(check.report.index.coverage.checked, 2)
            let issue = try XCTUnwrap(check.report.issues.first { $0.kind == .changedCopy })
            let sources = [issue.source] + issue.related
            XCTAssertEqual(Set(sources.map(\.url)), [project.guide, project.policy])
            XCTAssertEqual(Set(sources.map(\.quote)), [project.original, project.changed])
            XCTAssertFalse(check.matchesSavedPages)
            let suggestion = try XCTUnwrap(check.companion)
            XCTAssertEqual(suggestion.replacement, project.changed)
            XCTAssertEqual(suggestion.path, "Staff/Policy.md")
            XCTAssertEqual(suggestion.index, 1)
            XCTAssertEqual(draft.selection, [0])
            draft.selection = [0, 1]
            let corrected = try PullUpdateIntegrity.check(draft, scope: project.grant)
            XCTAssertTrue(corrected.report.issues.isEmpty)
            XCTAssertFalse(corrected.report.partial)
            XCTAssertEqual(try Data(contentsOf: project.policy), Data(project.changed.utf8))
        }

        func testOnlySelectedTopicEntersTheCheckEvenWhenAnotherTopicUsesTheSamePage() throws {
            let project = try PublicationFolder()
            defer { try? project.remove() }
            let saved = project.changed + "\n\nDispatch contact: TBD"
            try Data(saved.utf8).write(to: project.guide)
            var draft = PullUpdatePreview(
                root: project.root,
                files: [.init(path: "Staff/Quick start.md", original: project.original, current: saved)],
                selection: [0], repository: "team/handbook", number: nil, branch: "records", head: project.draft.head,
                login: "sam", email: "sam@example.invalid", pendingCommit: nil, pendingMessage: nil,
                base: project.draft.base)
            let file = draft.files[0]
            let replacement = PullUpdateEdit(
                path: file.path, originalRange: (project.original as NSString).range(of: "15"),
                currentRange: (saved as NSString).range(of: "45"), original: "15", replacement: "45")
            draft.topics = [.init(message: "Change retention", edits: [replacement])]
            let single = try PullUpdateIntegrity.check(draft, scope: project.grant)
            XCTAssertEqual(single.report.issues.map(\.kind), [.changedCopy])
            // Erasing a subject to retype it does not change the reviewed pages.
            // Git still requires a valid title at actual publication.
            draft.topics[0].message = ""
            let editing = try PullUpdateIntegrity.check(draft, scope: project.grant)
            XCTAssertEqual(editing.report.issues.map(\.fingerprint), single.report.issues.map(\.fingerprint))
            XCTAssertThrowsError(try PullUpdatePlan(draft)) { error in
                XCTAssertEqual(error as? PullUpdateError, .invalidSummary)
            }
            draft.topics[0].message = "Change retention"
            let added = "\n\nDispatch contact: TBD"
            let placeholder = PullUpdateEdit(
                path: file.path, originalRange: NSRange(location: project.original.utf16.count, length: 0),
                currentRange: (saved as NSString).range(of: added), original: "", replacement: added)
            draft.topics.append(.init(message: "Add contact", edits: [placeholder]))
            let both = try PullUpdateIntegrity.check(draft, scope: project.grant)
            XCTAssertEqual(Set(both.report.issues.map(\.kind)), [.changedCopy, .gap])
            XCTAssertEqual(try Data(contentsOf: project.guide), Data(saved.utf8))
        }

        func testSavingAnIdenticalEditUnderAnotherPolicyCannotSuggestIncludingIt() throws {
            let project = try PublicationFolder(policyHeader: "---\nregion: south\n---\n")
            defer { try? project.remove() }
            let result = try PullUpdateIntegrity.check(project.draft, scope: project.grant)
            XCTAssertTrue(result.report.issues.contains { $0.kind == .changedCopy })
            XCTAssertNil(result.companion)
            XCTAssertEqual(project.draft.selection, [0])
        }

        func testUnrelatedExtraEditCannotEnterCompanionSuggestion() throws {
            let project = try PublicationFolder()
            defer { try? project.remove() }
            let extra = project.changed + "\n\nCall for help."
            try Data(extra.utf8).write(to: project.policy)
            let setup = project.draft
            let draft = PullUpdatePreview(
                root: project.root,
                files: [setup.files[0], .init(path: setup.files[1].path, original: project.original, current: extra)],
                selection: [0], repository: "team/handbook", number: nil, branch: "records", head: setup.head,
                login: "sam", email: "sam@example.invalid", pendingCommit: nil, pendingMessage: nil,
                base: setup.base)
            let result = try PullUpdateIntegrity.check(draft, scope: project.grant)
            XCTAssertFalse(result.report.issues.isEmpty)
            XCTAssertNil(result.companion)
        }

        @MainActor
        func testOnePageProposalChecksItsOwnBaseBeforeGitHubOrClipboardApproval() async throws {
            _ = NSApplication.shared
            let project = try PublicationFolder()
            defer { try? project.remove() }
            let newPage = project.folder.appendingPathComponent("Contacts.md")
            let text = "# Customer support\n\nContact: TBD"
            try Data(text.utf8).write(to: newPage)
            let proposal = FileProposal(
                repository: "team/handbook", branch: "main", path: "Staff/Contacts.md", markdown: text,
                url: try XCTUnwrap(URL(string: "https://github.com/team/handbook/new/main")),
                baseCommit: project.draft.head)
            let result = try PullUpdateIntegrity.check(proposal, scope: project.grant)
            XCTAssertEqual(result.report.issues.map(\.kind), [.gap])
            XCTAssertTrue(result.matchesSavedPages)
            let bar = PullIntegrityBar(scope: project.grant)
            let sheet = try FileProposalSheet(
                proposal: proposal, file: newPage, branch: "contacts", login: "sam", integrity: bar)
            defer { bar.stop() }
            XCTAssertFalse(sheet.publish.isEnabled)
            XCTAssertFalse(sheet.copyAndOpen.isEnabled)
            await bar.check?.value
            let keep = try XCTUnwrap(
                bar.arrangedSubviews.compactMap { $0 as? NSButton }.first {
                    $0.accessibilityIdentifier() == "Outgoing.Keep"
                })
            XCTAssertFalse(keep.isHidden)
            sheet.panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(keep.visibleRect.isEmpty)
            try await captureExploreWindow(sheet.panel, named: "file-proposal-check")
            sheet.panel.orderOut(nil)
            XCTAssertFalse(sheet.publish.isEnabled)
            XCTAssertFalse(sheet.copyAndOpen.isEnabled)
            XCTAssertTrue(sheet.cancel.isEnabled)
            keep.performClick(nil)
            XCTAssertTrue(sheet.publish.isEnabled)
            XCTAssertTrue(sheet.copyAndOpen.isEnabled)
        }

        func testAReplacedGrantCannotBeReused() throws {
            let project = try PublicationFolder()
            defer { try? project.remove() }
            try FileManager.default.moveItem(at: project.folder, to: project.root.appendingPathComponent("Prior"))
            try FileManager.default.createDirectory(at: project.folder, withIntermediateDirectories: false)
            XCTAssertThrowsError(try PullUpdateIntegrity.check(project.draft, scope: project.grant))
        }
    }
#endif
