#if !APP_STORE
    import AppKit
    import CoreServices
    import CryptoKit

    /// A download is an explicit handoff to Finder. Never launch, unpack or replace
    /// an app based on release metadata. SHA-256 checks the transfer, not the publisher.
    struct ReleaseDownload: Sendable, Equatable {
        #if arch(arm64)
            static let filename = "MarkdownViewer-macOS-arm64.zip"
        #elseif arch(x86_64)
            static let filename = "MarkdownViewer-macOS-x86_64.zip"
        #else
            static let filename = ""
        #endif

        enum Failure: Error { case invalidAsset, cannotSave }
        let tag: String
        let url: URL
        let size: Int64
        private let digest: String
        private static let repository = "https://github.com/sebastianwessel/markdown-viewer"

        init?(tag: String, url: URL, size: Int64, digest: String) {
            guard !Self.filename.isEmpty, (1...67_108_864).contains(size),
                tag.wholeMatch(of: #/v[0-9]+\.[0-9]+\.[0-9]+/#) != nil,
                url.absoluteString == "\(Self.repository)/releases/download/\(tag)/\(Self.filename)",
                digest.wholeMatch(of: #/sha256:[0-9a-f]{64}/#) != nil
            else { return nil }
            self.tag = tag
            self.url = url
            self.size = size
            self.digest = digest
        }

        private func receive() async throws -> Data {
            let config = URLSessionConfiguration.ephemeral
            config.urlCredentialStorage = nil
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpAdditionalHeaders = ["User-Agent": "MarkdownViewer"]
            config.urlCache = nil
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            let session = URLSession(configuration: config, delegate: AssetRedirects(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.bytes(from: url)
            guard accepts(response) else { throw Failure.invalidAsset }
            var data = Data()
            data.reserveCapacity(Int(size))
            for try await byte in bytes {
                guard data.count < size else { throw Failure.invalidAsset }
                data.append(byte)
            }
            return data
        }

        func accepts(_ response: URLResponse) -> Bool {
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                let final = http.url, final == url || AssetRedirects.allowed(final)
            else { return false }
            return http.expectedContentLength < 0 || http.expectedContentLength == size
        }

        func download(to directory: URL, transfer: (@Sendable () async throws -> Data)? = nil) async throws -> URL {
            try Task.checkCancellation()
            let bytes = try await (transfer ?? receive)()
            try Task.checkCancellation()
            guard bytes.count == size, bytes.starts(with: [0x50, 0x4b, 0x03, 0x04]),
                digest == "sha256:" + SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
            else { throw Failure.invalidAsset }
            do {
                return try save(bytes, to: directory)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Failure.cannotSave
            }
        }

        private func save(_ bytes: Data, to directory: URL) throws -> URL {
            let manager = FileManager.default
            let folder = try manager.url(
                for: .itemReplacementDirectory, in: .userDomainMask,
                appropriateFor: directory, create: true)
            defer { try? manager.removeItem(at: folder) }
            var staged = folder.appendingPathComponent(Self.filename)
            try bytes.write(to: staged, options: .withoutOverwriting)
            var values = URLResourceValues()
            values.quarantineProperties = [
                kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
                kLSQuarantineDataURLKey as String: url,
                kLSQuarantineOriginURLKey as String: URL(string: "\(Self.repository)/releases/tag/\(tag)")!,
            ]
            try staged.setResourceValues(values)
            staged.removeAllCachedResourceValues()
            guard try staged.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else {
                throw Failure.cannotSave
            }
            try Task.checkCancellation()
            let name = Self.filename.replacingOccurrences(of: "MarkdownViewer-", with: "MarkdownViewer-\(tag)-")
            let destination = directory.appendingPathComponent(name)
            // moveItem refuses an existing entry, including a symlink.
            try manager.moveItem(at: staged, to: destination)
            return destination
        }

        @MainActor
        func present() async {
            let chooser = NSOpenPanel()
            chooser.canChooseDirectories = true
            chooser.canChooseFiles = false
            chooser.canCreateDirectories = true
            chooser.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            chooser.prompt = downloadText("download")
            chooser.message = String(format: downloadText("destination"), tag)
            while !Task.isCancelled, chooser.runModal() == .OK, let folder = chooser.url {
                let progress = DownloadProgress()
                let result = await progress.run(self, folder: folder)
                guard let alert = completionAlert(for: result) else { return }
                // A transfer can finish while the user is in another app or editing a comment.
                while !UpdateController.canShowAlert() {
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch { return }
                }
                guard !Task.isCancelled, alert.runModal() == .alertFirstButtonReturn else { return }
                switch result {
                case .success(let file):
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                    return
                case .failure(Failure.invalidAsset): return
                case .failure: continue  // Let the user confirm the destination again.
                }
            }
        }

        @MainActor
        func completionAlert(for result: Result<URL, Error>, pasteboard: NSPasteboard = .general) -> NSAlert? {
            let alert = NSAlert()
            switch result {
            case .success:
                alert.alertStyle = .informational
                alert.messageText = String(format: downloadText("ready"), tag)
                alert.informativeText = downloadText("install")
                alert.accessoryView = CopyableAlertValue(
                    UpdateController.homebrewUpgrade, command: true, pasteboard: pasteboard)
                alert.addButton(withTitle: downloadText("reveal"))
                alert.addButton(withTitle: downloadText("later")).keyEquivalent = "\u{1b}"
            case .failure(let error):
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
                alert.alertStyle = .warning
                alert.messageText = downloadText("failed")
                switch error {
                case Failure.invalidAsset:
                    alert.informativeText = downloadText("invalid")
                    alert.addButton(withTitle: updateString("ok"))
                    return alert
                case Failure.cannotSave: alert.informativeText = downloadText("saveError")
                default: alert.informativeText = downloadText("networkError")
                }
                alert.addButton(withTitle: localized("retry", table: "RepositoryNavigation"))
                alert.addButton(withTitle: downloadText("cancel")).keyEquivalent = "\u{1b}"
            }
            return alert
        }
    }

    private final class AssetRedirects: NSObject, URLSessionTaskDelegate {
        static func allowed(_ url: URL) -> Bool {
            url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil
                && ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host)
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(request.url.map(Self.allowed) == true ? request : nil)
        }
    }

    private func downloadText(_ key: String) -> String {
        localized(key, table: "ReleaseDownload")
    }

    @MainActor
    final class DownloadProgress: NSObject {
        private var transfer: Task<URL, Error>?
        let alert = NSAlert()

        func run(
            _ asset: ReleaseDownload, folder: URL, transfer receive: (@Sendable () async throws -> Data)? = nil
        ) async -> Result<URL, Error> {
            alert.alertStyle = .informational
            alert.messageText = String(format: downloadText("downloading"), asset.tag)
            let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 260, height: 16))
            bar.setAccessibilityLabel(alert.messageText)
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            alert.accessoryView = bar
            let button = alert.addButton(withTitle: downloadText("cancel"))
            alert.layout()
            alert.window.defaultButtonCell = nil
            button.keyEquivalent = "\u{1b}"
            button.target = self
            button.action = #selector(cancel)
            alert.window.makeKeyAndOrderFront(nil)
            defer {
                bar.stopAnimation(nil)
                transfer = nil
                alert.window.orderOut(nil)
            }
            let task = Task { try await asset.download(to: folder, transfer: receive) }
            transfer = task
            return await withTaskCancellationHandler(operation: { await task.result }, onCancel: { task.cancel() })
        }

        @objc private func cancel() {
            alert.buttons.first?.isEnabled = false
            transfer?.cancel()
        }
    }
#endif
