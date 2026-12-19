import AppKit

/// Limits remote content while preserving the document when an image cannot be loaded.
enum RemoteImageLoader {
    static let maximumBytes = 10 * 1024 * 1024

    typealias Request = (url: URL, attachment: MediaAttachment, range: NSRange)

    /// Fetch each URL once per document, including failures. Repeated images
    /// can have different alt text, so never share their mutable NSImage labels.
    @MainActor
    static func fill(
        _ requests: [Request], fetch: (URL) async -> NSImage? = load, didInstall: (NSRange) -> Void
    ) async {
        var groups = Dictionary(grouping: requests, by: \.url)
        for request in requests {
            guard !Task.isCancelled else { return }
            guard let group = groups.removeValue(forKey: request.url), let image = await fetch(request.url) else {
                continue
            }
            for (index, item) in group.enumerated() {
                guard !Task.isCancelled else { return }
                guard let instance = index == 0 ? image : image.copy() as? NSImage else { continue }
                item.attachment.install(instance)
                didInstall(item.range)
            }
        }
    }

    static func load(_ url: URL) async -> NSImage? {
        #if APP_STORE
            // Keep the accessible alternative text in both the sandboxed reader
            // and its Quick Look extension without creating a network session.
            return nil
        #else
            guard url.scheme?.lowercased() == "https" else { return nil }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            let session = URLSession(configuration: configuration, delegate: HTTPSRedirectsOnly(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            do {
                let (bytes, response) = try await session.bytes(from: url)
                guard accepts(response) else { return nil }
                var data = Data()
                if response.expectedContentLength > 0 {
                    data.reserveCapacity(Int(response.expectedContentLength))
                }
                for try await byte in bytes {
                    guard !Task.isCancelled, data.count < maximumBytes else { return nil }
                    data.append(byte)
                }
                return ReaderImage.decode(data)
            } catch {
                return nil
            }
        #endif
    }

    static func accepts(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse,
            response.url?.scheme?.lowercased() == "https",
            (200..<300).contains(response.statusCode),
            response.expectedContentLength <= maximumBytes
        else { return false }
        return true
    }
}

private final class HTTPSRedirectsOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
}
