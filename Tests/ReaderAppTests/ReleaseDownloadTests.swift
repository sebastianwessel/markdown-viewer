#if !APP_STORE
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
}
#endif
