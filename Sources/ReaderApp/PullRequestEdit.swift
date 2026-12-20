import AppKit
import SwiftUI

/// A comment can point at a pinned revision even when it has no safe local edit.
struct PullRequestEdit {
    let file: WorkspaceFile
    var url: URL { file.url }
    let source: String
    let selection: NSRange
    let draft: MarkdownDraft
    let comment: PullRequestComment
    let thread: URL
}

extension GitHubReviewClient {
    func localEdit(for item: PullRequestComment, in list: PullRequestComments, against base: GitComparisonBranch)
        async throws -> PullRequestEdit
    {
        let pull = list.pull
        guard list.isCheckedOut, let anchor = item.anchor(in: list), !anchor.previous,
            let thread = item.destination(for: list.target), base.pinnedCommit == pull.base.sha
        else { throw PullRequestWorkspaceError.localMismatch }
        let url = root.appendingPathComponent(anchor.path, isDirectory: false)
        let source = GitComparisonBranch(
            ref: "refs/pull/\(pull.number)/head", name: pull.head.ref, isRemote: true, pinnedCommit: pull.head.sha)
        let snapshot = try await GitInspection().snapshot(
            for: url, baseline: .pair(source: source, target: base),
            context: GitComparisonOptions(root: root, source: nil, branches: []))
        try Task.checkCancellation()
        let checkout = try checkout()
        guard checkout.repository == list.target.repository, checkout.head == pull.head.sha,
            let (raw, range) = snapshot.verifiedCommentLine(
                path: anchor.path, line: anchor.line, previous: false, head: pull.head.sha),
            let file = try? WorkspaceFile(url, in: root), let draft = try? MarkdownDraft(contentsOf: url)
        else { throw PullRequestWorkspaceError.localMismatch }
        let start = range.location == 0 && raw.hasPrefix("\u{feff}") ? 1 : range.location
        guard start < range.upperBound, let selection = draft.selection(NSRange(start..<range.upperBound), in: raw)
        else { throw PullRequestWorkspaceError.localMismatch }
        return PullRequestEdit(
            file: file, source: raw, selection: selection, draft: draft, comment: item, thread: thread)
    }
}

extension WritingSessions {
    /// Leave the review tab pinned. Reuse an existing clean writer, never replace an active draft.
    func address(_ edit: PullRequestEdit, from origin: ReaderWindow, opening: () -> ReaderWindow?) {
        guard let host = origin.window, host.attachedSheet == nil, origin.canLeaveDocument() else { return }
        func explain(_ key: String) {
            guard host.isVisible else { return }
            let alert = NSAlert()
            alert.messageText = pullRequestString("editLocal")
            alert.informativeText = pullRequestString(key)
            alert.beginSheetModal(for: host)
        }
        guard !isReserved(edit.url) else { return explain("draftBusy") }
        guard edit.file.version == WorkspaceFile.Version(edit.url) else { return explain("localMismatch") }
        let writer: WritingWindow
        if let current = existing(for: edit.url) {
            guard current.canPerformCommands, !current.hasChanges, current.draft.fileURL == edit.url,
                current.draft.sourceSelection(edit.selection, in: edit.source) != nil
            else { return explain("draftBusy") }
            writer = current
            writer.activate()
        } else {
            guard let tab = opening() else { return }
            guard tab.canBeginEditing(edit.url), let raw = tab.reader.rawMarkdown,
                raw.utf8.elementsEqual(edit.source.utf8)
            else {
                tab.close()
                return explain("localMismatch")
            }
            writer = show(edit.draft, selection: edit.selection, owner: tab)
        }
        let bar = NSTitlebarAccessoryViewController()
        let content = NSHostingView(
            rootView: PullRequestCommentBar(comment: edit.comment, thread: edit.thread) { [weak writer] in
                writer?.reviewComment = nil
                writer?.host?.makeFirstResponder(writer?.editor)
            })
        content.sizingOptions = []
        content.frame = NSRect(x: 0, y: 0, width: writer.host?.frame.width ?? host.frame.width, height: 32)
        bar.view = content
        writer.reviewComment = bar
        writer.host?.makeFirstResponder(writer.editor)
        writer.editor.setSelectedRange(edit.selection)
        writer.editor.scrollRangeToVisible(edit.selection)
    }
}

private struct PullRequestCommentBar: View {
    let comment: PullRequestComment
    let thread: URL
    let dismiss: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            FullCommentButton(comment: comment) {
                HStack {
                    Image(systemName: "bubble.left")
                    Text(verbatim: "@" + (comment.user?.login ?? "GitHub")).bold()
                    Text(verbatim: comment.body)
                }.lineLimit(1)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            Link(pullRequestString("replyOnline"), destination: thread).fixedSize()
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel(pullRequestString("hideComment"))
                .help(pullRequestString("hideComment"))
        }.font(.callout).padding(.horizontal, 16)
    }
}
