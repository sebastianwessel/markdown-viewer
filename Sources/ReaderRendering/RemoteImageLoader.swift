import AppKit

/// Limits remote content while preserving the document when an image cannot be loaded.
enum RemoteImageLoader {
    static let maximumBytes = 10 * 1024 * 1024

    static func load(_ url: URL) async -> NSImage? {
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
            return NSImage(data: data)
        } catch {
            return nil
        }
    }

    static func accepts(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse,
              response.url?.scheme?.lowercased() == "https",
              (200..<300).contains(response.statusCode),
              response.expectedContentLength <= maximumBytes else { return false }
        return true
    }
}

private final class HTTPSRedirectsOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
}
