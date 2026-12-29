import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class RelatedPassageTests: XCTestCase {
    private func folder(_ documents: [String: String] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for (path, source) in documents {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(source.utf8).write(to: file)
        }
        return root
    }

    func testAtlasPrioritizesActualInstructionDecisionAndDiagram() throws {
        let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let root = try folder().appendingPathComponent("Atlas", isDirectory: true)
        try FileManager.default.copyItem(at: atlas, to: root)
        let document = root.appendingPathComponent("operations/rollback.md")
        let source = try String(contentsOf: document, encoding: .utf8)
        let index = try RelatedPassageIndex.scan(root: root, document: document, source: source, focus: "above 2%")
        XCTAssertFalse(index.partial)
        let first = index.matches.prefix(3)
        XCTAssertEqual(Set(first.map { $0.url.lastPathComponent }), ["rollout.md", "002-alarm.md", "recovery.mmd"])
        XCTAssertTrue(first.allSatisfy { $0.quote.contains("2%") })
        let decision = try XCTUnwrap(first.first { $0.url.lastPathComponent == "002-alarm.md" })
        XCTAssertEqual(decision.reason, .backlink)
        XCTAssertTrue(decision.metadata.contains("accepted"))
        XCTAssertTrue(decision.quote.contains("exceeds"))
        XCTAssertEqual(decision.heading, "Trigger")
        let rollout = try XCTUnwrap(first.first { $0.url.lastPathComponent == "rollout.md" })
        XCTAssertEqual(rollout.heading, "Rollback")
        XCTAssertEqual(rollout.reason, .linked)
        for match in index.matches {
            let text = try XCTUnwrap(String(data: match.bytes, encoding: .utf8))
            XCTAssertEqual((text as NSString).substring(with: match.range), match.quote)
        }
    }

    func testLinksBacklinksWikiAmbiguityAndInvalidation() throws {
        let text = "[Guide][ref]\n\n[ref]: notes/foo.md#second\n\n[[Topic]]\n\n[[Other name]]\n\n`[no](ignore.md)`"
        let root = try folder([
            "main.md": text, "notes/foo.md": "# First\n\n## Second\n\nHello", "notes/Topic.md": "one",
            "source.md": "# Test\n\n[back](main.md)", "alias.md": "---\naliases: [Other name]\n---\n\nExample",
            "ignore.md": "   `[x](main.md)`\n\n```\n[not a link](main.md)\n```",
        ])
        let file = root.appendingPathComponent("main.md")
        func scan(_ old: RelatedPassageIndex? = nil) throws -> RelatedPassageIndex {
            try RelatedPassageIndex.scan(root: root, document: file, source: text, focus: "", previous: old?.library)
        }
        let first = try scan()
        XCTAssertEqual(
            Set(first.matches.map { $0.url.lastPathComponent }), ["foo.md", "Topic.md", "source.md", "alias.md"])
        XCTAssertEqual(first.matches.first { $0.url.lastPathComponent == "foo.md" }?.quote, "## Second")
        XCTAssertEqual(first.matches.first { $0.url.lastPathComponent == "source.md" }?.reason, .backlink)
        try Data("two".utf8).write(to: root.appendingPathComponent("Topic.md"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("source.md"))
        let second = try scan(first)
        XCTAssertEqual(second.matches.filter { $0.reason == .ambiguous }.count, 2)
        XCTAssertFalse(second.matches.contains { $0.reason == .backlink })
        XCTAssertFalse(try XCTUnwrap(first.matches.first { $0.reason == .backlink }).current)
        try Data("unrelated".utf8).write(to: root.appendingPathComponent("alias.md"))
        XCTAssertFalse(try scan(second).matches.contains { $0.url.lastPathComponent == "alias.md" })
    }

    func testUnlinkedImpactAndExclusions() throws {
        let before = "Heading\n\nSet OLD_TIMEOUT to 2%."
        let changed = "Heading\n\nSet NEW_LIMIT to 3%."
        let focus = RelatedPassageIndex.impact(before: before, current: changed).focus
        XCTAssertTrue(focus.contains("OLD_TIMEOUT"))
        XCTAssertTrue(focus.contains("NEW_LIMIT"))
        let root = try folder([
            "main.md": before, "new.md": "Use NEW_LIMIT for retries.", "old.md": "Keep OLD_TIMEOUT.",
            "unrelated.md": "Other service: 2%", "vendor/doc.md": "OLD_TIMEOUT", "hidden/.git": "ignored",
            "hidden/out.md": "OLD_TIMEOUT", ".secret.md": "NEW_LIMIT", "dist/generated.md": "OLD_TIMEOUT",
        ])
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked.md"),
            withDestinationURL: root.appendingPathComponent("new.md"))
        let file = root.appendingPathComponent("main.md")
        let index = try RelatedPassageIndex.scan(root: root, document: file, source: changed, focus: focus)
        XCTAssertEqual(Set(index.matches.map { $0.url.lastPathComponent }), ["old.md", "new.md"])
        XCTAssertTrue(index.matches.allSatisfy { $0.reason == .possible })
        XCTAssertTrue(
            try RelatedPassageIndex.scan(root: root, document: file, source: before, focus: focus, limit: 1).partial)
        XCTAssertThrowsError(
            try RelatedPassageIndex.scan(
                root: root.appendingPathComponent("vendor"), document: file,
                source: before, focus: focus))
    }

    func testAuthorizedWindowRestoresSelectionAndPreservesDraft() throws {
        _ = NSApplication.shared
        let text = "# Deploy\n\nUse **OLD_TIMEOUT**.\n\n[More](other.md)"
        let root = try folder(["main.md": text, "other.md": "# Settings\n\nUse OLD_TIMEOUT for this region."])
        let file = root.appendingPathComponent("main.md")
        let standalone = try ReaderWindow(url: file)
        defer { standalone.close() }
        XCTAssertFalse(standalone.canShowRelatedPassages)
        let owner = try ReaderWindow(root: root, document: file)
        defer { owner.close() }
        XCTAssertTrue(owner.canShowRelatedPassages)
        let view = owner.reader.textView
        let range = (view.string as NSString).range(of: "OLD_TIMEOUT")
        view.setSelectedRange(range)
        XCTAssertNotNil(owner.relatedPassages.selectionAction())
        XCTAssertNotNil(owner.relatedPassages.headingAction(id: "deploy"))
        let index = try RelatedPassageIndex.scan(root: root, document: file, source: text, focus: "OLD_TIMEOUT")
        let match = try XCTUnwrap(index.matches.first)
        owner.relatedPassages.open(match)
        XCTAssertEqual(owner.documentURL, match.url)
        XCTAssertTrue((view.string as NSString).substring(with: view.selectedRange()).contains("OLD_TIMEOUT"))
        owner.goBack(nil)
        XCTAssertEqual(owner.documentURL, file)
        XCTAssertEqual(view.selectedRange(), range)
        XCTAssertNil(owner.activeAssistant)
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: owner)
        XCTAssertFalse(owner.canReviewImpact)
        writer.editor.insertText("NEW_LIMIT", replacementRange: (text as NSString).range(of: "OLD_TIMEOUT"))
        XCTAssertTrue(owner.canReviewImpact)
        let sibling = try ReaderWindow(root: root, document: match.url)
        defer { sibling.close() }
        owner.onOpenSourceTab = { $0 == match.url ? sibling : nil }
        owner.relatedPassages.open(match)
        XCTAssertTrue(writer.editor.string.contains("NEW_LIMIT"))
        XCTAssertEqual(owner.documentURL, file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        writer.editor.undoManager?.undo()
        XCTAssertFalse(owner.canReviewImpact)
    }

    func testStandaloneSelectionOpensOnlyMarkedTextAndProtectsDraft() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let root = try folder(["main.md": "Deploy on **Friday**. Private context."])
        let owner = try ReaderWindow(url: root.appendingPathComponent("main.md"))
        defer { owner.close() }
        owner.showWindow(nil)
        owner.window?.contentView?.layoutSubtreeIfNeeded()
        let view = owner.reader.textView
        let title = assistantString("Ask Assistant")
        XCTAssertTrue(owner.window?.makeFirstResponder(view) == true)
        view.setSelectedRange((view.string as NSString).range(of: "Friday"))
        owner.reader.finishSelection()
        let bar = try XCTUnwrap(owner.reader.selectionToolbar)
        #if APP_STORE
            XCTAssertFalse(bar.buttons.contains { $0.title == passageString("related") })
        #else
            XCTAssertEqual(bar.buttons.first?.title, passageString("related"))
            XCTAssertNil(owner.exploreRoot)
        #endif
        try XCTUnwrap(bar.buttons.first { $0.title == title }).performClick(nil)
        let assistant = try XCTUnwrap(owner.activeAssistant)
        XCTAssertTrue(assistant.sharedContent.hasSuffix("Friday"))
        XCTAssertFalse(assistant.sharedContent.contains("Private context"))
        XCTAssertTrue(assistant.panel.question.string.isEmpty)
        XCTAssertTrue(assistant.canReplaceDraft)
        assistant.panel.question.string = "Which time zone?"
        XCTAssertTrue(owner.window?.makeFirstResponder(view) == true)
        view.setSelectedRange((view.string as NSString).range(of: "Deploy"))
        owner.reader.finishSelection()
        let next = try XCTUnwrap(owner.reader.selectionToolbar)
        XCTAssertFalse(next.buttons.contains { $0.title == title })
        XCTAssertEqual(assistant.panel.question.string, "Which time zone?")
        assistant.panel.question.string = ""
    }

    #if !APP_STORE
        func testMountedLookupSuggestsEvidenceAndSpaceCanRemoveItWithoutSending() async throws {
            try XCTSkipIf(
                CGSessionCopyCurrentDictionary() == nil, "AppKit sheets and popovers require a desktop session.")
            _ = NSApplication.shared
            let text = "# Deploy\n\nUse **OLD_TIMEOUT**.\n\n[More](other.md)\n\nPrivate material"
            let root = try folder([
                "main.md": text, "other.md": "# Settings\n\nUse OLD_TIMEOUT for this region.\n\nOther private material",
            ])
            let file = root.appendingPathComponent("main.md")
            let owner = try ReaderWindow(root: root, document: file)
            try prepareExploreProvider(owner)
            owner.relatedPassages.chatServices.confirm = { _, _ in .cancel }
            defer { owner.close() }
            owner.window?.setContentSize(NSSize(width: 720, height: 500))
            owner.showWindow(nil)
            owner.window?.contentView?.layoutSubtreeIfNeeded()
            let view = owner.reader.textView
            let selection = (view.string as NSString).range(of: "OLD_TIMEOUT")
            view.setSelectedRange(selection)
            XCTAssertTrue(owner.window?.makeFirstResponder(view) == true)
            owner.reader.finishSelection()
            let bar = try XCTUnwrap(owner.reader.selectionToolbar)
            try await captureExploreWindow(XCTUnwrap(owner.window), named: "selection-actions")
            try XCTUnwrap(bar.buttons.first { $0.title == passageString("related") }).performClick(nil)
            let list = try XCTUnwrap(owner.relatedPassages.list)
            for _ in 0..<200 where list.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(list.rows.count, 2)
            XCTAssertNil(owner.activeAssistant)
            XCTAssertEqual(list.rows.first?.reason, .selection)
            XCTAssertEqual(list.rows.first?.quote, "Use **OLD_TIMEOUT**.")
            XCTAssertEqual(list.rows.last?.quote, "Use OLD_TIMEOUT for this region.")
            list.view.layoutSubtreeIfNeeded()
            XCTAssertFalse(list.view.visibleRect.isEmpty)
            XCTAssertNotNil(list.view.window)
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? NSTableView }.first)
            for _ in 0..<300 where list.explainTitle == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotNil(list.explainTitle)
            let disclosure = try XCTUnwrap(
                descendants(list.view).compactMap { $0 as? NSButton }.first {
                    $0.identifier?.rawValue == "ExploreSources"
                })
            XCTAssertTrue(table.isHiddenOrHasHiddenAncestor)
            disclosure.performClick(nil)
            list.view.layoutSubtreeIfNeeded()
            XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(list.selected, [1])
            for row in 0..<2 {
                let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
                let check = try XCTUnwrap(descendants(cell).compactMap { $0 as? NSButton }.first)
                if row == 0 {
                    XCTAssertTrue(check.isHidden)
                } else {
                    XCTAssertGreaterThan(check.bounds.width, 8)
                    table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    let space = try XCTUnwrap(
                        NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [],
                            timestamp: 0, windowNumber: table.window?.windowNumber ?? 0, context: nil,
                            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
                    table.keyDown(with: space)
                    XCTAssertTrue(list.selected.isEmpty)
                    XCTAssertEqual(owner.relatedPassages.chat?.assistant.project?.files.count, 1)
                    table.keyDown(with: space)
                }
            }
            XCTAssertEqual(list.selected, [1])
            for _ in 0..<200 where owner.relatedPassages.chat?.assistant.project == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(owner.activeAssistant)
            XCTAssertNil(owner.window?.attachedSheet)
            let project = try XCTUnwrap(owner.relatedPassages.chat?.assistant.project)
            XCTAssertTrue(project.excerptsOnly)
            XCTAssertEqual(project.highlight, "OLD_TIMEOUT")
            XCTAssertEqual(project.firstPassage, "Use **OLD_TIMEOUT**.")
            XCTAssertEqual(project.files.count, 2)
            XCTAssertFalse(project.source.contains("private material"))
            XCTAssertFalse(project.source.contains("Private material"))
            XCTAssertFalse(project.source.contains("# Deploy"))
            XCTAssertTrue(owner.relatedPassages.list === list)
        }
    #endif
    func testBoundedInventoryAndWarmRefresh() throws {
        let source = "Only settings for READ_TIMEOUT apply."
        let root = try folder(["main.md": source])
        let file = root.appendingPathComponent("main.md")
        for number in 0..<500 {
            let topic = number.isMultiple(of: 100) ? "READ_TIMEOUT" : "ARCHIVE_AGE"
            let content = "# Section \(number)\n\nSet \(topic) in the staging deployment."
            try Data(content.utf8).write(to: root.appendingPathComponent("section-\(number).md"))
        }
        let start = ContinuousClock.now
        let first = try RelatedPassageIndex.scan(root: root, document: file, source: source, focus: "READ_TIMEOUT")
        let cold = start.duration(to: .now)
        XCTAssertFalse(first.partial)
        XCTAssertEqual(first.matches.count, 5)
        let warmStart = ContinuousClock.now
        let second = try RelatedPassageIndex.scan(
            root: root, document: file, source: source, focus: "READ_TIMEOUT", previous: first.library)
        let elapsed = warmStart.duration(to: .now)
        XCTAssertFalse(second.partial)
        XCTAssertEqual(first.matches.map(\.url), second.matches.map(\.url))
        let bounded = try RelatedPassageIndex.scan(
            root: root, document: file, source: source, focus: "READ_TIMEOUT", previous: second.library, limit: 128)
        XCTAssertTrue(bounded.partial)
        print("Related passages on 500 local files. Cold \(cold), warm including inventory revalidation \(elapsed)")
    }
}
