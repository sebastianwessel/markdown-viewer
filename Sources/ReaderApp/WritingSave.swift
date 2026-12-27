import AppKit
import ReaderRendering

extension WritingWindow {
    func activate() {
        if NSApp.isRunning || host?.isVisible == true { host?.makeKeyAndOrderFront(nil) }
        guard let owner = readerOwner, owner.writer === self, owner.canVisitWorkspaceSource else { return }
        if owner.workspaceDestination != .work { owner.showWorkspace(.work) }
        guard owner.workspaceDestination == .work else { return }
        owner.closeReviewBrief()
        showEditor()
        host?.makeFirstResponder(visibleText)
    }

    @objc func saveMarkdown(_ sender: Any?) { save(asCopy: false) { _ in } }
    @objc func saveMarkdownAs(_ sender: Any?) { save(asCopy: true) { _ in } }

    var revertTitle: String {
        writingString(draft.fileURL == nil ? "discardChanges" : "revertToSaved")
    }

    var canRevertToSaved: Bool {
        canPerformCommands && editor.isEditable && hasChanges && readerOwner?.writer === self
            && readerOwner?.workspaceDestination == .work && readerOwner?.reviewContent == nil
    }

    /// Reconcile the editor with an explicitly accepted disk version. Keep
    /// the previous text undoable, even when reloading for a publication review.
    func restoreSavedDraft(_ saved: MarkdownDraft, action: String) -> Bool {
        guard !isSaving, editor.isEditable, !editor.hasMarkedText(), draft.fileURL == saved.fileURL else {
            return false
        }
        let original = draft
        let text = editor.string
        showEditor()
        let offset = min(editor.selectedRange().location, saved.text.utf16.count)
        let caret = NSRange(location: offset, length: 0)
        adoptRevertedDraft(saved)
        if text.utf8.elementsEqual(saved.text.utf8) {
            textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
        } else {
            guard editor.insertLiteral(saved.text, replacing: NSRange(0..<text.utf16.count)) else {
                adoptRevertedDraft(original)
                return false
            }
            editor.undoManager?.setActionName(action)
        }
        editor.setSelectedRange(Range(caret, in: saved.text) == nil ? NSRange() : caret)
        editor.scrollRangeToVisible(editor.selectedRange())
        updateWritingToolbar()
        return true
    }

