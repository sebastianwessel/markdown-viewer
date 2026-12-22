import Darwin
import Foundation
import ReaderRendering

/// Pin the file the user saw, including across a confirmation sheet or a coordinated write.
struct WorkspaceFile: Sendable {
    enum Failure: String, LocalizedError {
        case invalidName, unavailable, busy, duplicate, retainedNotes, cleanup
        var errorDescription: String? { localized(rawValue, table: "FileActions") }
    }

    struct Version: Equatable, Sendable {
        let modified: Date?
        let size: Int?
        let file: UInt64?
        let volume: UInt64?

        init?(_ url: URL) {
            guard ReaderWindow.isReadableOriginal(url),
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                attributes[.type] as? FileAttributeType == .typeRegular
            else { return nil }
            modified = attributes[.modificationDate] as? Date
            size = attributes[.size] as? Int
            file = attributes[.systemFileNumber] as? UInt64
            volume = attributes[.systemNumber] as? UInt64
        }
    }

    let url: URL
    let version: Version

    init(_ url: URL, in root: URL) throws {
        guard url.isFileURL, root.isFileURL, url.standardizedFileURL.path == url.path,
            url.pathComponents.starts(with: root.pathComponents), url.pathComponents.count > root.pathComponents.count,
            ReaderView.isMarkdownFile(url), let version = Version(url), version.file != nil
        else { throw Failure.unavailable }
        self.url = url
        self.version = version
    }

    func destination(named name: String) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
            name.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Failure.invalidName }
        var target = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
        if target.pathExtension.isEmpty { target.appendPathExtension(url.pathExtension) }
        guard ReaderView.isMarkdownFile(target), target.lastPathComponent.utf8.count <= Int(NAME_MAX) else {
            throw Failure.invalidName
        }
        return target
    }

    /// The destination is always recomputed inside the original directory.
    /// No permanent-delete fallback, including on volumes without a Trash.
    func perform(
        renameTo name: String?,
        trash: (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) throws -> URL? {
        let target = try name.map(destination(named:))
        let parent = url.deletingLastPathComponent()
        func commit() throws {
            guard version == Version(url) else { throw Failure.unavailable }
            guard let target else { return try trash(url) }
            guard target.path != url.path else { return }
            if FileManager.default.fileExists(atPath: target.path), MarkdownDraft.key(target) != MarkdownDraft.key(url)
            {
                throw Failure.duplicate
            }
            let store = ReviewStore(pinnedDocument: url)
            try store.moveDocument(to: target) {
                guard version == Version(url) else { throw Failure.unavailable }
                // Refuse to replace another item even if it appeared after validation.
                let folder = open(try ReaderFileData.physicalPath(parent), O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard folder >= 0 else { throw Failure.unavailable }
                defer { close(folder) }
                let result = renameatx_np(
                    folder, url.lastPathComponent, folder, target.lastPathComponent, UInt32(RENAME_EXCL))
                guard result == 0 else {
                    if errno == EEXIST { throw Failure.duplicate }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        let manager = FileManager.default
        if manager.isUbiquitousItem(at: url) || manager.isUbiquitousItem(at: parent) {
            let coordinator = NSFileCoordinator()
            var error: NSError?
            var result: Result<Void, Error> = .failure(Failure.unavailable)
            if let target {
                coordinator.coordinate(
                    writingItemAt: url, options: .forMoving, writingItemAt: target, options: [], error: &error
                ) { from, to in
                    guard from.path == url.path, to.path == target.path else { return }
                    result = Result {
                        coordinator.item(at: from, willMoveTo: to)
                        do {
                            try commit()
                        } catch ReviewStore.MoveFailure.cleanup {
                            coordinator.item(at: from, didMoveTo: to)
                            throw ReviewStore.MoveFailure.cleanup
                        }
                        coordinator.item(at: from, didMoveTo: to)
                    }
                }
            } else {
                coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &error) { file in
                    guard file.path == url.path else { return }
                    result = Result { try commit() }
                }
            }
            if let error { throw error }
            try result.get()
        } else {
            try commit()
        }
        return target
    }
}
