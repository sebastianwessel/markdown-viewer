import AppKit
import ReaderRendering
import SwiftUI

/// A comment can point at a pinned revision even when it has no safe local edit.
struct PullRequestEdit {
    let file: WorkspaceFile
    let pull: GitHubReviewClient.Pull
    var url: URL { file.url }
    let source: String
    let selection: NSRange
    let draft: MarkdownDraft
    let comment: PullRequestComment
    let thread: URL
}

enum PullRequestSuggestion {
    static func replacement(in body: String) -> String? {
        parts(in: body)?.replacement
    }

    static func parts(in body: String) -> (prose: String, replacement: String)? {
        guard body.utf8.count <= 65_536, body.contains("```suggestion") else { return nil }
        let lines = MarkdownDraft.normalized(body).components(separatedBy: "\n")
        // A replacement may itself contain a fenced Markdown example. Only
        // accept a single unambiguous, unindented outer suggestion.
        func isFence(_ line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
        }
        guard let start = lines.firstIndex(where: isFence) else { return nil }
        let fence = String(lines[start].prefix { $0 == "`" })
        guard fence.count >= 3, lines[start] == fence + "suggestion",
            let end = lines.indices.dropFirst(start + 1).first(where: {
                lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix(fence)
            }), lines[end] == fence,
            !lines.dropFirst(end + 1).contains(where: isFence)
        else { return nil }
        let prose = (lines[..<start] + lines[(end + 1)...]).joined(separator: "\n")
        return (prose, lines[(start + 1)..<end].joined(separator: "\n"))
    }

    static func editRange(_ range: NSRange, in text: String, replacement: String) -> NSRange? {
        let source = text as NSString
        guard range.location >= 0, range.upperBound <= source.length,
            Range(range, in: text) != nil
        else { return nil }
        guard replacement.isEmpty else { return range }
        if range.upperBound < source.length, source.character(at: range.upperBound) == 10 {
            return NSRange(location: range.location, length: range.length + 1)
        }
        if range.location > 0, source.character(at: range.location - 1) == 10 {
            return NSRange(location: range.location - 1, length: range.length + 1)
        }
        return range
    }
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
        guard try origin() == list.target.repository, isOnBranch(of: pull),
            let (raw, range) = snapshot.verifiedCommentLine(
                path: anchor.path, line: anchor.line, startLine: anchor.startLine, previous: false, head: pull.head.sha),
            let file = try? WorkspaceFile(url, in: root), let draft = try? MarkdownDraft(contentsOf: url)
        else { throw PullRequestWorkspaceError.localMismatch }
        let start = range.location == 0 && raw.hasPrefix("\u{feff}") ? 1 : range.location
        guard start < range.upperBound, let selection = draft.selection(NSRange(start..<range.upperBound), in: raw)
        else { throw PullRequestWorkspaceError.localMismatch }
        return PullRequestEdit(
            file: file, pull: pull, source: raw, selection: selection, draft: draft, comment: item, thread: thread)
    }
}

