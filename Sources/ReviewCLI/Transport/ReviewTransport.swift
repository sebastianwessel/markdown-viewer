import Foundation

package enum ReviewFailure: LocalizedError {
    case document, unavailable, cancelled, timeout, tooLarge

    package var errorDescription: String? {
        switch self {
        case .document: "Choose an accessible local Markdown file within the permitted folder."
        case .unavailable: "Markdown Viewer is unavailable. Use the helper in the installed app."
        case .cancelled: "Review cancelled. No feedback returned."
        case .timeout: "Review timed out. No feedback returned."
        case .tooLarge: "Feedback exceeds the 4 MiB transfer limit."
        }
    }
}

package func reviewDocument(_ path: String, root: URL? = nil) throws -> URL {
    guard !path.isEmpty, path.rangeOfCharacter(from: .controlCharacters) == nil else { throw ReviewFailure.document }
    if root != nil {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
        else { throw ReviewFailure.document }
    }
    let input =
        (root?.appendingPathComponent(path, isDirectory: false) ?? URL(fileURLWithPath: path, isDirectory: false))
        .standardizedFileURL
    let url = input.resolvingSymlinksInPath()
    if let root {
        guard url.path == input.path && url.pathComponents.starts(with: root.pathComponents)
        else { throw ReviewFailure.document }
    }
    guard ["md", "markdown", "mdown", "mkd"].contains(url.pathExtension.lowercased()),
        let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey]),
        info.isRegularFile == true, info.volumeIsLocal == true, FileManager.default.isReadableFile(atPath: url.path)
    else { throw ReviewFailure.document }
    return url
}

/// The caller owns an exclusive advisory lock for the entire wait. The app removes the
/// directory entry before writing feedback. Only the two open descriptors remain.
package final class ReviewChannel {
    // The GUI and a shell can inherit different TMPDIR values. Use the same
    // per-user Darwin directory in both processes, independent of the project.
    private static let directory: URL = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard count > 0, count <= buffer.count else { return FileManager.default.temporaryDirectory }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true).resolvingSymlinksInPath()
    }()
    private static let limit = 4 * 1024 * 1024
    private let file: FileHandle
    private var received = Data()
    package let url: URL
    package let documentURL: URL
    private let caller: Bool

    package init(documentURL: URL) throws {
        self.documentURL = documentURL
        caller = true
        url = Self.directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mdreview")
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ReviewFailure.unavailable }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: Data(documentURL.path.utf8))
    }

    package static func handles(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension == "mdreview"
    }

    package init?(accepting url: URL) {
        guard Self.handles(url), UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
            url.deletingLastPathComponent().resolvingSymlinksInPath().path == Self.directory.path
        else { return nil }
        let fd = Darwin.open(url.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
            info.st_mode == S_IFREG | 0o600, info.st_size > 0, info.st_size <= PATH_MAX,
            flock(fd, LOCK_EX | LOCK_NB) < 0, errno == EWOULDBLOCK,
            let data = try? file.read(upToCount: Int(PATH_MAX)), let path = String(data: data, encoding: .utf8),
            let document = try? reviewDocument(path), document.path == path, unlink(url.path) == 0
        else { return nil }
        self.url = url
        documentURL = document
        caller = false
    }

    deinit {
        if caller { unlink(url.path) }
    }

    package var isWaiting: Bool {
        !caller && flock(file.fileDescriptor, LOCK_EX | LOCK_NB) < 0 && errno == EWOULDBLOCK
    }

    package func reply(_ feedback: String?) throws {
        guard isWaiting else { throw ReviewFailure.cancelled }
        var body = try JSONEncoder().encode(feedback)
        guard body.count <= Self.limit else { throw ReviewFailure.tooLarge }
        body.append(10)
        try file.write(contentsOf: body)
        try file.close()
    }

    package func receive() throws -> String? {
        guard let data = try file.read(upToCount: Self.limit + 2), !data.isEmpty else { return nil }
        received.append(data)
        guard received.count <= Self.limit + 1 else { throw ReviewFailure.tooLarge }
        guard received.last == 10 else { return nil }
        guard let result = try JSONDecoder().decode(String?.self, from: received) else { throw ReviewFailure.cancelled }
        return result
    }
}
