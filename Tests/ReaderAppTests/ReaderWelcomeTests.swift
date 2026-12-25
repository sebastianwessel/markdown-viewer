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
        window.setFrameAutosaveName("")
        let content = try XCTUnwrap(window.contentView)
        func welcome(in view: NSView) -> NSHostingView<ReaderWelcome>? {
            if let host = view as? NSHostingView<ReaderWelcome> { return host }
            for child in view.subviews {
                if let found = welcome(in: child) { return found }
            }
            return nil
        }
        let host = try XCTUnwrap(welcome(in: content))
        let pane = try XCTUnwrap(host.superview)
        let available = try XCTUnwrap(window.screen ?? NSScreen.main).visibleFrame
        let wide = min(1100, available.width)
        func checkWelcome(width: CGFloat, height: CGFloat) {
            // Mount the split view even when capture is off. A saved origin or
            // an offscreen resize can otherwise leave its clip rect stale.
            window.setContentSize(NSSize(width: width, height: height))
            window.center()
            window.orderBack(nil)
            content.superview?.layoutSubtreeIfNeeded()
            content.layoutSubtreeIfNeeded()
            let area = host.convert(host.bounds, to: content)
            XCTAssertFalse(area.isEmpty)
            XCTAssertTrue(content.bounds.contains(area))
            XCTAssertEqual(host.frame, pane.safeAreaLayoutGuide.frame)
            XCTAssertTrue(
                host.visibleRect.contains(host.bounds),
                "Welcome \(host.bounds) clipped to \(host.visibleRect) in window \(window.frame) on \(available)")
        }
        checkWelcome(width: window.contentMinSize.width, height: 360)
        try await captureExploreWindow(window, named: "welcome-compact")
        checkWelcome(width: wide, height: 360)
        try await captureExploreWindow(window, named: "welcome-short")
        checkWelcome(width: wide, height: min(660, available.height))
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
