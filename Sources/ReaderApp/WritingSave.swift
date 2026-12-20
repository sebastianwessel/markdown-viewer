import AppKit
import ReaderRendering

extension WritingWindow {
    func activate() {
        if NSApp.isRunning || host?.isVisible == true { host?.makeKeyAndOrderFront(nil) }
        if host?.attachedSheet == nil { host?.makeFirstResponder(editor) }
    }

    @objc func saveMarkdown(_ sender: Any?) { save(asCopy: false) { _ in } }
    @objc func saveMarkdownAs(_ sender: Any?) { save(asCopy: true) { _ in } }

    func save(asCopy: Bool, completion: @escaping (Bool) -> Void) {
        guard let window = host, canPerformCommands else {
            completion(false)
            return
        }
        if !asCopy, let url = draft.fileURL {
            write(to: url, completion: completion)
            return
        }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.directoryURL = draft.fileURL?.deletingLastPathComponent() ?? directory
        panel.allowedContentTypes = ReaderView.markdownContentTypes
        // AppKit supplies the preferred Markdown extension for an untitled draft.
        panel.nameFieldStringValue = draft.fileURL?.lastPathComponent ?? window.title
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else {
                completion(false)
                return
            }
            write(to: url, replacing: FileManager.default.fileExists(atPath: url.path), completion: completion)
        }
    }

    func write(to url: URL, replacing: Bool = false, completion: @escaping (Bool) -> Void) {
        guard let window = host, !isSaving, !editor.hasMarkedText() else {
            completion(false)
            return
        }
        guard maySave?(url) != false else {
            let alert = NSAlert()
            alert.messageText = writingString("alreadyEditing")
            alert.informativeText = writingString("alreadyEditingDetail")
            alert.beginSheetModal(for: window) { _ in completion(false) }
            return
        }
        let current = draft
        let text = editor.string
        pendingDestination = url
        editor.isEditable = false
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    var updated = current
                    try updated.save(text, to: url, replacingExisting: replacing)
                    return updated
                }
            }.value
            pendingDestination = nil
            editor.isEditable = true
            switch result {
            case .success(let saved):
                didSave(saved)
                editor.breakUndoCoalescing()
                completion(!hasChanges)
            case .failure(let error):
                let alert = NSAlert()
                alert.messageText = writingString("saveFailed")
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: writingString("saveAs"))
                alert.addButton(withTitle: writingString("cancel")).keyEquivalent = "\u{1b}"
                alert.beginSheetModal(for: window) { response in
                    guard response == .alertFirstButtonReturn else {
                        completion(false)
                        return
                    }
                    DispatchQueue.main.async { self.save(asCopy: true, completion: completion) }
                }
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard canPerformCommands else { return false }
        guard hasChanges else { return true }
        confirmClose { [weak self] close in if close { self?.host?.close() } }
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

    func isReserved(_ url: URL) -> Bool { loading.contains(key(url)) }

    func existing(for url: URL) -> WritingWindow? {
        let path = key(url)
        return windows.values.first { writer in
            writer.draft.fileURL.map(key) == path || writer.pendingDestination.map(key) == path
        }
    }

    // A rename must not race an editor load or a pending Save As in another tab.
    func reserveFiles(_ urls: [URL], perform: () async throws -> Void) async throws {
        let paths = Set(urls.map(key))
        guard loading.isDisjoint(with: paths), urls.allSatisfy({ existing(for: $0) == nil }) else {
            throw WorkspaceFile.Failure.busy
        }
        loading.formUnion(paths)
        defer { loading.subtract(paths) }
        try await perform()
    }

    func edit(_ url: URL, selection: NSRange?, source: String?, owner: ReaderWindow) {
        if let writer = existing(for: url) {
            writer.activate()
            return
        }
        let path = key(url)
        guard loading.insert(path).inserted else { return }
        Task { [weak owner] in
            defer { loading.remove(path) }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MarkdownDraft(contentsOf: url) }
            }.value
            guard let owner, owner.canBeginEditing(url) else { return }
            switch result {
            case .success(let draft):
                show(draft, selection: draft.selection(selection, in: source), owner: owner)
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
