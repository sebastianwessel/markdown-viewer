import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantSourceNavigationTests: XCTestCase {
    private func fixtures() throws -> (URL, URL) {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("deploy.md")
        let other = root.appendingPathComponent("route.md")
        let content = "# Deploy\n\n" + String(repeating: "A paragraph.\n\n", count: 100) + "Route east."
        try Data(content.utf8).write(to: source)
        try Data("# Recovery\n\nReturn west.".utf8).write(to: other)
        return (source, other)
    }

    private func mounted(_ url: URL) throws -> ReaderWindow {
        let reader = try ReaderWindow(root: url.deletingLastPathComponent(), document: url)
        let window = try XCTUnwrap(reader.window)
        window.setContentSize(NSSize(width: 1170, height: 680))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return reader
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<250 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(done())
    }

    private func press(_ control: NSControl) throws {
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    private func answer(in reader: ReaderWindow, including other: URL? = nil) async throws -> ReviewAssistant {
        // Install the test provider before the initial discovery can read real preferences.
        let suite = UUID().uuidString
        reader.assistantServices.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        reader.assistantServices.availability = { .available }
        #if !APP_STORE
            reader.assistantServices.discover = { [] }
        #endif
        let quote = other == nil ? "Route east." : "Return west."
        reader.assistantServices.localAnswer = { _ in "Follow this route [[cite:\(quote)]]" }
        reader.openAssistant(automatic: false)
        let chat = try XCTUnwrap(reader.activeAssistant)
        let panel = chat.panel
        try await wait { panel.ready }
        panel.providers.selectItem(withTitle: AssistantModel.onDevice.title)
        try press(panel.providers)
        if let other {
            XCTAssertTrue(panel.related.onInclude?([other], false) == true)
        }
        XCTAssertTrue(chat.prepareDraft("Which route?"))
        try press(panel.submit)
        try await wait { panel.ready && panel.transcript.textView.string.contains("[1]") }
        XCTAssertTrue(chat.prepareDraft("What about rollback?"))
        return chat
    }

    private func canGoBack(_ reader: ReaderWindow) -> Bool {
        reader.validateMenuItem(NSMenuItem(title: "", action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "["))
    }

    func testDocumentCitationReturnsToPriorPassageWithDraftIntact() async throws {
        let (source, _) = try fixtures()
        let reader = try mounted(source)
        defer { reader.close() }
        let chat = try await answer(in: reader)
        try await wait { reader.reader.contentView.bounds.minY > 50 }
        XCTAssertTrue(canGoBack(reader))
        reader.goBack(nil)
        try await wait { reader.reader.contentView.bounds.minY < 50 }
        XCTAssertTrue(reader.activeAssistant === chat)
        XCTAssertEqual(chat.panel.question.string, "What about rollback?")
        XCTAssertFalse(canGoBack(reader))
        chat.panel.transcript.onCitation?(0, 1)
        XCTAssertTrue(canGoBack(reader))
    }

    func testProjectCitationUsesOriginalChatWithoutSharingItWithSourceTab() async throws {
        let (source, other) = try fixtures()
        let sibling = try mounted(other)
        defer { sibling.close() }
        let owner = try mounted(source)
        defer { owner.close() }
        let chat = try await answer(in: owner, including: other)
        let transcript = chat.panel.transcript.textView.string
        let host = try XCTUnwrap(owner.window)
        let tab = try XCTUnwrap(sibling.window)
        var tabsOpened = 0
        defer { owner.onOpenSourceTab = nil }
        owner.onOpenSourceTab = { url in
            guard url == other else { return nil }
            tabsOpened += 1
            guard tabsOpened == 1 else { return nil }
            host.addTabbedWindow(tab, ordered: .above)
            tab.makeKeyAndOrderFront(nil)
            return sibling
        }
        chat.panel.transcript.onCitation?(0, 1)
        try await wait { host.tabGroup?.selectedWindow === tab }
        XCTAssertNil(sibling.activeAssistant)
        XCTAssertNil(owner.window?.attachedSheet)
        XCTAssertTrue(canGoBack(sibling))
        let group =
            sibling.window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "history" } as? NSToolbarItemGroup
        XCTAssertEqual(group?.subitems.first?.label, assistantString("Back to Assistant"))
        sibling.goBack(nil)
        try await wait { host.tabGroup?.selectedWindow === host }
        XCTAssertFalse(canGoBack(sibling))
        XCTAssertTrue(owner.activeAssistant === chat)
        XCTAssertEqual(chat.panel.question.string, "What about rollback?")
        XCTAssertEqual(chat.panel.transcript.textView.string, transcript)

        let project = try XCTUnwrap(chat.project)
        let overview = chat.analysis
        let reply = AssistantEvidence.parse(
            "[decision] Go east [[cite:Route east.]]\n[question] When do we recover? [[cite:Return west.]]",
            in: project.source)
        overview.load(
            source: project.source, turn: .init(question: "Review", answer: reply.answer, evidence: reply.evidence),
            project: project)
        let index = try XCTUnwrap(overview.findings.items.firstIndex { $0.evidence.first?.quote == "Return west." })
        overview.mark(index, .reviewed, revision: overview.revision)
        overview.perform(.show, at: index, revision: overview.revision)
        XCTAssertEqual(tabsOpened, 1, "Show should reuse the reader just visited from chat")
        try await wait { host.tabGroup?.selectedWindow === tab }
        XCTAssertTrue(canGoBack(sibling))
        sibling.goBack(nil)
        try await wait { host.tabGroup?.selectedWindow === host }
        XCTAssertTrue(chat.analysis === overview)
        XCTAssertEqual(overview.selection, index)
        XCTAssertEqual(overview.status[index], .reviewed)
        XCTAssertEqual(chat.panel.question.string, "What about rollback?")

        sibling.openedProjectRoot = nil
        chat.panel.transcript.onCitation?(0, 1)
        XCTAssertEqual(tabsOpened, 2, "A tab with different folder access must remain independent")
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        XCTAssertFalse(canGoBack(sibling))

        try Data("Changed independently.".utf8).write(to: other)
        chat.panel.transcript.onCitation?(0, 1)
        XCTAssertEqual(tabsOpened, 2, "Stale evidence must not even request a tab")
        XCTAssertFalse(canGoBack(sibling))
    }

    func testManualNavigationInvalidatesPassageReturnAndKeepsDocumentHistory() throws {
        let (source, other) = try fixtures()
        let reader = try mounted(source)
        defer { reader.close() }
        var returned = false
        reader.rememberPassageReturn(to: reader) { returned = true }
        XCTAssertTrue(canGoBack(reader))
        reader.navigate(to: other)
        XCTAssertEqual(reader.documentURL, other)
        reader.goBack(nil)
        XCTAssertEqual(reader.documentURL, source)
        XCTAssertFalse(returned)
        XCTAssertFalse(canGoBack(reader))
    }
}
