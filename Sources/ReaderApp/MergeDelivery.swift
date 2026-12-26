#if !APP_STORE
    import Foundation
    import ReaderRendering

    struct MergeDelivery: Sendable {
        typealias Sender = @Sendable (URL, MergeReceipt) throws -> Void
        private let root: URL
        private let client: GitHubReviewClient
        private let storage: URL
        private let send: Sender

        init(
            root: URL, client: GitHubReviewClient, storage: URL = ReviewStore.directory,
            send: @escaping Sender = { scratch, receipt in
                try PullUpdateGit.send(
                    root: scratch, repository: receipt.pin.repository, branch: receipt.branch,
                    expected: receipt.pin.head, commit: receipt.commit, cli: GitHubReviewClient.githubCLI()
                ) { process in
                    _ = try GitInspection(timeout: .seconds(90), outputLimit: 256 * 1024).runBounded(process)
                }
            }
        ) {
            self.root = root
            self.client = client
            self.storage = storage
            self.send = send
        }

        func check(pull: GitHubReviewClient.Pull) async throws -> MergeReadiness {
            guard client.root == root, let repository = pull.base.repo?.name else { throw GitHubReviewError.stale }
            return try await client.mergeReadiness(repository: repository, number: pull.number, expected: pull)
        }

        private func store(_ pin: MergePin) -> MergeDeliveryStore {
            MergeDeliveryStore(root: root, repository: pin.repository, number: pin.number, storage: storage)
        }

        func pending(pull: GitHubReviewClient.Pull) throws -> MergeReceipt? {
            guard let repository = pull.base.repo?.name else { throw GitHubReviewError.stale }
            return try MergeDeliveryStore(
                root: root, repository: repository, number: pull.number, storage: storage
            ).pending()
        }

        func discard(_ receipt: MergeReceipt) throws {
            guard receipt.canForget else { throw GitHubReviewError.stale }
            let store = store(receipt.pin)
            let lock = try store.lock()
            defer { close(lock) }
            try store.requireCurrent(receipt)
            try store.clear()
        }

        /// Called only by the confirmation action for the exact combined tree.
        /// This path never switches branches, changes the index or writes a local ref.
        func publish(
            pull: GitHubReviewClient.Pull, readiness: MergeReadiness, candidate: MergeCandidate, summary: String
        ) async throws -> MergeReceipt {
            let pin = readiness.pin
            guard client.root == root, readiness.allowed, pin.matches(pull), pull.supportsCheckout(in: pin.repository),
                candidate.head == pin.head, candidate.target == pin.target, !candidate.remaining.isEmpty
            else { throw GitHubReviewError.stale }
            guard PullUpdatePreview.isValidSummary(summary),
                !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw PullUpdateError.invalidSummary }
            let store = store(pin)
            let lock = try store.lock()
            defer { close(lock) }
            guard try store.pending() == nil else { throw GitHubReviewError.pending }
            let receipt = try await client.publishResolution(
                pin: pin, candidate: candidate, summary: summary, store: store, send: send)
            return await confirm(receipt, store: store)
        }

        /// A restart or failed acknowledgement only opens a status check.
        /// Re-sending is a separate confirmation for this exact stored commit.
        func recheck(_ receipt: MergeReceipt) async throws -> MergeReceipt {
            guard client.root == root else { throw GitHubReviewError.stale }
            let store = store(receipt.pin)
            let lock = try store.lock()
            defer { close(lock) }
            try store.requireCurrent(receipt)
            return try await client.resolutionStatus(receipt, store: store, allowRetry: true)
        }

        func retry(_ receipt: MergeReceipt) async throws -> MergeReceipt {
            guard client.root == root, receipt.status == .retryAvailable else { throw GitHubReviewError.stale }
            let store = store(receipt.pin)
            let lock = try store.lock()
            defer { close(lock) }
            try store.requireCurrent(receipt)
            let current = try await client.resolutionStatus(receipt, store: store, allowRetry: true)
            guard current.status == .retryAvailable else { return current }
            let sent = try await client.repeatResolution(current, store: store, send: send)
            return await confirm(sent, store: store)
        }

        private func confirm(_ receipt: MergeReceipt, store: MergeDeliveryStore) async -> MergeReceipt {
            var result = receipt
            for delay in [0, 350, 900] {
                do {
                    if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                    result = try await client.resolutionStatus(result, store: store, allowRetry: false)
                    guard result.awaitingPropagation else { break }
                } catch { break }
            }
            return result
        }
    }

    extension MergePin {
        /// Used only as the expected identity for a fresh server lookup.
        fileprivate var expected: GitHubReviewClient.Pull {
            let repo = GitHubReviewClient.Pull.Branch.Repository(name: repository)
            return .init(
                number: number, title: "", state: "open", head: .init(ref: branch, sha: head, repo: repo),
                base: .init(ref: targetBranch, sha: target, repo: repo))
        }
    }

    extension GitHubReviewClient {
        fileprivate func publishResolution(
            pin: MergePin, candidate: MergeCandidate, summary: String, store: MergeDeliveryStore,
            send: MergeDelivery.Sender
        ) throws -> MergeReceipt {
            try MergeEngine(root: root).withCommit(candidate, login: pin.login, email: pin.email, summary: summary) {
                scratch, commit in
                let receipt = MergeReceipt(
                    record: .init(pin: pin, commit: commit, tree: candidate.tree, summary: summary))
                try store.prepare(receipt, in: scratch)
                do {
                    return try transmit(receipt, scratch: scratch, store: store, send: send)
                } catch {
                    // transmit only throws before invoking the transport.
                    try? store.clear()
                    throw error
                }
            }
        }

        fileprivate func repeatResolution(
            _ receipt: MergeReceipt, store: MergeDeliveryStore, send: MergeDelivery.Sender
        ) throws -> MergeReceipt {
            try recover(receipt, store: store) { scratch in
                var retry = receipt
                retry.status = .checking
                retry.verifiedStatus = false
                retry.record.attempt = UUID()
                try store.save(retry)
                do {
                    return try transmit(retry, scratch: scratch, store: store, send: send)
                } catch {
                    try store.save(receipt)
                    throw error
                }
            }
        }

        private func recover<T>(_ receipt: MergeReceipt, store: MergeDeliveryStore, _ body: (URL) throws -> T) throws
            -> T
        {
            let pin = receipt.pin
            return try MergeEngine(root: root).withRecoveredCommit(
                store.objects(), commit: receipt.commit, tree: receipt.record.tree, head: pin.head, target: pin.target,
                login: pin.login, email: pin.email, summary: receipt.summary, body)
        }

        /// The GitHub detail and the two live refs may lag independently. Verify
        /// both sides, the active identity and the policy after all local work.
        private func transmit(
            _ receipt: MergeReceipt, scratch: URL, store: MergeDeliveryStore, send: MergeDelivery.Sender
        ) throws -> MergeReceipt {
            let pin = receipt.pin
            let current = try mergeReadiness(repository: pin.repository, number: pin.number, expected: pin.expected)
            guard current.allowed, current.pin.sameDestination(as: pin), current.pin == pin,
                try remoteRevision(repository: pin.repository, branch: pin.branch) == pin.head,
                try remoteRevision(repository: pin.repository, branch: pin.targetBranch) == pin.target,
                try commitAuthor().email == pin.email, try origin().lowercased() == pin.repository.lowercased()
            else { throw GitHubReviewError.stale }
            try checkMergeCheckout()
            try store.requireCurrent(receipt)
            try Task.checkCancellation()
            var result = receipt
            do {
                try send(scratch, receipt)
                result.record.observed = true
                try store.save(result)
            } catch {
                // A failed command, cancellation or lost response can race
                // delivery. Keep its exact objects and perform only reads.
            }
            return result
        }

        fileprivate func resolutionStatus(
            _ receipt: MergeReceipt, store: MergeDeliveryStore, allowRetry: Bool
        ) throws -> MergeReceipt {
            let pin = receipt.pin
            var result = receipt
            result.awaitingPropagation = false
            result.verifiedStatus = false
            func finish(_ status: MergeDeliveryStatus) -> MergeReceipt {
                result.status = status
                return result
            }
            // On reopening, verify the reader before reusing a prior account's
            // private branch names or returning its summary to the report.
            let live = try mergeReadiness(
                repository: pin.repository, number: pin.number, expected: allowRetry ? pin.expected : nil)
            guard live.pin.account == pin.account, live.pin.login == pin.login else { throw GitHubReviewError.signIn }
            guard live.pin.repositoryID == pin.repositoryID, live.pin.requestID == pin.requestID else {
                throw GitHubReviewError.stale
            }
            guard live.pin.sameDestination(as: pin) else { return finish(.reviewChanges) }
            // Only a separate, authenticated recovery check may make an
            // uncertain receipt discardable. A failed send never does.
            result.verifiedStatus = allowRetry
            // The PR, its GraphQL head ref and the REST ref can move at
            // different times. Record evidence before any further network read.
            func observe(_ tip: String?) throws {
                guard result.record.observedOnGitHub != true, tip == receipt.commit else { return }
                result.record.observed = true
                result.record.observedOnGitHub = true
                try store.save(result)
            }
            try observe(live.pin.head)
            try observe(live.sourceTip)
            let source = try? remoteRevision(repository: pin.repository, branch: pin.branch)
            try observe(source)
            let target = try? remoteRevision(repository: pin.repository, branch: pin.targetBranch)
            try Task.checkCancellation()
            guard let source, let target, let sourceTip = live.sourceTip else {
                return finish(.checking)
            }
            let advanced = target != pin.target || live.pin.target != pin.target
            let heads = [source, sourceTip, live.pin.head]
            if heads.allSatisfy({ $0 == receipt.commit }) {
                try store.clear()
                return finish(advanced ? .targetAdvanced : .delivered)
            }
            guard heads.allSatisfy({ $0 == pin.head || $0 == receipt.commit }) else {
                return finish(.reviewChanges)
            }
            // Once any endpoint has shown our commit, never republish even
            // if every endpoint subsequently reports an older revision.
            guard !result.record.observed else {
                if allowRetry, result.record.observedOnGitHub == true, live.restriction != .stale,
                    heads.allSatisfy({ $0 == pin.head })
                {
                    return finish(.reviewChanges)
                }
                result.awaitingPropagation = true
                return finish(.checking)
            }
            guard !advanced else { return finish(.reviewChanges) }
            guard allowRetry else { return finish(.checking) }
            guard live.allowed, live.pin == pin else { return finish(.reviewChanges) }
            do {
                try recover(receipt, store: store) { _ in }
            } catch {
                try Task.checkCancellation()
                return finish(.previewRequired)
            }
            return finish(.retryAvailable)
        }
    }
#endif
