import AppKit
import ReaderRendering

/// Maps the shared inspector to unsaved source, independent of Live styling or Preview.
@MainActor
final class DraftOutline {
    private weak var editor: NSTextView?
    private weak var sidebar: ContentsSidebar?
    private var outline: ReaderDraftOutline?
    // A Foundation parse already in progress can finish after cancellation.
    // Serialize work per draft so a burst never starts concurrent parses.
    private actor Parser {
        func parse(_ source: String) -> ReaderDraftOutline? {
            guard !Task.isCancelled else { return nil }
            return ReaderDraftOutline(source: source)
        }
    }

    private let parser = Parser()
    private var refresh: Task<Void, Never>?

    func connect(to editor: NSTextView, in sidebar: ContentsSidebar) {
        self.editor = editor
        self.sidebar = sidebar
        sidebar.follow(editor) { [weak self] in self?.outline?.headingID(at: $0) }
        sidebar.update([], status: writingString("outlineHint"))
        rebuild(delay: 0)
    }

    func disconnect() {
        refresh?.cancel()
        refresh = nil
        outline = nil
        editor = nil
        sidebar = nil
    }

    func textChanged(large: Bool) {
        rebuild(delay: large ? 600 : 150)
    }

    private func rebuild(delay: Int, jumpTo: String? = nil) {
        refresh?.cancel()
        outline = nil
        guard let editor else { return }
        // Coalesce bursts of typing before copying or parsing the buffer.
        refresh = Task { [weak self, weak editor, parser] in
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
            guard !Task.isCancelled, let editor, !editor.hasMarkedText(),
                let value = await parser.parse(editor.string), !Task.isCancelled, let self
            else { return }
            outline = value
            sidebar?.update(
                value.headings, selected: value.headingID(at: editor.selectedRange().location),
                status: writingString("outlineHint"))
            if let jumpTo { jump(to: jumpTo) }
        }
    }

    func selectionChanged() {
        guard let editor, !editor.hasMarkedText(), let outline else { return }
        sidebar?.selectHeading(outline.headingID(at: editor.selectedRange().location))
    }

    func jump(to id: String) {
        guard let editor, !editor.hasMarkedText() else { return }
        // A click can arrive during the typing delay. Use the new offsets,
        // and let any subsequent text change cancel this jump.
        guard let outline else { return rebuild(delay: 0, jumpTo: id) }
        guard let range = outline.range(for: id),
            range.upperBound <= (editor.textStorage?.length ?? 0)
        else { return }
        // A jump should never leave text selected for the next keystroke to replace.
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: range.location, length: 0))
        editor.scrollRangeToVisible(range)
        sidebar?.selectHeading(id)
    }
}