extension WritingSessions {
    /// Leave the review tab pinned. Reuse an existing clean writer, never replace an active draft.
    func address(_ edit: PullRequestEdit, from origin: ReaderWindow, opening: () -> ReaderWindow?) {
        guard let host = origin.window, host.attachedSheet == nil, origin.canLeaveDocument() else { return }
        func explain(_ key: String, draft: WritingWindow? = nil) {
            guard host.isVisible else { return }
            let alert = NSAlert()
            let filename = "\u{2068}\(edit.comment.path)\u{2069}"
            alert.messageText = "\(filename) · \u{2066}#\(edit.pull.number)\u{2069}"
            alert.informativeText = pullRequestString(key)
            let file = edit.url
            let pull = edit.pull
            let recover: () -> Void
            if let draft, draft.draft.fileURL == file {
                alert.addButton(withTitle: flowString("goDraft"))
                recover = { [weak self, weak draft] in
                    guard let draft, draft.draft.fileURL == file, self?.existing(for: file) === draft else { return }
                    draft.activate()
                }
            } else if key == "localMismatch", origin.canOpenGitHub, origin.activePull?.matches(pull) == true {
                alert.addButton(withTitle: pullRequestString("commentsButton"))
                recover = { [weak origin] in
                    guard let origin, origin.activePull?.matches(pull) == true else { return }
                    origin.pullComments()
                }
            } else {
                alert.beginSheetModal(for: host)
                return
            }
            let cancel = alert.addButton(withTitle: reviewString("Cancel"))
            alert.layout()
            cancel.keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: host) { answer in
                if answer == .alertFirstButtonReturn { DispatchQueue.main.async(execute: recover) }
            }
        }
        guard !isReserved(edit.url) else { return explain("draftBusy") }
        guard edit.file.version == WorkspaceFile.Version(edit.url) else { return explain("localMismatch") }
        let writer: WritingWindow
        if let current = existing(for: edit.url) {
            guard current.canPerformCommands, !current.hasChanges, current.draft.fileURL == edit.url,
                current.draft.sourceSelection(edit.selection, in: edit.source) != nil
            else { return explain("draftBusy", draft: current) }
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
            rootView: PullRequestCommentBar(
                comment: edit.comment, thread: edit.thread,
                review: { [weak writer] in writer?.readerOwner?.updatePullRequest() },
                apply: { [weak writer] in
                    guard let writer, let replacement = PullRequestSuggestion.replacement(in: edit.comment.body),
                        writer.canPerformCommands, writer.draft.fileURL == edit.url,
                        !writer.hasChanges, writer.editor.string.utf8.elementsEqual(edit.draft.text.utf8),
                        edit.file.version == WorkspaceFile.Version(edit.url),
                        (try? Data(contentsOf: edit.url)) == Data(edit.source.utf8),
                        let range = PullRequestSuggestion.editRange(
                            edit.selection, in: writer.editor.string, replacement: replacement)
                    else { return false }
                    return writer.editor.insertLiteral(replacement, replacing: range)
                }
            ) { [weak writer] in
                writer?.reviewComment = nil
                writer?.host?.makeFirstResponder(writer?.editor)
            })
        content.sizingOptions = []
        content.frame = NSRect(x: 0, y: 0, width: writer.host?.frame.width ?? host.frame.width, height: 36)
        bar.view = content
        writer.reviewComment = bar
        origin.rememberPullEdit(edit.comment, in: edit.pull)
        writer.reviewOrigin = origin
        writer.reviewPull = edit.pull
        writer.host?.makeFirstResponder(writer.editor)
        writer.editor.setSelectedRange(edit.selection)
        writer.editor.scrollRangeToVisible(edit.selection)
    }
}

private struct PullRequestCommentBar: View {
    let comment: PullRequestComment
    let thread: URL
    let review: () -> Void
    let apply: () -> Bool
    let dismiss: () -> Void
    @State private var applied = false
    @State private var failed = false
    var body: some View {
        HStack(spacing: ReaderChrome.gap) {
            FullCommentButton(comment: comment) {
                HStack(spacing: ReaderChrome.gap) {
                    Image(systemName: "bubble.left").frame(
                        width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    Text(verbatim: "@" + (comment.user?.login ?? "GitHub")).fontWeight(.semibold)
                    if failed {
                        Label(pullRequestString("suggestionStale"), systemImage: "exclamationmark.triangle")
                            .symbolRenderingMode(.multicolor)
                    } else {
                        Text(verbatim: comment.body).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.down").font(.callout).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }.lineLimit(1).padding(.trailing, ReaderChrome.gap).contentShape(Rectangle())
            }
            .buttonStyle(.plain).reviewHover()
            Spacer(minLength: ReaderChrome.gap)
            if PullRequestSuggestion.replacement(in: comment.body) != nil {
                if applied {
                    actionLabel(pullRequestString("suggestionApplied"), symbol: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        applied = apply()
                        failed = !applied
                    } label: {
                        actionLabel(pullRequestString("applySuggestion"), symbol: "pencil.line")
                    }.help(failed ? pullRequestString("suggestionStale") : pullRequestString("applySuggestion"))
                }
            }
            Button(action: review) {
                actionLabel(pullUpdateString("review"), symbol: "doc.text.magnifyingglass")
            }.help(pullUpdateString("review"))
            Link(destination: thread) {
                Image(systemName: "arrow.up.right.square")
                    .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(pullRequestString("thread")).help(pullRequestString("thread"))
            Button(action: dismiss) {
                Image(systemName: "xmark").frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).reviewHover()
            .accessibilityLabel(pullRequestString("hideComment"))
            .help(pullRequestString("hideComment"))
        }.padding(.horizontal, ReaderChrome.inset)
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(title).fixedSize()
            Image(systemName: symbol).frame(minWidth: ReaderChrome.actionSize)
        }.accessibilityLabel(title).help(title)
    }
}
