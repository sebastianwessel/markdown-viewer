import ReaderRendering
import SwiftUI

/// A read-only view of open notes. Highlights are TextKit decorations, never draft attributes.
@MainActor
final class WritingNotes: NSObject, ObservableObject {
    private weak var writer: WritingWindow?
    private var editor: MarkdownWritingTextView? { writer?.editor }
    private var tracker: WritingNoteTracker
    var trackedNoteIDs: Set<UUID> { Set(tracker.entries.map(\.note.id)) }
    var entries: [WritingNoteTracker.Entry] { tracker.entries.filter { !$0.note.resolved } }

    // Only the editor needs new offsets when typing above an existing comment.
    // Keep card identity and keyboard focus stable until the content changes.
    struct Row: Equatable {
        let note: ReviewNote
        let state: WritingNoteTracker.State
        let draft: String?
        var canReveal: Bool { state == .current || state == .changed }
    }

    @Published private(set) var rows: [Row] = []
    @Published var visible = true { didSet { paint() } }
    private var scheduled = false

    init(writer: WritingWindow, notes: [ReviewNote], saved: Data) {
        self.writer = writer
        let source = String(decoding: saved, as: UTF8.self)
        tracker = WritingNoteTracker(notes: notes, source: source)
        tracker.update(writer.editor.string)
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(changed(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: writer.editor.textStorage)
        updatePresentation()
    }

    private func updatePresentation() {
        let updated = entries.map { entry in
            let draft = tracker.changedText(for: entry)
            let state: WritingNoteTracker.State = entry.state == .changed && draft == nil ? .unplaced : entry.state
            return Row(note: entry.note, state: state, draft: draft)
        }
        if updated != rows { rows = updated }
        if visible, !painted { paint() }
    }

    func refresh(notes: [ReviewNote], saved: Data) {
        guard let editor, tracker.entries.map(\.note) != notes else { return }
        tracker.refresh(notes: notes, source: String(decoding: saved, as: UTF8.self), current: editor.string)
        updatePresentation()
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
            self.updatePresentation()
        }
    }

    func disconnect() {
        NotificationCenter.default.removeObserver(self)
        scheduled = false
        visible = false
        writer = nil
    }

    private static let highlight = NSAttributedString.Key("WritingNoteHighlight")

    private var highlights: [WritingNoteTracker.Entry] {
        entries.filter { $0.range.map { $0.length > 0 } == true }
    }

    // TextKit moves highlights along with edits. Only a note whose own text or
    // state changed needs new ones.
    private var highlighted: [Highlight] = []
    private struct Highlight: Equatable {
        let id: UUID
        let state: WritingNoteTracker.State
    }

    private var painted: Bool {
        guard let editor, let layout = editor.layoutManager, let length = editor.textStorage?.length,
            highlights.map({ Highlight(id: $0.note.id, state: $0.state) }) == highlighted
        else { return false }
        return highlights.allSatisfy { entry in
            guard let range = entry.range, range.upperBound <= length else { return false }
            var span = NSRange()
            let around = NSRange(max(0, range.location - 1)..<min(length, range.upperBound + 1))
            return layout.temporaryAttribute(
                Self.highlight, atCharacterIndex: range.location, longestEffectiveRange: &span, in: around) != nil
                && span == range
        }
    }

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
        highlighted = visible ? highlights.map { Highlight(id: $0.note.id, state: $0.state) } : []
        guard visible else { return }
        for entry in highlights {
            guard let range = entry.range, NSMaxRange(range) <= length else { continue }
            let color: NSColor = entry.state == .changed ? .systemOrange : .controlAccentColor
            layout.addTemporaryAttribute(Self.highlight, value: true, forCharacterRange: range)
            layout.addTemporaryAttribute(
                .backgroundColor, value: color.withAlphaComponent(0.19), forCharacterRange: range)
        }
    }

    func show(_ id: UUID) {
        guard let writer, writer.canPerformCommands, let editor,
            let range = entries.first(where: { $0.note.id == id })?.range,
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
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                if model.rows.contains(where: \.canReveal) {
                    Toggle(writingString("showNoteHighlights"), isOn: $model.visible)
                        .toggleStyle(.switch).controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, ReaderChrome.inset).padding(.top, ReaderChrome.gap)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ReaderChrome.gap) {
                        ForEach(model.rows, id: \.note.id) { row in
                            if row.canReveal {
                                Button {
                                    model.show(row.note.id)
                                } label: {
                                    card(row).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .reviewHover(radius: 14)
                                .help(writingString("showPassage"))
                                .accessibilityHint(writingString("showPassage"))
                            } else {
                                card(row).textSelection(.enabled)
                            }
                        }
                    }
                    .padding(.horizontal, ReaderChrome.inset).padding(.vertical, 4)
                }
            }
        }

        @ViewBuilder private func status(_ state: WritingNoteTracker.State) -> some View {
            switch state {
            case .changed:
                Label {
                    Text(writingString("passageChanged")).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "pencil.line").foregroundStyle(.orange)
                }.font(.callout)
            case .unplaced:
                Label(writingString("notLocated"), systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary).font(.callout)
            case .document:
                Label(writingString("wholeDocument"), systemImage: "doc")
                    .foregroundStyle(.secondary).font(.callout)
            case .current: EmptyView()
            }
        }

        private func card(_ row: Row) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                let showComment = !row.note.comment.isEmpty
                let original = Text(verbatim: row.note.anchor.quote)
                    .lineLimit(row.state == .current ? 4 : nil)
                HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
                    if showComment {
                        Text(verbatim: row.note.comment).fontWeight(.medium)
                    } else if row.state == .current {
                        original
                    } else {
                        status(row.state)
                    }
                    if row.canReveal {
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").font(.callout.weight(.medium))
                            .foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                if showComment { status(row.state) }
                if let draft = row.draft {
                    ComparedInstructions(
                        firstLabel: suggestionString("before"), first: row.note.anchor.quote,
                        secondLabel: writingString("draft"), second: draft
                    ).equatable()
                } else if !row.note.isDocument && (showComment || row.state != .current) {
                    original.foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .reviewCard(selected: false)
            .accessibilityElement(children: .combine)
        }
    }
}
