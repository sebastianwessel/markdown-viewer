import CoreServices
import Foundation
import ReaderRendering

typealias ProjectFolderIdentity = ReaderDirectoryIdentity

// Events are hints. Reconcile the bounded inventory even when the OS coalesces
// events. Never open a path supplied by a watcher.
final class ProjectEvents {
    private final class Callback {
        let run: @MainActor @Sendable () -> Void
        init(_ run: @escaping @MainActor @Sendable () -> Void) { self.run = run }
    }
    private let stream: FSEventStreamRef

    convenience init?(_ root: URL, changed: @escaping @MainActor @Sendable () -> Void) {
        self.init(folders: [root], changed: changed)
    }

    init?(folders: Set<URL>, changed: @escaping @MainActor @Sendable () -> Void) {
        guard !folders.isEmpty else { return nil }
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
                }, &context, folders.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6,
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
