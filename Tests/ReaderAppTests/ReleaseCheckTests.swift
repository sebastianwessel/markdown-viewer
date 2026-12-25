#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    final class ReleaseCheckTests: XCTestCase {
        private func evaluate(_ tag: String, version: String = "1.5.8", asset: String = "") throws
            -> ReleaseCheck.Result
        {
            let json = """
                {"tag_name":"\(tag)","draft":false,"prerelease":false,"assets":[\(asset)]}
                """
            return try ReleaseCheck.evaluate(Data(json.utf8), status: 200, installed: version)
        }

        @MainActor
        func testUpdateDialogOnlyOffersAvailableActions() async throws {
            _ = NSApplication.shared
            for result: ReleaseCheck.Result? in [nil, .current, .unpublished] {
                let alert = UpdateController.resultAlert(result, installed: "1.5.8")
                XCTAssertEqual(alert.buttons.map(\.title), [updateString("ok")])
                if result == nil { try await captureAlert(alert, named: "update-unavailable") }
            }
            let name = ReleaseDownload.filename
            let asset = """
                {"name":"\(name)","size":42000,"digest":"sha256:\(String(repeating: "a", count: 64))",
                "browser_download_url":"https://github.com/sebastianwessel/markdown-viewer/releases/download/v2.0.0/\(name)"}
                """
            for canDownload in [false, true] {
                let result = try evaluate("v2.0.0", asset: canDownload ? asset : "")
                let alert = UpdateController.resultAlert(result, installed: "1.5.8")
                let actions = canDownload ? ["download", "notes", "later"] : ["notes", "later"]
                XCTAssertEqual(alert.buttons.map(\.title), actions.map(updateString))
                XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\u{1b}")
                try await captureAlert(alert, named: canDownload ? "update-download" : "update-notes")
                if canDownload {
                    let accessory = try XCTUnwrap(alert.accessoryView as? CopyableAlertValue)
                    let command = accessory.field
                    XCTAssertTrue(accessory.bounds.contains(accessory.button.frame))
                    XCTAssertFalse(command.frame.intersects(accessory.button.frame))
                    XCTAssertEqual(command.stringValue, "brew upgrade --cask sebastianwessel/tap/markdown-viewer")
                    XCTAssertTrue(command.isSelectable)
                    XCTAssertFalse(command.isEditable)
                    XCTAssertGreaterThanOrEqual(command.frame.width, command.intrinsicContentSize.width)
                } else {
                    XCTAssertNil(alert.accessoryView)
                }
                XCTAssertTrue(alert.messageText.contains("2.0.0"))
                XCTAssertTrue(alert.informativeText.contains("1.5.8"))
                var pages: [URL] = []
                var warnings: [NSAlert] = []
                let browser = ProblemReporter(
                    run: { alert in
                        warnings.append(alert)
                        return .alertFirstButtonReturn
                    },
                    open: { url in
                        pages.append(url)
                        return false
                    })
                await UpdateController.respond(
                    to: result, with: canDownload ? .alertThirdButtonReturn : .alertSecondButtonReturn, browser: browser
                )
                XCTAssertTrue(pages.isEmpty)
                XCTAssertTrue(warnings.isEmpty)
                await UpdateController.respond(
                    to: result, with: canDownload ? .alertSecondButtonReturn : .alertFirstButtonReturn, browser: browser
                )
                let address = "https://github.com/sebastianwessel/markdown-viewer/releases/tag/v2.0.0"
                XCTAssertEqual(pages.map(\.absoluteString), [address])
                XCTAssertEqual(warnings.count, 1)
                let link = try XCTUnwrap(warnings.first?.accessoryView as? CopyableAlertValue)
                XCTAssertEqual(link.field.stringValue, address)
                XCTAssertTrue(link.field.isSelectable)
                XCTAssertFalse(link.field.isEditable)
                if canDownload { try await captureAlert(XCTUnwrap(warnings.first), named: "update-notes-browser") }
            }
        }

        func testComparesStrictReleaseTagsNumerically() throws {
            for tag in ["v2.0.0", "v1.10.0", "v1.5.10"] {
                guard case .available(let version, let download) = try evaluate(tag) else { return XCTFail(tag) }
                XCTAssertEqual("v" + version, tag)
                XCTAssertNil(download)
            }
            for tag in ["v1.5.8", "v0.9.9", "v1.4.99"] {
                guard case .current = try evaluate(tag) else { return XCTFail(tag) }
            }
            for tag in ["", "2.0.0", "v2.-1.0", "v2.0", "v2.0.0-beta", "v2.0.0/foo", "v02.0.0", "v2..0.0", "v2.٠.0"] {
                XCTAssertThrowsError(try evaluate(tag), tag)
            }
            XCTAssertThrowsError(try evaluate("v2.0.0", version: "dev"))
        }

        func testOnlyOffersVerifiedAssetFromRelease() throws {
            let name = ReleaseDownload.filename
            let asset = """
                {"name":"\(name)","size":42000,"digest":"sha256:\(String(repeating: "a", count: 64))",
                "browser_download_url":"https://github.com/sebastianwessel/markdown-viewer/releases/download/v2.0.0/\(name)"}
                """
            guard case .available(_, let download) = try evaluate("v2.0.0", asset: asset) else { return XCTFail() }
            XCTAssertNotNil(download)
            for incomplete in [
                asset.replacingOccurrences(of: "v2.0.0", with: "v1.0.0"),
                asset.replacingOccurrences(of: "digest", with: "unavailable"),
                asset.replacingOccurrences(of: "github.com", with: "example.com"),
                asset.replacingOccurrences(of: name, with: "other.zip"),
            ] {
                guard case .available(_, let missing) = try evaluate("v2.0.0", asset: incomplete) else {
                    return XCTFail()
                }
                XCTAssertNil(missing)
            }
        }

        func testNoReleaseAndNetworkErrorsAreDifferentOutcomes() throws {
            guard case .unpublished = try ReleaseCheck.evaluate(Data(), status: 404, installed: "0.2.0") else {
                return XCTFail()
            }
            for status in [200, 302, 403, 429, 500] {
                XCTAssertThrowsError(try ReleaseCheck.evaluate(Data(), status: status, installed: "1.0.0"))
            }
            for key in ["draft", "prerelease"] {
                let json = """
                    {"tag_name":"v3.0.0","draft":\(key == "draft"),"prerelease":\(key == "prerelease"),"assets":[]}
                    """
                XCTAssertThrowsError(try ReleaseCheck.evaluate(Data(json.utf8), status: 200, installed: "1.0.0"))
            }
        }
    }

    extension ReleaseCheckTests {
        @MainActor
        func testMenuDailyCadenceManualOverrideAndOptOut() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var lookups = 0
            var results = [ReleaseCheck.Result?]()
            let controller = UpdateController(
                defaults: defaults, installed: "1.2.3",
                lookup: { version in
                    XCTAssertEqual(version, "1.2.3")
                    lookups += 1
                    switch lookups {
                    case 1: return .current
                    case 2: return .available(version: "2.0.0", download: nil)
                    case 3: return .unpublished
                    default: throw URLError(.notConnectedToInternet)
                    }
                },
                canPresent: { true },
                present: {
                    results.append($0)
                    XCTAssertEqual($1, "1.2.3")
                })
            let menu = NSMenu()
            controller.addItem(to: menu)
            let manual = try XCTUnwrap(menu.item(at: 0))
            let command = try XCTUnwrap(manual.action)
            let initial = manual.title
            func waitForResult() async throws {
                for _ in 0..<100 {
                    if controller.validateMenuItem(manual) { return }
                    try await Task.sleep(for: .milliseconds(5))
                }
                XCTFail("Check remained active")
            }
            XCTAssertTrue(controller.automatic)
            controller.checkIfDue()
            XCTAssertNotEqual(manual.title, initial)
            XCTAssertFalse(controller.validateMenuItem(manual))
            controller.checkIfDue()
            try await waitForResult()
            controller.checkIfDue()
            XCTAssertEqual(lookups, 1)
            XCTAssertEqual(manual.title, initial)
            XCTAssertTrue(results.isEmpty)
            defaults.set(Date(timeIntervalSinceNow: -86401), forKey: "LastUpdateCheck")
            controller.checkIfDue()
            try await waitForResult()
            XCTAssertEqual(lookups, 2)
            guard case .available(let version, _) = results.first ?? nil else { return XCTFail() }
            XCTAssertEqual(version, "2.0.0")
            controller.toggleAutomatic()
            XCTAssertFalse(controller.automatic)
            defaults.removeObject(forKey: "LastUpdateCheck")
            controller.checkIfDue()
            XCTAssertTrue(controller.validateMenuItem(manual))
            XCTAssertTrue(NSApp.sendAction(command, to: manual.target, from: manual))
            try await waitForResult()
            guard case .unpublished = results.last ?? nil else { return XCTFail() }
            XCTAssertTrue(NSApp.sendAction(command, to: manual.target, from: manual))
            try await waitForResult()
            XCTAssertEqual(results.count, 3)
            XCTAssertNil(results.last ?? nil)
            controller.toggleAutomatic()
            XCTAssertTrue(controller.automatic)
        }

        @MainActor
        func testAutomaticOfferCanBeCancelledWhileAnotherSheetIsOpen() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var ready = false
            var attempted = false
            let controller = UpdateController(
                defaults: defaults, installed: "1.2.3",
                lookup: { _ in .available(version: "2.0.0", download: nil) },
                canPresent: {
                    attempted = true
                    return ready
                },
                present: { _, _ in XCTFail("Pending automatic update should have been suppressed") })
            let menu = NSMenu()
            controller.addItem(to: menu)
            let manual = try XCTUnwrap(menu.item(at: 0))
            controller.checkIfDue()
            for _ in 0..<100 where !attempted { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(attempted)
            controller.toggleAutomatic()
            ready = true
            await Task.yield()
            XCTAssertTrue(controller.validateMenuItem(manual))
            XCTAssertEqual(defaults.object(forKey: "AutomaticallyCheckForUpdates") as? Bool, false)
        }
    }
#endif
