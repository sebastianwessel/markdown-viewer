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
            guard allows(url) else { return nil }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration, delegate: ImageRedirects(), delegateQueue: nil)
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

    /// Apply the same rule to the first URL and every hop. This checks URL
    /// syntax and explicit local destinations, not where a DNS name resolves.
    static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
            var host = url.host?.lowercased()
        else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        // A DNS suffix beginning with a letter excludes IPv4 literals, short
        // forms and hexadecimal components. IPv6 literals contain colons.
        guard labels.count > 1, let suffix = labels.last, suffix.first?.isLetter == true,
            !["localhost", "local", "internal"].contains(suffix),
            host != "home.arpa", !host.hasSuffix(".home.arpa")
        else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count)
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    static func accepts(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse,
            let url = response.url, allows(url),
            (200..<300).contains(response.statusCode),
            response.expectedContentLength <= maximumBytes
        else { return false }
        return true
    }
}

private final class ImageRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(RemoteImageLoader.allows) == true ? request : nil)
    }
}
