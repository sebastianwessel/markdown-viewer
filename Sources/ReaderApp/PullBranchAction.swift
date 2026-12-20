import AppKit

extension GitHubReviewClient {
    func isOnBranch(of pull: Pull) -> Bool {
        guard (try? git(["rev-parse", "--verify", "HEAD^{commit}"])) == pull.head.sha,
            let branch = try? git(["symbolic-ref", "-q", "--no-recurse", "HEAD"])
        else { return false }
        return branch.utf8.elementsEqual(("refs/heads/" + pull.head.ref).utf8)
    }
}

/// A comparison is always read-only. Only a separate, confirmed action can switch
/// the checkout. The reservation spans the final checks, fetch and branch switch.
@MainActor
struct PullBranchAction {
    let client: GitHubReviewClient
    let writers: WritingSessions

    func run(
        target: PullRequestTarget, expected: GitHubReviewClient.Pull?, panel: NSWindow,
        willSwitch: (GitHubReviewClient.Pull) -> Void
    ) async throws -> GitHubReviewClient.Pull? {
        let pull: GitHubReviewClient.Pull
        if let expected {
            guard expected.number == target.number else { throw GitHubReviewError.stale }
            pull = expected
        } else {
            guard try await client.origin() == target.repository else { throw GitHubReviewError.stale }
            pull = try await client.pullRequest(target)
        }
        guard pull.supportsCheckout(in: target.repository) else { throw PullCheckoutError.checkoutUnsupported }
        let preview = try await client.prepareCheckout(pull)
        try Task.checkCancellation()
        if preview.isCurrent && !preview.needsFetch { return pull }
        if !preview.isCurrent { try writers.validateBranchSwitch(in: preview.root) }
        guard panel.sheetParent != nil, panel.attachedSheet == nil else { return nil }
        let alert = Self.confirmation(preview)
        let answer = await alert.beginSheetModal(for: panel)
        try Task.checkCancellation()
        guard answer == .alertFirstButtonReturn, panel.sheetParent != nil else { return nil }
        willSwitch(pull)
        if preview.isCurrent {
            try await client.checkOut(preview)
        } else {
            try await writers.switchBranch(in: preview.root) {
                try await client.checkOut(preview)
            }
        }
        return pull
    }

    static func confirmation(_ preview: PullCheckout) -> NSAlert {
        let alert = NSAlert()
        let pull = preview.pull
        let title = preview.isCurrent ? "fetchPRTitle" : "switchPRTitle"
        alert.messageText = String(format: pullRequestString(title), pull.number)
        var details = ["\(preview.repository)  ·  @\(preview.login)"]
        if !preview.isCurrent {
            details.append(String(format: pullRequestString("switchPRFrom"), preview.currentBranch))
        }
        details.append(String(format: pullRequestString("switchPRTo"), pull.head.ref, String(pull.head.sha.prefix(12))))
        details.append("")
        if preview.needsFetch { details.append(pullRequestString("fetchPRDetail")) }
        if !preview.isCurrent {
            details.append(
                pullRequestString(
                    preview.localHead == nil
                        ? "switchPRNew" : preview.localHead == pull.head.sha ? "switchPRExisting" : "switchPRAdvance"))
        }
        alert.informativeText = details.joined(separator: "\n")
        alert.addButton(withTitle: pullRequestString(preview.isCurrent ? "fetchPR" : "switchPR"))
        alert.addButton(withTitle: reviewString("Cancel")).keyEquivalent = "\u{1b}"
        return alert
    }
}