    @objc func revertToSaved(_ sender: Any?) {
        guard canRevertToSaved, let window = host else { return }
        let original = draft
        let text = editor.string
        let untitled = original.fileURL == nil
        let action = writingString("discardAction")
        let alert = NSAlert.reviewConfirmation(
            String(format: writingString("discardQuestion"), window.title),
            detail: writingString(untitled ? "discardDetail" : "revertDetail"),
            action: action, cancel: writingString("cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try original.fileURL.map(MarkdownDraft.init(contentsOf:)) ?? MarkdownDraft() }
                }.value
                // A slow file read must never overwrite newer typing, a Save As
                // or an editor that has since been replaced in the same tab.
                guard let self, canRevertToSaved, draft.fileURL == original.fileURL,
                    draft.savedBytes == original.savedBytes, editor.string.utf8.elementsEqual(text.utf8)
                else { return }
                do {
                    let saved = try result.get()
                    if restoreSavedDraft(saved, action: action) {
                        window.makeFirstResponder(editor)
                    }
                } catch {
                    guard let url = original.fileURL else { return }
                    offerCopy(of: url, title: "revertFailed", detail: error.localizedDescription) { _ in }
                }
            }
        }
    }

    static func suggestedName(for source: String, fallback: String) -> String {
        guard let heading = ReaderDraftOutline(source: source).headings.first(where: { $0.level == 1 }) else {
            return fallback
        }
        let unsafe = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        let name = heading.title.components(separatedBy: unsafe).flatMap { $0.split(whereSeparator: \.isWhitespace) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !name.isEmpty else { return fallback }
        let filename = name.lowercased().hasSuffix(".md") ? name : name + ".md"
        return filename.utf8.count <= NAME_MAX ? filename : fallback
    }

    func save(asCopy: Bool, completion: @escaping (Bool) -> Void) {
        guard let window = host, canPerformCommands else {
            completion(false)
            return
        }
        if !asCopy, let url = draft.fileURL {
            write(to: url, completion: completion)
            return
        }
        chooseDestination(startingAt: draft.fileURL, in: window, completion: completion)
    }

    private func chooseDestination(startingAt url: URL?, in window: NSWindow, completion: @escaping (Bool) -> Void) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.directoryURL = url?.deletingLastPathComponent() ?? directory
        panel.allowedContentTypes = ReaderView.markdownContentTypes
        // AppKit supplies the preferred Markdown extension for an untitled draft.
        panel.nameFieldStringValue =
            url?.lastPathComponent ?? Self.suggestedName(for: editor.string, fallback: window.title)
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else {
                completion(false)
                return
            }
            write(to: url, replacing: FileManager.default.fileExists(atPath: url.path), completion: completion)
        }
    }

    // This is a suggestion only. The system panel still confirms replacement
    // and write(to:) rechecks the chosen destination against open editors.
    nonisolated static func suggestedCopy(of url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        var stem = url.deletingPathExtension().lastPathComponent
        var number = 2
        while true {
            let suffix = " \(number).\(url.pathExtension)"
            while stem.utf8.count + suffix.utf8.count > NAME_MAX, !stem.isEmpty { stem.removeLast() }
            let candidate = folder.appendingPathComponent(stem + suffix)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    private func offerCopy(of url: URL, title: String, detail: String, completion: @escaping (Bool) -> Void) {
        guard let window = host else { return completion(false) }
        let alert = NSAlert()
        alert.messageText = String(format: writingString(title), "⁨" + url.lastPathComponent + "⁩")
        alert.informativeText = detail
        alert.addButton(withTitle: writingString("saveAs"))
        alert.addButton(withTitle: writingString("cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return completion(false) }
            Task { @MainActor in
                let copy = await Task.detached(priority: .userInitiated) { Self.suggestedCopy(of: url) }.value
                guard let self, self.host === window, self.canPerformCommands else { return completion(false) }
                self.chooseDestination(startingAt: copy, in: window, completion: completion)
            }
        }
    }

    func write(to url: URL, replacing: Bool = false, completion: @escaping (Bool) -> Void) {
        guard host != nil, !isSaving, !editor.hasMarkedText() else {
            completion(false)
            return
        }
        guard maySave?(url) != false else {
            offerCopy(
                of: url, title: "alreadyEditing", detail: writingString("alreadyEditingDetail"), completion: completion)
            return
        }
        let current = draft
        let text = editor.string
        pendingDestination = url
        guidance?.updateProgress()
        editor.isEditable = false
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    var updated = current
                    let previous = try updated.save(text, to: url, replacingExisting: replacing)
                    return (updated, previous)
                }
            }.value
            pendingDestination = nil
            guidance?.updateProgress()
            editor.isEditable = true
            switch result {
            case .success(let (saved, previous)):
                didSave(saved)
                if previous != saved.savedBytes {
                    readerOwner?.checkSavedChanges([.init(url: url, before: previous, after: saved.savedBytes)])
                }
                editor.breakUndoCoalescing()
                completion(!hasChanges)
            case .failure(let error):
                let changed = error as? MarkdownDraft.Failure == .conflict && current.fileURL == url
                let detail = changed ? writingString("saveConflict") : error.localizedDescription
                offerCopy(of: url, title: "saveFailed", detail: detail, completion: completion)
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow, afterConfirmation: @escaping () -> Void = {}) -> Bool {
        guard canPerformCommands else { return false }
        guard hasChanges else { return true }
        confirmClose { [weak self] close in
            guard close, let host = self?.host else { return }
            // AppKit can still have the confirmation sheet attached here.
            DispatchQueue.main.async {
                afterConfirmation()
                host.close()
            }
        }
        return false
    }

    func confirmClose(_ completion: @escaping (Bool) -> Void) {
        guard let window = host, canPerformCommands else {
            completion(false)
            return
        }
        guard hasChanges else {
            completion(true)
            return
        }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = String(format: writingString("closeQuestion"), window.title)
        alert.informativeText = writingString("closeDetail")
        alert.addButton(withTitle: writingString("save"))
        alert.addButton(withTitle: writingString("cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: writingString("discard")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            switch response {
            case .alertFirstButtonReturn:
                guard let self else {
                    completion(false)
                    return
                }
                DispatchQueue.main.async { self.save(asCopy: false, completion: completion) }
            case .alertThirdButtonReturn: completion(true)
            default: completion(false)
            }
        }
    }
}

/// Keep a single writer per document, including while a Save As operation is pending.
@MainActor
final class WritingSessions {
    private var windows: [ObjectIdentifier: WritingWindow] = [:]
    private var loading = Set<String>()
    var textSize: ReaderTextSize = .standard {
        didSet { for writer in windows.values { writer.textSize = textSize } }
    }
    var onSave: ((URL) -> Void)?

    private func key(_ url: URL) -> String {
        MarkdownDraft.key(url)
    }

    private var gitOperations = Set<String>()
    var openReaders: () -> [ReaderWindow] = { [] }

    func isReserved(_ url: URL) -> Bool {
        let path = key(url)
        return loading.contains(path) || gitOperations.contains(where: { path.hasPrefix($0) })
    }

    private func validateGitOperation(in root: URL) throws {
        let prefix = key(root) + "/"
        guard !gitOperations.contains(where: { prefix.hasPrefix($0) || $0.hasPrefix(prefix) }),
            !loading.contains(where: { $0.hasPrefix(prefix) })
        else { throw PullCheckoutError.checkoutBusy }
    }

    func validateBranchSwitch(in root: URL) throws {
        try validateGitOperation(in: root)
        let prefix = key(root) + "/"
        guard
            !windows.values.contains(where: { writer in
                [writer.draft.fileURL, writer.pendingDestination].compactMap { $0 }.contains {
                    key($0).hasPrefix(prefix)
                }
            })
        else { throw PullRequestWorkspaceError.checkoutWriter }
    }

    // Keep Quit, other Git operations and file mutations out of the transaction,
    // including publication from a read-only tab with no active writer.
    func withGitOperation<Result>(in root: URL, perform: () async throws -> Result) async throws -> Result {
        try validateGitOperation(in: root)
        let prefix = key(root) + "/"
        gitOperations.insert(prefix)
        defer { gitOperations.remove(prefix) }
        return try await perform()
    }

    func switchBranch(in root: URL, perform: () async throws -> Void) async throws {
        try validateBranchSwitch(in: root)
        // Also refresh after an interrupted switch. Git may have changed files.
        defer { for reader in openReaders() { reader.branchChanged(in: root) } }
        try await withGitOperation(in: root, perform: perform)
    }

    func existing(for url: URL) -> WritingWindow? {
        let path = key(url)
        return windows.values.first { writer in
            writer.draft.fileURL.map(key) == path || writer.pendingDestination.map(key) == path
        }
    }

    /// Only saved, stable editors may contribute to a multi-file update.
    private func canInclude(_ file: PullUpdateFile, root: URL, sheetHost: NSWindow?) -> Bool {
        let url = root.appendingPathComponent(file.path)
        guard !isReserved(url) else { return false }
        guard let writer = existing(for: url) else { return true }
        guard writer.draft.fileURL.map(key) == key(url), !writer.isSaving,
            !writer.editor.hasMarkedText(), !writer.hasChanges,
            writer.host?.attachedSheet == nil || writer.host === sheetHost,
            writer.draft.savedBytes == Data(file.current.utf8),
            writer.editor.string.utf8.elementsEqual(writer.draft.text.utf8)
        else { return false }
        return true
    }

    func filterPullUpdate(_ preview: PullUpdatePreview, sheetHost: NSWindow?) throws -> PullUpdatePreview {
        var result = try preview.filteringFiles { canInclude($0, root: preview.root, sheetHost: sheetHost) }
        // A tab edited only in memory has no Git diff. Count these too, without
        // putting draft text or unrelated paths into the publication preview.
        let checkout = key(preview.root)
        result.unsavedTabs =
            windows.values.filter { writer in
                guard writer.hasChanges || writer.editor.hasMarkedText(), let url = writer.draft.fileURL,
                    key(url).hasPrefix(checkout + "/")
                else { return false }
                return GitInspection.root(containing: url.deletingLastPathComponent()).map(key) == checkout
            }.count
        return result
    }

    func pullUpdateWriters(_ preview: PullUpdatePreview) -> [String: ObjectIdentifier] {
        var result: [String: ObjectIdentifier] = [:]
        for file in preview.files {
            if let writer = existing(for: preview.root.appendingPathComponent(file.path)) {
                result[file.path] = ObjectIdentifier(writer)
            }
        }
        return result
    }

    func validatePullUpdate(
        _ preview: PullUpdatePreview, sheetHost: NSWindow?, writers: [String: ObjectIdentifier] = [:]
    ) -> Bool {
        preview.selectedFiles.allSatisfy { file in
            if let expected = writers[file.path] {
                guard let current = existing(for: preview.root.appendingPathComponent(file.path)),
                    ObjectIdentifier(current) == expected
                else { return false }
            }
            return canInclude(file, root: preview.root, sheetHost: sheetHost)
        }
    }

    func didPublishPullUpdate(
        _ preview: PullUpdatePreview, head: String, sheetHost: NSWindow?, skipSource: ReaderWindow? = nil
    ) {
        let included = preview.fullyIncludedPaths
        var refreshed = Set<ObjectIdentifier>()
        for writer in windows.values {
            guard let pull = writer.reviewPull, pull.number == preview.number,
                pull.belongs(to: preview.repository), pull.head.ref == preview.branch,
                pull.head.sha == preview.head,
                let url = writer.draft.fileURL,
                key(url).hasPrefix(key(preview.root) + "/")
            else { continue }
            let file = preview.files.first(where: { key(preview.root.appendingPathComponent($0.path)) == key(url) })
            if let source = writer.reviewOrigin, source !== skipSource,
                refreshed.insert(ObjectIdentifier(source)).inserted
            {
                source.refreshUpdatedPull(pull, in: preview.root, head: head)
            }
            if let file, included.contains(file.path), canInclude(file, root: preview.root, sheetHost: sheetHost) {
                writer.reviewComment = nil
            } else {
                writer.reviewPull = pull.withHead(head)
            }
        }
    }

    func refreshPullStatuses(in root: URL, submitting: ReaderWindow?, branchesChanged: Bool) {
        var seen = Set<ObjectIdentifier>()
        let readers = openReaders() + windows.values.compactMap(\.readerOwner) + [submitting].compactMap { $0 }
        let tickets = readers.compactMap { reader -> (ReaderWindow, Int)? in
            guard seen.insert(ObjectIdentifier(reader)).inserted,
                let revision = reader.beginSharedPullStatusRefresh(in: root, branchesChanged: branchesChanged)
            else { return nil }
            return (reader, revision)
        }
        if !tickets.isEmpty {
            Task {
                let files = try? await GitInspection().projectChanges(in: root)
                for (reader, revision) in tickets {
                    reader.applySharedPullStatus(files, in: root, revision: revision)
                }
            }
        }
    }

    // A rename must not race an editor load or a pending Save As in another tab.
    func reserveFiles(_ urls: [URL], perform: () async throws -> Void) async throws {
        let paths = Set(urls.map(key))
        guard urls.allSatisfy({ !isReserved($0) && existing(for: $0) == nil }) else {
            throw WorkspaceFile.Failure.busy
        }
        loading.formUnion(paths)
        defer { loading.subtract(paths) }
        try await perform()
    }

    func edit(
        _ url: URL, selection: NSRange?, source: String?, owner: ReaderWindow,
        afterOpening: ((WritingWindow) -> Void)? = nil
    ) {
        if let writer = existing(for: url) {
            writer.activate()
            return
        }
        let path = key(url)
        guard !isReserved(url), loading.insert(path).inserted else { return }
        Task { [weak owner] in
            defer { loading.remove(path) }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MarkdownDraft(contentsOf: url) }
            }.value
            guard let owner, owner.canBeginEditing(url) else { return }
            switch result {
            case .success(let draft):
                let editor = show(draft, selection: draft.selection(selection, in: source), owner: owner)
                if owner.writer === editor { afterOpening?(editor) }
            case .failure(let error):
                ProblemReporter.shared.present(error, during: .opening, in: owner.window)
            }
        }
    }

    @discardableResult
    func show(
        _ draft: MarkdownDraft = MarkdownDraft(), directory: URL? = nil, selection: NSRange? = nil,
        owner: ReaderWindow
    ) -> WritingWindow {
        if let url = draft.fileURL, let existing = existing(for: url) {
            existing.activate()
            return existing
        }
        let writer = WritingWindow(
            draft: draft, directory: directory, selection: selection, textSize: textSize, owner: owner)
        if draft.fileURL == nil {
            let used = Set(windows.values.compactMap { $0.host?.title })
            let base = writingString("untitled")
            var title = base
            var number = 1
            while used.contains(title) {
                number += 1
                title = base + " " + String(number)
            }
            writer.host?.title = title
        }
        let id = ObjectIdentifier(writer)
        windows[id] = writer
        writer.onClose = { [weak self] in self?.windows.removeValue(forKey: id) }
        writer.onSave = { [weak self] url in self?.onSave?(url) }
        writer.maySave = { [weak self, weak writer] url in
            guard let self, !isReserved(url) else { return false }
            guard let existing = existing(for: url) else { return true }
            return existing === writer
        }
        owner.didBeginEditing(writer)
        return writer
    }

    func prepareToQuit() -> NSApplication.TerminateReply {
        guard gitOperations.isEmpty else { return .terminateCancel }
        if let busy = windows.values.first(where: { !$0.canPerformCommands }) {
            busy.activate()
            return .terminateCancel
        }
        guard windows.values.contains(where: { $0.hasChanges }) else { return .terminateNow }
        DispatchQueue.main.async { self.finishQuit() }
        return .terminateLater
    }

    private func finishQuit() {
        let front = windows.values.first { $0.host?.isKeyWindow == true }
        let pending = front?.hasChanges == true ? front : windows.values.first(where: { $0.hasChanges })
        guard let writer = pending else {
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        writer.confirmClose { [weak self] close in
            guard close, let self else {
                NSApp.reply(toApplicationShouldTerminate: false)
                return
            }
            writer.host?.close()
            finishQuit()
        }
    }
}
