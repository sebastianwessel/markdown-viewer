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
        var details = [String]()
        if preview.needsFetch { details.append(pullRequestString("fetchPRDetail")) }
        if !preview.isCurrent {
            details.append(
                pullRequestString(
                    preview.localHead == nil
                        ? "switchPRNew" : preview.localHead == pull.head.sha ? "switchPRExisting" : "switchPRAdvance"))
        }
        alert.informativeText = details.joined(separator: " ")
        // Keep the consequences above the exact, selectable destination. Isolate
        // names so punctuation and revision IDs stay with the right branch in RTL.
        var destination = ["\u{2068}\(preview.repository) · @\(preview.login)\u{2069}"]
        if !preview.isCurrent {
            destination.append(
                String(format: pullRequestString("switchPRFrom"), "\u{2068}\(preview.currentBranch)\u{2069}"))
        }
        destination.append(
            String(
                format: pullRequestString("switchPRTo"), "\u{2068}\(pull.head.ref)\u{2069}",
                "\u{2066}\(pull.head.sha.prefix(12))\u{2069}"))
        let context = NSTextField(wrappingLabelWithString: destination.joined(separator: "\n"))
        context.isSelectable = true
        context.preferredMaxLayoutWidth = 340
        context.frame.size = NSSize(width: context.preferredMaxLayoutWidth, height: context.intrinsicContentSize.height)
        alert.accessoryView = context
        let confirm = alert.addButton(withTitle: pullRequestString(preview.isCurrent ? "fetchPR" : "switchPR"))
        let cancel = alert.addButton(withTitle: reviewString("Cancel"))
        alert.layout()
        confirm.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
        return alert
    }
}
