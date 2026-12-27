#if !APP_STORE
    import CryptoKit
    import Foundation
    import ReaderRendering
    import SwiftUI

    func mergeText(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: localized(key, table: "MergeReview"), arguments: arguments)
    }

    /// The report and the current comparison share one pinned session. No
    /// working-file editor, index, reply or review checkpoint stores a choice.
    @MainActor
    final class MergeReview: ObservableObject {
        enum Route: Hashable {
            case overview
            case decide(String)
            case result, handoff
        }
        enum Activity: String {
            case checking, preparing, sending, confirming
        }
        let pull: GitHubReviewClient.Pull
        let root: URL
        private let scope: ReviewSources.Scope
        private let rootID: ProjectFolderIdentity?
        private var pendingSelection: String?
        /// A correction replaces a whole resolved file. It is valid only for
        /// the exact simulated Git tree and the same conflict choices.
        private struct ReviewInput {
            let tree: String
            let choices: [String: String]
            let drafts: [String: String]
            let summary: String
            let corrections: [String: Data]
        }
        private var suspendedInput: (pin: MergePin, input: ReviewInput)?
        // Decisions made before GitHub confirmed the account.
        private var unverifiedInput: ReviewInput?
        private let delivery: MergeDelivery
        private let defaults: UserDefaults
        private var work: Task<Void, Never>?
        private var generation = UUID()
        private var persistedKey: String?
        private var explicitCheck = false
        var valid: () -> Bool = { true }
        var reopen: (() -> Void)?
        var inspect: ((EvidencePages) -> Void)?

        @Published private(set) var activity: Activity?
        @Published private(set) var route = Route.overview
        @Published private(set) var plan: MergePlan?
        @Published private(set) var readiness: MergeReadiness?
        @Published private(set) var receipt: MergeReceipt?
        @Published private(set) var failure: String?
        @Published private(set) var stale = false
        @Published private(set) var choices: [String: String] = [:]
        @Published private(set) var check: MergeReviewCheck?
        @Published private(set) var candidate: MergeCandidate?
        @Published private(set) var corrections: [String: Data] = [:]
        @Published var summary: String
        @Published var exception = ""
        private(set) var impact: [String: MergeConsequence] = [:]
        private(set) var drafts: [String: String] = [:]

        init(
            pull: GitHubReviewClient.Pull, root: URL, grant: URL?, defaults: UserDefaults = .standard,
            delivery: MergeDelivery? = nil
        ) {
            self.pull = pull
            self.root = root
            self.scope = ReviewSources.Scope(root: root, grant: grant)
            self.rootID = ProjectFolderIdentity(root)
            self.delivery = delivery ?? MergeDelivery(root: root, client: GitHubReviewClient(root: root))
            self.defaults = defaults
            summary = mergeText("summary", pull.number)
        }

        func matchesScope(root: URL, grant: URL?) -> Bool {
            self.root == root && scope.grant == grant && rootID != nil
                && rootID == ProjectFolderIdentity(root) && (grant == nil || scope.folder != nil)
        }

        var needsScope: Bool { !explicitCheck && scope.folder != root }
        var canDecide: Bool {
            valid() && !needsScope && !stale && receipt == nil && activity == nil && plan?.conflicts.isEmpty == false
        }
        /// The local comparison is ready, but GitHub has not confirmed who may update it.
        var needsStatus: Bool {
            plan != nil && readiness == nil && receipt == nil && activity == nil && !stale && !needsScope
        }
        var publishing: Bool { activity == .sending || activity == .confirming }
        var outstanding: [MergeConflict] { plan?.conflicts.filter { choices[$0.id] == nil } ?? [] }
        var requiresExplanation: Bool { check?.findings.isEmpty == false }
        var commitMessage: String { summary + (requiresExplanation ? " — " + exception : "") }
        var canSend: Bool {
            canDecide && route == .result && plan?.disposition == .conflicted
                && candidate?.remaining.isEmpty == false && readiness?.allowed == true
                && outstanding.isEmpty && PullUpdatePreview.isValidSummary(commitMessage)
                && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (!requiresExplanation || !exception.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        func start(explicit: Bool = false) {
            guard activity == nil, !stale, valid() else { return }
            if explicit { explicitCheck = true }
            guard !needsScope else { return }
            // A refresh is an account boundary. Never show the previous
            // plan as clean while its integrity check has been cleared.
            if let plan {
                let input = ReviewInput(
                    tree: plan.records.tree, choices: choices, drafts: drafts, summary: summary,
                    corrections: corrections)
                if let readiness {
                    suspendedInput = (readiness.pin, input)
                } else {
                    unverifiedInput = input
                }
            }
            clearReview()
            launch(.checking) { review in
                if let pending = try review.delivery.pending(pull: review.pull) {
                    let verified = try await review.delivery.recheck(pending)
                    try Task.checkCancellation()
                    guard review.valid(), !review.needsScope else { throw GitHubReviewError.stale }
                    review.receive(verified)
                    return
                }
                async let remote = review.delivery.check(pull: review.pull)
                let root = review.root
                let head = review.pull.head.sha
                let target = review.pull.base.sha
                let (plan, impact, check) = try await Self.background {
                    let plan = try MergeEngine(root: root).inspect(head: head, target: target)
                    var impact = [String: MergeConsequence]()
                    for conflict in plan.conflicts {
                        impact[conflict.id] = try MergeConsequence(conflict, in: plan)
                    }
                    let check =
                        plan.disposition == .clean
                        ? try MergeReviewCheck(root: root, plan: plan, pages: plan.combined) : nil
                    return (plan, impact, check)
                }
                try Task.checkCancellation()
                guard review.valid(), !review.needsScope else { throw GitHubReviewError.stale }
                // Local comparison remains useful if GitHub is offline. No
                // account-bound state is restored until the status read succeeds.
                review.plan = plan
                review.impact = impact
                review.check = check
                review.restoreUnverified()
                let ready = try await remote
                try Task.checkCancellation()
                guard review.valid(), !review.needsScope, ready.pin.matches(review.pull),
                    ready.restriction != .stale
                else { throw GitHubReviewError.stale }
                review.bind(ready)
            }
        }

        private func restoreUnverified() {
            guard let input = unverifiedInput, let plan else { return }
            let ids = Set(plan.conflicts.map(\.id))
            choices = input.choices.filter { ids.contains($0.key) }
            drafts = input.drafts.filter { ids.contains($0.key) }
            summary = input.summary
            restoreCorrections(input)
        }

        private func restoreCorrections(_ input: ReviewInput?) {
            corrections = [:]
            guard let input, !input.corrections.isEmpty else { return }
            guard input.tree == plan?.records.tree, input.choices.count == choices.count,
                input.choices.allSatisfy({ choices[$0.key]?.utf8.elementsEqual($0.value.utf8) == true })
            else {
                failure = mergeText("previewRequired")
                return
            }
            // Only restore the inputs. begin() rebuilds the preview and runs
            // the integrity check before publication can become available.
            corrections = input.corrections
        }

        private func clearReview() {
            route = .overview
            receipt = nil
            candidate = nil
            plan = nil
            check = nil
            impact = [:]
            readiness = nil
            persistedKey = nil
            choices = [:]
            drafts = [:]
            pendingSelection = nil
            summary = mergeText("summary", pull.number)
            corrections = [:]
            exception = ""
        }

        func checkAccount(_ login: String?) {
            guard let previous = readiness?.login ?? receipt?.login,
                previous != login, !publishing
            else { return }
            cancel()
            clearReview()
            suspendedInput = nil
            unverifiedInput = nil
            failure = GitHubReviewError.signIn.message
        }

        /// Restart recovery only for the same account, destination and pair
        /// of revisions. A moved tip always requires a fresh review.
        func bind(_ ready: MergeReadiness) {
            guard ready.pin.matches(pull) else { return }
            readiness = ready
            let identity = [
                root.path, ready.pin.repositoryID, ready.pin.requestID, String(ready.pin.account),
                ready.pin.branch, ready.pin.targetBranch, ready.pin.head, ready.pin.target,
            ].joined(separator: "\0")
            let key =
                "MergeDecisions." + SHA256.hash(data: Data(identity.utf8)).hex
            guard persistedKey != key else { return }
            persistedKey = key
            let ids = Set(plan?.conflicts.map(\.id) ?? [])
            let sameReview =
                suspendedInput.map {
                    $0.pin.sameDestination(as: ready.pin) && $0.pin.head == ready.pin.head
                        && $0.pin.target == ready.pin.target
                } ?? true
            let previous = sameReview ? suspendedInput?.input : nil
            let latest = sameReview ? unverifiedInput : nil
            let standard = mergeText("summary", pull.number)
            choices = (defaults.dictionary(forKey: key) as? [String: String] ?? [:]).filter { ids.contains($0.key) }
            drafts = [:]
            summary = standard
            if let previous {
                drafts = previous.drafts.filter { ids.contains($0.key) }
                summary = previous.summary
            }
            if let latest {
                for (id, wording) in latest.choices where ids.contains(id) {
                    choices[id] = wording
                    drafts[id] = nil
                }
                drafts.merge(latest.drafts.filter { ids.contains($0.key) }) { _, latest in latest }
                if latest.summary != standard { summary = latest.summary }
                if !latest.choices.isEmpty { defaults.set(choices, forKey: key) }
            }
            let replaced = latest.map { !$0.choices.isEmpty || !$0.corrections.isEmpty } ?? false
            restoreCorrections(replaced ? latest : previous)
            suspendedInput = nil
            unverifiedInput = nil
            if let pendingSelection, ids.contains(pendingSelection) {
                route = .decide(pendingSelection)
            }
            pendingSelection = nil
        }

        func show(_ conflict: MergeConflict) {
            if activity == .checking {
                pendingSelection = conflict.id
                return
            }
            guard canDecide, plan?.conflicts.contains(where: { $0.id == conflict.id }) == true else { return }
            failure = nil
            route = .decide(conflict.id)
        }

        func begin() {
            guard activity == nil, receipt == nil, !stale, let plan else { return }
            if let next = outstanding.first {
                show(next)
            } else if plan.disposition == .conflicted {
                preview()
            } else {
                route = .handoff
            }
        }

        func draft(_ text: String?, for id: String) {
            drafts[id] = text
        }

        func choose(_ wording: String, for conflict: MergeConflict) {
            guard canDecide, route == .decide(conflict.id) else { return }
            if choices[conflict.id].map({ !$0.utf8.elementsEqual(wording.utf8) }) != false {
                candidate = nil
                check = nil
                corrections = [:]
                exception = ""
            }
            choices[conflict.id] = wording
            drafts.removeValue(forKey: conflict.id)
            if let persistedKey { defaults.set(choices, forKey: persistedKey) }
            begin()
        }

        func preview(applying option: IntegrityRepair.Option? = nil, reset: Bool = false) {
            guard canDecide, let plan, plan.disposition == .conflicted, outstanding.isEmpty else { return }
            let root = root
            let choices = choices
            let current = candidate
            let previous = reset ? [:] : corrections
            launch(.preparing) { review in
                let (result, fixes, check) = try await Self.background {
                    var fixes = previous
                    if let option, let current {
                        let edits = try MergeReviewCheck.correcting(option, in: current.combined, root: root)
                        fixes.merge(edits) { _, latest in latest }
                    }
                    let result = try MergeEngine(root: root).preview(plan, choices: choices, corrections: fixes)
                    let check = try MergeReviewCheck(root: root, plan: plan, pages: result.combined)
                    return (result, fixes, check)
                }
                try Task.checkCancellation()
                guard review.valid(), !review.needsScope else { throw GitHubReviewError.stale }
                review.candidate = result
                review.corrections = fixes
                review.check = check
                review.exception = ""
                review.route = .result
            }
        }

        func back() {
            guard !publishing else { return }
            cancel()
            route = .overview
        }

        func cancel() {
            guard !publishing else { return }
            if activity == .checking { clearReview() }
            generation = UUID()
            work?.cancel()
            work = nil
            activity = nil
        }

        func publish() {
            guard canSend, !needsScope, let readiness, let candidate else { return }
            let description = commitMessage
            launch(.sending) { review in
                let receipt = try await review.delivery.publish(
                    pull: review.pull, readiness: readiness, candidate: candidate, summary: description)
                review.receive(receipt)
            }
        }

        func confirm(retry: Bool = false) {
            guard let receipt, !retry || receipt.status == .retryAvailable else { return }
            launch(retry ? .sending : .confirming) { review in
                let result =
                    retry ? try await review.delivery.retry(receipt) : try await review.delivery.recheck(receipt)
                review.receive(result)
            }
        }

        func discard() {
            guard valid(), let receipt, activity == nil, receipt.canForget else {
                return
            }
            do {
                try delivery.discard(receipt)
                self.receipt = nil
                start()
            } catch { failure = mergeText("failed") }
        }

        private func receive(_ value: MergeReceipt) {
            receipt = value
            route = .overview
            if value.status == .delivered || value.status == .targetAdvanced {
                if let persistedKey { defaults.removeObject(forKey: persistedKey) }
                choices = [:]
                drafts = [:]
                suspendedInput = nil
                unverifiedInput = nil
                corrections = [:]
                candidate = nil
            }
        }

        private func launch(_ status: Activity, _ operation: @escaping @MainActor (MergeReview) async throws -> Void) {
            guard valid(), activity == nil else { return }
            activity = status
            failure = nil
            let token = UUID()
            generation = token
            work = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                defer {
                    if generation == token {
                        activity = nil
                        work = nil
                    }
                }
                do {
                    try await operation(self)
                } catch {
                    guard !Task.isCancelled, generation == token else { return }
                    if status == .sending, let saved = try? delivery.pending(pull: pull),
                        saved.pin == readiness?.pin
                    {
                        receive(saved)
                    }
                    if case GitHubReviewError.stale = error { stale = true }
                    if case GitHubReviewError.signIn = error {
                        clearReview()
                        suspendedInput = nil
                        unverifiedInput = nil
                    }
                    if let git = error as? ParallelComparison.Failure {
                        if git == .stale { stale = true }
                        failure = parallelString(git.rawValue)
                        return
                    }
                    failure =
                        (error as? GitHubReviewError)?.message ?? (error as? PullUpdateError)?.errorDescription
                        ?? mergeText(status == .preparing ? "badChoice" : "failed")
                }
            }
        }

        private nonisolated static func background<Value: Sendable>(
            _ operation: @Sendable @escaping () throws -> Value
        ) async throws -> Value {
            let task = Task.detached(priority: .userInitiated, operation: operation)
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }
    }
#endif
