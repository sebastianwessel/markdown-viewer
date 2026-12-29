#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    final class DocumentTimelineTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private let guide = "-Review [Δ].md"
        private let old = "# Delivery 🟩\r\n\r\nLock the gate before calling dispatch.\r\n\r\nWait 15 seconds.\r\n"
        private var updated: String { old.replacingOccurrences(of: "15", with: "30") }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try git("init", "-q", "-b", "trunk")
        }

        override func tearDownWithError() throws {
            try FileManager.default.removeItem(at: root)
        }

        @discardableResult
        private func git(_ args: String...) throws -> String {
            let data = try GitInspection().run(
                ["--literal-pathspecs", "-c", "user.name=Atlas Reviewer", "-c", "user.email=atlas@example.invalid"]
                    + args, in: root)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        private func save(_ value: String, as path: String, title: String? = nil) throws -> URL {
            let url = root.appendingPathComponent(path)
            try Data(value.utf8).write(to: url)
            if let title {
                try git("add", "--", path)
                try git("commit", "-qm", title)
            }
            return url
        }

        @MainActor
        func testPreviousVisitIsFrozenAndScopedToThisCheckoutAndBranch() throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let visits = TimelineVisits(defaults: defaults)
            let file = try save(old, as: guide, title: "First")
            let initial = try XCTUnwrap(TimelineVisit(document: try DocumentTimeline.load(file)))
            XCTAssertNil(visits.enter(initial))
            let saved = try XCTUnwrap(defaults.array(forKey: TimelineVisits.key))
            XCTAssertFalse(String(describing: saved).contains(guide))
            XCTAssertFalse(String(describing: saved).contains("Delivery"))
            _ = try save(updated, as: guide, title: "Change timeout")
            let current = try XCTUnwrap(TimelineVisit(document: try DocumentTimeline.load(file)))
            XCTAssertNil(visits.enter(current))
            visits.leave()
            XCTAssertEqual(visits.enter(current), 0)
            XCTAssertEqual(visits.enter(current), 0)
            XCTAssertNil(current.previousIndex("unavailable"))
            try git("switch", "-qc", "alternate")
            let alternate = try XCTUnwrap(TimelineVisit(document: try DocumentTimeline.load(file)))
            XCTAssertNotEqual(current.identity, alternate.identity)
            XCTAssertNil(visits.enter(alternate))
            defaults.removeObject(forKey: TimelineVisits.key)
            XCTAssertNil(visits.enter(current))
            try git("switch", "-q", "--detach")
            XCTAssertNil(try TimelineVisit(document: DocumentTimeline.load(file)))
        }

        @MainActor
        func testReturningReaderCanInspectTheLastVisitUntilRecentsAreCleared() async throws {
            try XCTSkipIf(
                CGSessionCopyCurrentDictionary() == nil, "AppKit sheets and popovers require a desktop session.")
            final class VisibleReader: NSWindow {
                override var isKeyWindow: Bool { true }
            }
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let window = VisibleReader(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let timeline = TimelineController(defaults: defaults)
            timeline.mount(in: try XCTUnwrap(window.contentView))
            let file = try save(old, as: guide, title: "First")
            timeline.read(file, source: old)
            await timeline.discovery?.value
            XCTAssertFalse(timeline.canCompareVisit)
            timeline.visits.leave()
            _ = try save(updated, as: guide)
            timeline.read(file, source: updated)
            await timeline.discovery?.value
            XCTAssertTrue(timeline.canCompareVisit)
            let inspect = try XCTUnwrap(timeline.bar.onVisit)
            inspect()
            for _ in 0..<200 where window.attachedSheet == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            let sheet = try XCTUnwrap(window.attachedSheet)
            XCTAssertEqual(sheet.title, timelineString("sinceVisit"))
            window.endSheet(sheet)
            WorkspaceFiles.clearRecents(defaults: defaults)
            XCTAssertNil(timeline.bar.onVisit)
            XCTAssertFalse(timeline.canCompareVisit)
            XCTAssertFalse(WorkspaceFiles.hasRecents(defaults: defaults))
        }

        func testMatchingRequiresTheSameFileAndWorkingRevision() async throws {
            let file = try save(old, as: guide, title: "First")
            let second = try save(old, as: "Another.md", title: "Identical bytes")
            let clean = try DocumentTimeline.load(file)
            let inspection = GitInspection()
            let original = try await inspection.snapshot(for: file)
            let other = try await inspection.snapshot(for: second)
            XCTAssertTrue(clean.matches(original))
            XCTAssertFalse(clean.matches(other))
            _ = try save(updated, as: guide)
            let working = try await inspection.snapshot(for: file)
            XCTAssertFalse(clean.matches(working))
            XCTAssertTrue(try DocumentTimeline.load(file).matches(working))
        }

        func testRenameAndExactParentSurviveOtherCommitsAndStagedContent() throws {
            _ = try save(old, as: guide, title: "Add delivery procedure")
            let first = try git("rev-parse", "HEAD")
            try git("mv", "--", guide, "Intermediate.md")
            try git("commit", "-qm", "Rename only")
            _ = try save("unrelated", as: "Other.md", title: "Other change")
            let parent = try git("rev-parse", "HEAD")
            let path = ":(glob)Delivery*.md"
            try git("mv", "--", "Intermediate.md", path)
            let file = try save(updated, as: path, title: "Rename and extend timeout")
            let changed = try git("rev-parse", "HEAD")
            _ = try save("other", as: "Other.md", title: "Other after")
            let head = try git("rev-parse", "HEAD")
            let clean = try DocumentTimeline.load(file)
            XCTAssertFalse(clean.partial)
            XCTAssertTrue(clean.isCurrent())
            XCTAssertEqual(clean.entries.map(\.commit), [first, changed])
            let firstChange = try XCTUnwrap(clean.entries.first)
            XCTAssertTrue(firstChange.isAddition)
            XCTAssertEqual(firstChange.before, "")
            XCTAssertEqual(firstChange.after, old)
            XCTAssertEqual(firstChange.path, guide)
            XCTAssertNil(firstChange.parent)
            let latest = try XCTUnwrap(clean.entries.last)
            XCTAssertEqual(latest.before, old)
            XCTAssertEqual(latest.after, updated)
            XCTAssertEqual(latest.parent, parent)
            XCTAssertEqual(latest.oldPath, "Intermediate.md")
            XCTAssertEqual(latest.path, path)
            XCTAssertEqual(latest.title, "Rename and extend timeout")
            XCTAssertEqual(latest.author, "Atlas Reviewer")
            XCTAssertGreaterThan(latest.date.timeIntervalSince1970, 0)
            let patch = try clean.patch(for: 1)
            XCTAssertTrue(patch.hasPrefix("--- a/Intermediate.md\n+++ b/\(path)\n@@ -2,4 +2,4 @@"))
            XCTAssertTrue(patch.contains("-Wait 15 seconds.\r\n+Wait 30 seconds.\r\n"))
            _ = try save("staged", as: path)
            try git("add", "--", path)
            _ = try save("edited", as: path)
            XCTAssertFalse(clean.isCurrent())
            XCTAssertThrowsError(try clean.patch(for: 0))
            let dirty = try DocumentTimeline.load(file)
            XCTAssertEqual(dirty.entries.count, 3)
            let working = try XCTUnwrap(dirty.entries.last)
            XCTAssertNil(working.commit)
            XCTAssertEqual(working.parent, head)
            XCTAssertEqual(working.before, updated)
            XCTAssertEqual(working.after, "edited")
            try git("commit", "-qm", "Advance HEAD")
            XCTAssertFalse(dirty.isCurrent())
        }

        func testReloadingASelectedCommitRejectsWorkingSlotsAndDifferentCheckouts() throws {
            let file = try save(old, as: guide, title: "First")
            _ = try save(updated, as: guide)
            let original = try DocumentTimeline.load(file)
            _ = try save("Changed elsewhere", as: guide)
            XCTAssertThrowsError(try original.patch(for: 0))
            XCTAssertThrowsError(try original.reloadingCommit(at: 1))
            let (fresh, slot) = try original.reloadingCommit(at: 0)
            XCTAssertEqual(fresh.entries[slot], original.entries[0])
            XCTAssertEqual(fresh.current, "Changed elsewhere")
            XCTAssertTrue(try fresh.patch(for: slot).contains("Lock the gate"))
            try git("switch", "-qc", "alternate")
            XCTAssertThrowsError(try original.reloadingCommit(at: 0))
            try git("switch", "-q", "trunk")
            _ = try save("Another change", as: "Other.md", title: "Advance HEAD")
            XCTAssertThrowsError(try original.reloadingCommit(at: 0))
        }

        func testUnbornEmptyAdditionAndDeletionAreDistinctFromMissingFiles() throws {
            let url = try save("", as: guide)
            let new = try DocumentTimeline.load(url)
            XCTAssertTrue(try XCTUnwrap(new.entries.last).isAddition)
            _ = try save("", as: guide, title: "Empty file")
            XCTAssertFalse(new.isCurrent())
            try FileManager.default.removeItem(at: url)
            let deletion = try DocumentTimeline.load(url)
            XCTAssertEqual(deletion.entries.map(\.isAddition), [true, false])
            XCTAssertEqual(deletion.entries.map(\.isDeletion), [false, true])
            XCTAssertNil(deletion.entries.last?.commit)
            try git("commit", "-qam", "Remove")
            let removed = try DocumentTimeline.load(url)
            XCTAssertFalse(removed.partial)
            XCTAssertTrue(try XCTUnwrap(removed.entries.last).isDeletion)
            XCTAssertEqual(removed.entries.last?.title, "Remove")
            XCTAssertTrue(try removed.patch(for: 1).contains("+++ /dev/null"))
        }

        func testWorkingRenameAndRealFirstParentMerge() throws {
            _ = try save(old, as: guide, title: "First")
            try git("switch", "-qc", "feature")
            _ = try save(updated, as: guide, title: "Extend")
            try git("switch", "-q", "trunk")
            _ = try save("unrelated", as: "Other.md", title: "Other")
            let parent = try git("rev-parse", "HEAD")
            try git("merge", "--no-ff", "-qm", "Integrate", "feature")
            let head = try git("rev-parse", "HEAD")
            try git("mv", "--", guide, "New.md")
            let url = try save(updated + "Check dispatch.\n", as: "New.md")
            let result = try DocumentTimeline.load(url)
            XCTAssertFalse(result.partial)
            XCTAssertEqual(result.entries.count, 3)
            let merged = try XCTUnwrap(result.entries.first { $0.commit == head })
            XCTAssertEqual(merged.parent, parent)
            XCTAssertEqual(merged.before, old)
            XCTAssertEqual(merged.after, updated)
            let disk = try XCTUnwrap(result.entries.last)
            XCTAssertNil(disk.commit)
            XCTAssertEqual(disk.oldPath, guide)
            XCTAssertEqual(disk.path, "New.md")
            XCTAssertEqual(disk.before, updated)
            XCTAssertEqual(disk.parent, head)
        }

        func testNoFiltersOrDiffHelpersRunAndInvalidTextCannotBecomeAnAddition() throws {
            let file = try save("bad\0binary", as: guide, title: "Not text")
            XCTAssertThrowsError(try DocumentTimeline.load(file))
            _ = try save(old, as: guide, title: "Replace")
            _ = try save(updated, as: guide, title: "Update")
            _ = try save("*.md diff=example filter=example\n", as: ".gitattributes")
            for key in ["diff.external", "diff.example.textconv", "filter.example.clean", "core.fsmonitor"] {
                try git("config", key, "touch called && cat")
            }
            let index = root.appendingPathComponent(".git/index")
            let bytes = try Data(contentsOf: index)
            let timeline = try DocumentTimeline.load(file)
            XCTAssertTrue(timeline.partial)
            XCTAssertEqual(timeline.entries.map(\.title), ["Update"])
            XCTAssertEqual(try Data(contentsOf: index), bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("called").path))
            let link = root.appendingPathComponent("Link.md")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            XCTAssertThrowsError(try DocumentTimeline.load(link))
        }

        func testBoundedHistoryKeepsBothSidesAndRejectsAnArtificialShallowRoot() throws {
            var stream = ""
            for number in 1...55 {
                let text = "Edition \(number)"
                let block = "data \(text.utf8.count)\n\(text)\n"
                stream +=
                    "commit refs/heads/trunk\ncommitter Editor <editor@example.invalid> \(1_750_000_000 + number) +0000\n"
                stream += block + "M 100644 inline Guide.md\n" + block + "\n"
            }
            _ = try GitInspection().run(["fast-import", "--quiet"], in: root, input: Data((stream + "done\n").utf8))
            let file = try save("Edition 55", as: "Guide.md")
            let timeline = try DocumentTimeline.load(file)
            XCTAssertTrue(timeline.partial)
            XCTAssertEqual(timeline.entries.count, 48)
            XCTAssertEqual(timeline.entries.first?.before, "Edition 7")
            XCTAssertEqual(timeline.entries.first?.after, "Edition 8")
            XCTAssertEqual(timeline.entries.last?.after, "Edition 55")
            XCTAssertFalse(timeline.entries.contains(where: \.isAddition))
            let boundary = try git("rev-parse", "HEAD~2")
            try Data((boundary + "\n").utf8).write(to: root.appendingPathComponent(".git/shallow"))
            let shallow = try DocumentTimeline.load(file)
            XCTAssertTrue(shallow.partial)
            XCTAssertEqual(shallow.entries.map(\.before), ["Edition 53", "Edition 54"])
            XCTAssertEqual(shallow.entries.map(\.after), ["Edition 54", "Edition 55"])
        }
    }

#endif
