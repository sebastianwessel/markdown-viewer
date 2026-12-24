import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderWelcomeTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testFreshLaunchOnlyAndMigrationWithoutRestoringUnavailableWorkspace() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = ReaderLaunchWorkspace(defaults: defaults)
        XCTAssertTrue(workspace.shouldShowFirstSteps(recentDocuments: []))
        let base = try fixture()
        XCTAssertFalse(workspace.shouldShowFirstSteps(recentDocuments: [base.appendingPathComponent("missing.md")]))
        defaults.set("Dark", forKey: "ReaderTheme")
        XCTAssertFalse(workspace.shouldShowFirstSteps(recentDocuments: []))
        defaults.removeObject(forKey: "ReaderTheme")
        workspace.remember(base)
        try FileManager.default.removeItem(at: base)
        XCTAssertFalse(workspace.shouldShowFirstSteps(recentDocuments: []))
        XCTAssertNil(workspace.restore(recentDocuments: []))
        workspace.recordLaunch()
        workspace.clear()
        XCTAssertFalse(ReaderLaunchWorkspace(defaults: defaults).shouldShowFirstSteps(recentDocuments: []))
    }

    func testOpeningAndSetupAreExplicitAndTipsNeverCoverADocument() async throws {
        _ = NSApplication.shared
        let reader = try ReaderWindow(firstSteps: true)
        defer { reader.close() }
        var events: [String] = []
        reader.onSetup = { events.append("setup") }
        reader.onNewMarkdown = { _ in events.append("new") }
        reader.onOpenDocument = { events.append("open") }
        let window = try XCTUnwrap(reader.window)
        let content = try XCTUnwrap(window.contentView)
        func welcome(in view: NSView) -> NSHostingView<ReaderWelcome>? {
            if let host = view as? NSHostingView<ReaderWelcome> { return host }
            for child in view.subviews {
                if let found = welcome(in: child) { return found }
            }
            return nil
        }
        let host = try XCTUnwrap(welcome(in: content))
        for width in [520, 1100] {
            window.setContentSize(NSSize(width: width, height: 360))
            content.layoutSubtreeIfNeeded()
            let area = host.convert(host.bounds, to: content)
            XCTAssertFalse(area.isEmpty)
            XCTAssertTrue(content.bounds.contains(area))
            XCTAssertTrue(host.visibleRect.contains(host.bounds))
            if width == 520 { try await captureExploreWindow(window, named: "welcome-compact") }
        }
        window.setContentSize(NSSize(width: 1100, height: 660))
        try await captureExploreWindow(window, named: "welcome-first-steps")
        XCTAssertTrue(host.rootView.firstSteps)
        XCTAssertTrue(events.isEmpty)
        XCTAssertNil(window.attachedSheet)
        host.rootView.setup()
        host.rootView.new()
        host.rootView.open()
        XCTAssertEqual(events, ["setup", "new", "open"])
        let file = try fixture().appendingPathComponent("Guide.md")
        try Data("# Start".utf8).write(to: file)
        reader.navigate(to: file)
        reader.showWelcome(firstSteps: true)
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertNil(welcome(in: content))
    }
}
