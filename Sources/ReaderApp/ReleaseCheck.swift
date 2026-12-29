#if !APP_STORE
    import Foundation

    /// Only version metadata is needed. The installed version never leaves the Mac.
    enum ReleaseCheck {
        enum Result: Sendable {
            case unpublished
            case current
            case available(version: String, download: ReleaseDownload?)
        }

        private struct Release: Decodable {
            let tagName: String
            let draft: Bool
            let prerelease: Bool
            let assets: [Asset]

            struct Asset: Decodable {
                let name: String
                let size: Int64
                let digest: String?
                let browserDownloadUrl: String
            }
        }

        private static let endpoint = URL(
            string: "https://api.github.com/repos/sebastianwessel/markdown-viewer/releases/latest")!
        private static let maximumLength = 1_048_576

        static func latest(installed: String) async throws -> Result {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 10
            configuration.timeoutIntervalForResource = 20
            let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }

            var request = URLRequest(url: endpoint)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("MarkdownViewer", forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == endpoint,
                http.expectedContentLength <= maximumLength
            else { throw URLError(.badServerResponse) }
            var body = Data()
            if http.statusCode == 200 {
                for try await byte in bytes {
                    guard body.count < maximumLength else { throw URLError(.dataLengthExceedsMaximum) }
                    body.append(byte)
                }
            }
            return try evaluate(body, status: http.statusCode, installed: installed)
        }

        static func evaluate(_ body: Data, status: Int, installed: String) throws -> Result {
            if status == 404 { return .unpublished }
            guard status == 200 else { throw URLError(.badServerResponse) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let release = try decoder.decode(Release.self, from: body)
            let tag = release.tagName
            guard !release.draft, !release.prerelease, tag.first == "v" else { throw URLError(.cannotParseResponse) }
            let version = String(tag.dropFirst())
            let old = try components(installed)
            let new = try components(version)
            guard old.lexicographicallyPrecedes(new) else { return .current }
            let asset = release.assets.first { $0.name == ReleaseDownload.filename }
            let download = asset.flatMap { item -> ReleaseDownload? in
                guard let url = URL(string: item.browserDownloadUrl), let digest = item.digest else { return nil }
                return ReleaseDownload(tag: tag, url: url, size: item.size, digest: digest)
            }
            return .available(version: version, download: download)
        }

        private static func components(_ version: String) throws -> [Int] {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw URLError(.cannotParseResponse) }
            return try parts.map { part in
                guard part.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(part), String(value) == part
                else {
                    throw URLError(.cannotParseResponse)
                }
                return value
            }
        }

        private final class NoRedirect: NSObject, URLSessionTaskDelegate {
            func urlSession(
                _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
            ) {
                completionHandler(nil)
            }
        }
    }
#endif
