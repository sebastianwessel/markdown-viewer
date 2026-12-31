#if !APP_STORE
    import AppKit
    import CryptoKit
    import XCTest

    @testable import ReaderApp

    final class ReleaseDownloadTests: XCTestCase {
        private let archive = Data([0x50, 0x4b, 0x03, 0x04, 0x14, 0x00])
        private let base = "https://github.com/sebastianwessel/markdown-viewer/releases/download/"

        private func asset(
            tag: String = "v1.2.3", url: String? = nil, size: Int64? = nil,
            digest: String? = nil
        ) -> ReleaseDownload? {
            let hash = "sha256:" + SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
            return ReleaseDownload(
                tag: tag,
                url: URL(string: url ?? base + tag + "/" + ReleaseDownload.filename)!,
                size: size ?? Int64(archive.count), digest: digest ?? hash)
        }

        /// The release job supplies the real final ZIP. Normal runs use the same path with an offline fixture.
        func testUpgradeFromPublishedVersionAndRecheck() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let env = ProcessInfo.processInfo.environment
            let version = env["MD_RELEASE_VERSION"] ?? "0.5.1"
            let name = ReleaseDownload.filename
            let bytes: Data
            let digest: String
            if let location = env["MD_RELEASE_DIRECTORY"] {
                let root = URL(fileURLWithPath: location)
                bytes = try Data(contentsOf: root.appendingPathComponent(name))
                let sums = try String(contentsOf: root.appendingPathComponent("SHA256SUMS.txt"), encoding: .utf8)
                digest = String(try XCTUnwrap(sums.split(separator: " ").first))
                XCTAssertEqual(sums, digest + "  " + name + "\n")
            } else {
                bytes = archive
                digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            }
            let tag = "v" + version
            let metadata = try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "draft": false, "prerelease": false,
                "assets": [
                    [
                        "name": name, "size": bytes.count, "digest": "sha256:" + digest,
                        "browser_download_url": base + tag + "/" + name,
                    ]
                ],
            ])
            func upgrade(from installed: String) throws -> ReleaseDownload? {
                guard
                    case .available(let offered, let download) = try ReleaseCheck.evaluate(
                        metadata, status: 200, installed: installed)
                else {
                    XCTFail("Expected an upgrade from \(installed)")
                    return nil
                }
                XCTAssertEqual(offered, version)
                return download
            }
            let asset = try XCTUnwrap(upgrade(from: "0.5.0"))
            for earlier in ["0.3.0", "0.4.0"] {
                XCTAssertEqual(try upgrade(from: earlier), asset)
            }
            let saved = try await asset.download(to: directory) { bytes }
            XCTAssertEqual(try Data(contentsOf: saved), bytes)
            XCTAssertNotNil(try saved.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
            guard case .current = try ReleaseCheck.evaluate(metadata, status: 200, installed: version) else {
                return XCTFail("The installed version should no longer trigger an update")
            }
        }

        func testValidatesRepositoryTagArchitectureSizeAndDigest() throws {
            let original = try XCTUnwrap(asset()).url.absoluteString
            for wrong in [
                original.replacingOccurrences(of: "sebastianwessel", with: "someone"),
                original.replacingOccurrences(of: "https:", with: "http:"),
                original.replacingOccurrences(of: "github.com", with: "github.com.example"),
                original.replacingOccurrences(of: ReleaseDownload.filename, with: "other.zip"),
                original.replacingOccurrences(of: "v1.2.3", with: "v1.2.4"),
                original + "?next=another-host",
            ] {
                XCTAssertNil(asset(url: wrong))
            }
            XCTAssertNil(asset(tag: "v1.2.3-beta"))
            XCTAssertNil(asset(tag: "../v1.2.3"))
            XCTAssertNil(asset(size: 0))
            XCTAssertNil(asset(size: 67_108_865))
            XCTAssertNil(asset(digest: "sha256:garbage"))
        }

        func testResponsesRequireGitHubHTTPSAndExpectedLength() throws {
            let release = try XCTUnwrap(asset())
            func accepts(_ value: String, status: Int = 200, length: String = "6") -> Bool {
                let response = HTTPURLResponse(
                    url: URL(string: value)!, statusCode: status,
                    httpVersion: nil, headerFields: ["Content-Length": length])!
                return release.accepts(response)
            }
            XCTAssertTrue(accepts(release.url.absoluteString))
            XCTAssertTrue(accepts("https://release-assets.githubusercontent.com/download?sig=example"))
            XCTAssertTrue(accepts("https://objects.githubusercontent.com/file"))
            XCTAssertFalse(accepts("https://user@release-assets.githubusercontent.com/file"))
            XCTAssertFalse(accepts("https://objects.githubusercontent.com:8443/file"))
            XCTAssertFalse(accepts("https://objects.githubusercontent.com.invalid/file"))
            XCTAssertFalse(accepts("http://release-assets.githubusercontent.com/file"))
            XCTAssertFalse(accepts(release.url.absoluteString, status: 404))
            XCTAssertFalse(accepts(release.url.absoluteString, length: "8"))
        }

        func testVerifiedDownloadPreservesQuarantineAndNeverOverwritesAnExistingFile() async throws {
            let release = try XCTUnwrap(asset())
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let bytes = archive
            let file = try await release.download(to: folder) { bytes }
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertTrue(file.lastPathComponent.contains("v1.2.3"))
            XCTAssertNotNil(try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
            let existing = Data("Keep this file".utf8)
            try existing.write(to: file)
            do {
                _ = try await release.download(to: folder) { bytes }
                XCTFail("Existing destination should have been rejected")
            } catch ReleaseDownload.Failure.cannotSave {}
            XCTAssertEqual(try Data(contentsOf: file), existing)
        }

        func testCorruptAndCancelledDownloadsLeaveNoFile() async throws {
            let release = try XCTUnwrap(asset())
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            for altered in [archive + Data([1]), archive.dropLast() + Data([1]), Data("broken".utf8)] {
                do {
                    _ = try await release.download(to: folder) { altered }
                    XCTFail("Unexpected success")
                } catch ReleaseDownload.Failure.invalidAsset {}
            }
            let bytes = archive
            let task = Task {
                try await release.download(to: folder) {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return bytes
                }
            }
            do {
                _ = try await task.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }

        @MainActor
        func testTransferCancellationClosesProgressWithoutSavingOrOpeningAnotherAlert() async throws {
            _ = NSApplication.shared
            let release = try XCTUnwrap(asset())
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let progress = DownloadProgress()
            let bytes = archive
            let result = await progress.run(release, folder: folder) {
                try await Self.cancelTransfer(progress.alert)
                return bytes
            }
            guard case .failure(let error) = result, error is CancellationError else {
                return XCTFail("The cancelled transfer must stop before saving")
            }
            XCTAssertFalse(progress.alert.window.isVisible)
            XCTAssertNil(release.completionAlert(for: result))
            XCTAssertNil(release.completionAlert(for: .failure(URLError(.cancelled))))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }

        @MainActor
        private static func cancelTransfer(_ alert: NSAlert) async throws {
            let bar = try XCTUnwrap(alert.accessoryView as? NSProgressIndicator)
            XCTAssertEqual(bar.accessibilityLabel(), alert.messageText)
            XCTAssertTrue(bar.isIndeterminate)
            let cancel = try XCTUnwrap(alert.buttons.first)
            XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
            XCTAssertNil(alert.window.defaultButtonCell)
            try await captureExploreWindow(alert.window, named: "update-transfer")
            XCTAssertTrue(cancel.sendAction(cancel.action, to: cancel.target))
            XCTAssertFalse(cancel.isEnabled)
        }

        @MainActor
        func testDownloadAlertsDistinguishRecoveryFromUnverifiedContent() async throws {
            _ = NSApplication.shared
            let release = try XCTUnwrap(asset())
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let bytes = archive
            let saved = try await release.download(to: folder) { bytes }
            let ready = try XCTUnwrap(release.completionAlert(for: .success(saved), pasteboard: pasteboard))
            try await captureAlert(ready, named: "update-downloaded")
            let command = try XCTUnwrap(ready.accessoryView as? CopyableAlertValue)
            XCTAssertTrue(command.field.isSelectable)
            XCTAssertEqual(command.field.stringValue, "brew upgrade --cask sebastianwessel/tap/markdown-viewer")
            XCTAssertGreaterThanOrEqual(command.field.bounds.width, command.field.attributedStringValue.size().width)
            XCTAssertFalse(command.field.frame.intersects(command.button.frame))
            XCTAssertFalse(ready.informativeText.contains(command.field.stringValue))
            XCTAssertEqual(ready.buttons.last?.keyEquivalent, "\u{1b}")
            let cases: [(Error, String, Bool)] = [
                (ReleaseDownload.Failure.invalidAsset, "invalid", false),
                (ReleaseDownload.Failure.cannotSave, "saveError", true),
                (URLError(.notConnectedToInternet), "networkError", true),
            ]
            for (error, message, canRetry) in cases {
                let alert = try XCTUnwrap(release.completionAlert(for: .failure(error), pasteboard: pasteboard))
                try await captureAlert(alert, named: "update-" + message)
                XCTAssertEqual(alert.alertStyle, .warning)
                XCTAssertEqual(alert.informativeText, localized(message, table: "ReleaseDownload"))
                XCTAssertEqual(alert.buttons.count, canRetry ? 2 : 1)
                if canRetry { XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\u{1b}") }
            }
        }
    }
#endif
