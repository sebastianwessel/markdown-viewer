#if !APP_STORE
    import CryptoKit
    import Darwin
    import Foundation
    import ReaderRendering

    enum MergeDeliveryStatus: String, Sendable {
        case checking, delivered, targetAdvanced, reviewChanges, retryAvailable, previewRequired
    }

    struct MergeReceipt: Sendable {
        struct Record: Codable, Equatable, Sendable {
            let pin: MergePin
            let commit: String
            let tree: String
            let summary: String
            var attempt = UUID()
            var observed = false
            // A successful push can precede both public reads. Only a
            // previously observed GitHub tip can establish a later rewind.
            // Older receipts without this distinction remain conservative.
            var observedOnGitHub: Bool?
        }

        var record: Record
        var status: MergeDeliveryStatus = .checking
        var awaitingPropagation = false
        // Never persist account verification across attempts or relaunch.
        var verifiedStatus = false
        var canForget: Bool { status != .checking || (verifiedStatus && !awaitingPropagation) }

        var pin: MergePin { record.pin }
        var commit: String { record.commit }
        var summary: String { record.summary }
        var branch: String { pin.branch }
        var login: String { pin.login }
    }

    /// The small receipt remains readable even when its private object pack
    /// is missing or damaged. Never reconstruct a new commit from the message.
    struct MergeDeliveryStore: Sendable {
        private static let packLimit = 32 * 1024 * 1024
        private let directory: URL
        private let repository: String
        private let number: Int
        private var recordURL: URL { directory.appendingPathComponent("receipt.json") }
        var packURL: URL { directory.appendingPathComponent("candidate.pack") }

        init(root: URL, repository: String, number: Int, storage: URL) {
            self.repository = repository
            self.number = number
            let scope = [root.standardizedFileURL.path, "github.com", repository.lowercased(), String(number)]
                .joined(separator: "\0")
            let key = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
            directory = storage.appending(path: "MergeUpdates/" + key, directoryHint: .isDirectory)
        }

        /// A simultaneous update, retry or discard in another window must fail
        /// immediately. A process exit releases the lock for status recovery.
        func lock() throws -> Int32 {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let fd = open(
                try ReaderFileData.physicalPath(directory), O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw GitHubReviewError.checkpoint }
            guard fchmod(fd, 0o700) == 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                throw GitHubReviewError.pending
            }
            return fd
        }

        func pending() throws -> MergeReceipt? {
            let bytes: Data
            do {
                bytes = try ReaderFileData.read(recordURL, maximumBytes: 64 * 1024, requireSingleLink: true)
            } catch CocoaError.fileReadNoSuchFile { return nil }
            let record = try JSONDecoder().decode(MergeReceipt.Record.self, from: bytes)
            let pin = record.pin
            guard pin.host == "github.com", pin.repository.lowercased() == repository.lowercased(),
                pin.number == number,
                GitHubReviewClient.repository("https://github.com/" + pin.repository + ".git") == pin.repository,
                pin.account > 0, pin.headRepositoryID == pin.repositoryID, !pin.repositoryID.isEmpty,
                record.observedOnGitHub != true || record.observed,
                [pin.head, pin.target, record.commit, record.tree].allSatisfy(GitInspection.isCommitID),
                Set([pin.head, pin.target, record.commit]).count == 3,
                PullUpdatePreview.isValidSummary(record.summary)
            else { throw GitHubReviewError.checkpoint }
            return MergeReceipt(record: record)
        }

        func requireCurrent(_ receipt: MergeReceipt) throws {
            guard let current = try pending(), current.record == receipt.record,
                current.pin.sameDestination(as: receipt.pin),
                current.summary.utf8.elementsEqual(receipt.summary.utf8)
            else { throw GitHubReviewError.stale }
        }

        func save(_ receipt: MergeReceipt) throws {
            try JSONEncoder().encode(receipt.record).write(to: recordURL, options: .atomic)
        }

        /// Keep only new reachable objects, excluding the entire history of
        /// both verified parents and all intermediate conflicted trees.
        func prepare(_ receipt: MergeReceipt, in scratch: URL) throws {
            let revisions = "\(receipt.commit)\n^\(receipt.pin.head)\n^\(receipt.pin.target)\n"
            let data = try GitInspection(timeout: .seconds(15), outputLimit: Self.packLimit).run(
                ["pack-objects", "--stdout", "--revs"], in: scratch, input: Data(revisions.utf8))
            guard data.starts(with: "PACK".utf8) else { throw GitHubReviewError.checkpoint }
            // Index the private data first. A crash between these writes
            // leaves a recoverable status record, never an orphaned pack.
            try save(receipt)
            do { try data.write(to: packURL, options: .atomic) } catch {
                try? clear()
                throw error
            }
        }

        func objects() throws -> Data {
            try ReaderFileData.read(packURL, maximumBytes: Self.packLimit, requireSingleLink: true)
        }

        func clear() throws {
            let manager = FileManager.default
            if manager.fileExists(atPath: packURL.path) { try manager.removeItem(at: packURL) }
            try manager.removeItem(at: recordURL)
        }
    }
#endif
