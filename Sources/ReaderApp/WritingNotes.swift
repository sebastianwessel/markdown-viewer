import ReaderRendering
import SwiftUI

/// A read-only view of open notes. Highlights are TextKit decorations, never draft attributes.
@MainActor
final class WritingNotes: NSObject, ObservableObject {
    private weak var writer: WritingWindow?
    private var editor: MarkdownWritingTextView? { writer?.editor }
    private var tracker: WritingNoteTracker
    @Published private(set) var entries: [WritingNoteTracker.Entry]
    @Published var visible = true { didSet { paint() } }
    private var scheduled = false

    init(writer: WritingWindow, notes: [ReviewNote], saved: Data) {
        self.writer = writer
        let source = String(decoding: saved, as: UTF8.self)
        tracker = WritingNoteTracker(notes: notes, source: source)
        tracker.update(writer.editor.string)
        entries = tracker.entries
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(changed(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: writer.editor.textStorage)
        paint()
    }

    func refresh(notes: [ReviewNote], saved: Data) {
        guard let editor, tracker.entries.map(\.note) != notes else { return }
        tracker.refresh(notes: notes, source: String(decoding: saved, as: UTF8.self), current: editor.string)
        entries = tracker.entries
        paint()
    }

    @objc private func changed(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else {
            return
        }
        tracker.update(storage.string, editedRange: storage.editedRange)
        // Don't touch layout while TextKit is processing an edit.
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self, self.scheduled else { return }
            self.scheduled = false
            self.entries = self.tracker.entries
            self.paint()
        }
    }

    func disconnect() {
        NotificationCenter.default.removeObserver(self)
        scheduled = false
        visible = false
        writer = nil
    }

    private static let highlight = NSAttributedString.Key("WritingNoteHighlight")

    private func paint() {
        guard let editor, let layout = editor.layoutManager, let length = editor.textStorage?.length, length > 0 else {
            return
        }
        var offset = 0
        while offset < length {
            var span = NSRange()
            let owned = layout.temporaryAttribute(
                Self.highlight, atCharacterIndex: offset,
                longestEffectiveRange: &span, in: NSRange(offset..<length))
            if owned != nil {
                layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: span)
                layout.removeTemporaryAttribute(Self.highlight, forCharacterRange: span)
            }
            offset = max(offset + 1, NSMaxRange(span))
        }
        guard visible else { return }
        for entry in entries {
            guard let range = entry.range, range.length > 0, NSMaxRange(range) <= length else { continue }
            let color: NSColor = entry.state == .changed ? .systemOrange : .controlAccentColor
            layout.addTemporaryAttribute(Self.highlight, value: true, forCharacterRange: range)
            layout.addTemporaryAttribute(
                .backgroundColor, value: color.withAlphaComponent(0.19), forCharacterRange: range)
        }
    }

    func show(_ id: UUID) {
        guard let writer, writer.canPerformCommands, let editor,
            let range = tracker.entries.first(where: { $0.note.id == id })?.range,
            NSMaxRange(range) <= editor.string.utf16.count
        else { return }
        writer.showEditor()
        guard writer.mode == .edit else { return }
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        editor.indicateCurrentSelection(range)
    }

    func makeView() -> NSView {
        let view = NSHostingView(rootView: NotesList(model: self))
        view.sizingOptions = []
        return view
    }

    private struct NotesList: View {
        @ObservedObject var model: WritingNotes

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(writingString("showNoteHighlights"), isOn: $model.visible)
                    .toggleStyle(.switch).controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.entries, id: \.note.id) { entry in
                            if entry.range != nil {
                                Button {
                                    model.show(entry.note.id)
                                } label: {
                                    card(entry)
                                }
                                .buttonStyle(.plain)
                                .help(writingString("showPassage"))
                            } else {
                                card(entry)
                            }
                        }
                    }.padding(.horizontal, 10).padding(.bottom, 12)
                }
            }
        }

        private func card(_ entry: WritingNoteTracker.Entry) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                switch entry.state {
                case .changed:
                    Label(writingString("passageChanged"), systemImage: "pencil.line").foregroundStyle(.orange).font(
                        .callout.bold())
                case .unplaced:
                    Label(writingString("notLocated"), systemImage: "questionmark.circle").foregroundStyle(.secondary)
                case .document: Label(writingString("wholeDocument"), systemImage: "doc").foregroundStyle(.secondary)
                case .current: EmptyView()
                }
                if !entry.note.comment.isEmpty { Text(verbatim: entry.note.comment) }
                if !entry.note.isDocument {
                    Text(verbatim: entry.note.anchor.quote).lineLimit(4).foregroundStyle(.secondary)
                }
            }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }
    }
}
