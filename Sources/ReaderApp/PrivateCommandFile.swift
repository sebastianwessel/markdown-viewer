#if !APP_STORE
    import Darwin
    import Foundation

    /// Keep private prompts and review payloads out of argv and out of named
    /// files. A descriptor also avoids deadlocking when a CLI exits before
    /// reading stdin or produces a large reply while input is pending.
    enum PrivateCommandFile {
        static func make(in folder: URL = FileManager.default.temporaryDirectory, contents: Data? = nil)
            throws -> FileHandle
        {
            let path = folder.appendingPathComponent(UUID().uuidString).path
            let fd = Darwin.open(path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard unlink(path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            if let contents {
                try handle.write(contentsOf: contents)
                try handle.seek(toOffset: 0)
            }
            return handle
        }
    }
#endif
