import CoreServices
import Foundation
import ReaderRendering

/// A replacement at the same path needs a new user grant.
struct ProjectFolderIdentity: Codable, Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    init?(_ url: URL) {
        guard let path = try? ReaderFileData.physicalPath(url) else { return nil }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

// Events are hints. Reconcile the bounded inventory even when the OS coalesces
// events. Never open a path supplied by a watcher.
final class ProjectEvents {
    private final class Callback {
        let run: @MainActor @Sendable () -> Void
        init(_ run: @escaping @MainActor @Sendable () -> Void) { self.run = run }
    }
    private let stream: FSEventStreamRef

    init?(_ root: URL, changed: @escaping @MainActor @Sendable () -> Void) {
        let callback = Callback(changed)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(Unmanaged<Callback>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                if let info { Unmanaged<Callback>.fromOpaque(info).release() }
            }, copyDescription: nil)
        let created = withExtendedLifetime(callback) {
            FSEventStreamCreate(
                nil,
                { _, info, _, _, _, _ in
                    guard let info else { return }
                    let action = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue().run
                    Task { @MainActor in action() }
                }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        }
        guard let created else { return nil }
        FSEventStreamSetDispatchQueue(created, .main)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        stream = created
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
