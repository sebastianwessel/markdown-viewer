import AppKit

/// Limits remote content while preserving the document when an image cannot be loaded.
enum RemoteImageLoader {
    static let maximumBytes = 10 * 1024 * 1024

    typealias Request = (url: URL, attachment: MediaAttachment, range: NSRange)

    private static let concurrentFetches = 4

    /// Fetch each URL once per document, including failures. Repeated images
    /// can have different alt text, so never share their mutable NSImage labels.
    /// A few downloads run together so one slow host can't hold back the rest.
    @MainActor
    static func fill(
        _ requests: [Request], fetch: (@Sendable (URL) async -> NSImage?)? = nil, didInstall: (NSRange) -> Void
    ) async {
        let session = fetch == nil ? session() : nil
        defer { session?.invalidateAndCancel() }
        let fetch = fetch ?? { url in await load(url, in: session) }
        var groups = Dictionary(grouping: requests, by: \.url)
        var seen = Set<URL>()
        var pending = requests.map(\.url).filter { seen.insert($0).inserted }.makeIterator()
        await withTaskGroup(of: (URL, NSImage?).self) { downloads in
            func start() {
                guard !Task.isCancelled, let url = pending.next() else { return }
                downloads.addTask {
                    let image = await fetch(url)
                    return (url, Task.isCancelled ? nil : image)
                }
            }
            for _ in 0..<concurrentFetches { start() }
            while let (url, image) = await downloads.next() {
                start()
                guard let image, let group = groups.removeValue(forKey: url) else { continue }
                for (index, item) in group.enumerated() {
                    guard !Task.isCancelled else { return }
                    guard let instance = index == 0 ? image : image.copy() as? NSImage else { continue }
                    item.attachment.install(instance)
                    didInstall(item.range)
                }
            }
        }
    }

    /// The App Store edition never creates a network session.
    static func session() -> URLSession? {
        #if APP_STORE
            return nil
        #else
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            return URLSession(configuration: configuration, delegate: ImageRedirects(), delegateQueue: nil)
        #endif
    }

    static func load(_ url: URL, in session: URLSession?) async -> NSImage? {
        #if APP_STORE
            // Keep the accessible alternative text in both the sandboxed reader
            // and its Quick Look extension without creating a network session.
            return nil
        #else
            guard let session, allows(url) else { return nil }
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
