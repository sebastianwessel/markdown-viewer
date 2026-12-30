import Darwin
import Foundation

/// A replacement at the same path needs a new user grant.
package struct ReaderDirectoryIdentity: Codable, Hashable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    package init?(_ url: URL) {
        self.init(url, access: O_RDONLY)
    }

    /// An individual file grant permits traversal without revealing its siblings.
    static func forDocumentParent(_ url: URL) -> Self? {
        Self(url, access: O_SEARCH)
    }

    private init?(_ url: URL, access: Int32) {
        guard let path = try? ReaderFileData.physicalPath(url) else { return nil }
        let fd = open(path, access | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

/// Read the same regular file we inspected. Callers resolve user-selected
/// aliases first, then apply their own containment and symlink policies.
package enum ReaderFileData {
    package static let markdownLimit = 32 * 1024 * 1024

    package static func text(_ file: URL) throws -> String {
        let data = try read(file, maximumBytes: markdownLimit)
        guard let source = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSURLErrorKey: file])
        }
        return source
    }

    package static func physicalPath(_ file: URL) throws -> String {
        guard file.isFileURL, !file.path.utf8.contains(0) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        // Foundation shortens /private/var and /private/tmp even after
        // resolvingSymlinksInPath(). Expand those system aliases without
        // resolving any path component supplied by the document a second time.
        let path = file.path
        let systemAlias = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") || path.hasPrefix("/etc/")
        return systemAlias ? "/private" + path : path
    }

    /// Recheck a saved source before using its offsets. A changed, inaccessible,
    /// linked or cancelled read invalidates the snapshot. Callers verify scope separately.
    package static func matchesSingleLink(_ file: URL, bytes: Data) -> Bool {
        (try? read(file, maximumBytes: bytes.count, requireSingleLink: true)) == bytes
    }

    package static func read(_ file: URL, maximumBytes: Int, requireSingleLink: Bool = false) throws -> Data {
        try Task.checkCancellation()
        let fd = open(try physicalPath(file), O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else {
            let code = errno
            let underlying = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            let reason: CocoaError.Code
            switch code {
            case ENOENT: reason = .fileReadNoSuchFile
            case EACCES, EPERM: reason = .fileReadNoPermission
            default: reason = .fileReadUnknown
            }
            throw CocoaError(reason, userInfo: [NSURLErrorKey: file, NSUnderlyingErrorKey: underlying])
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        return try read(handle, file: file, maximumBytes: maximumBytes, requireSingleLink: requireSingleLink)
    }

    /// Also used with descriptors opened relative to a trusted directory.
    package static func read(
        _ handle: FileHandle, file: URL, maximumBytes: Int, requireSingleLink: Bool = false
    ) throws -> Data {
        var metadata = stat()
        guard fstat(handle.fileDescriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSURLErrorKey: file])
        }
        guard !requireSingleLink || metadata.st_nlink == 1 else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: file])
        }
        guard metadata.st_size >= 0, metadata.st_size <= maximumBytes else {
            throw CocoaError(.fileReadTooLarge, userInfo: [NSURLErrorKey: file])
        }

        // A file can grow after fstat. Never read past the original size plus
        // one byte, and reject partial snapshots rather than showing a prefix.
        let size = Int(metadata.st_size)
        var data = Data()
        data.reserveCapacity(size)
        while data.count <= size {
            try Task.checkCancellation()
            let count = min(256 * 1024, size - data.count + 1)
            guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count == size else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: file])
        }
        return data
    }
}
