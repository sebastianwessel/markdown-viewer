import AppKit
import ReaderRendering

/// A read-only view of the tab's actual editing buffer. Never replace the
/// saved reader (also used for disk checks, citations and publication) with
/// unsaved bytes. The editor remains the only owner of the draft and Undo.
@MainActor
final class DraftPresentation {
    let mode: ReaderDocumentMode
    let view: NSView
    let surface: ReaderView
    private let comparison: DocumentReviewSession?

    init(writer: WritingWindow, owner: ReaderWindow, mode: ReaderDocumentMode) throws {
        self.mode = mode
        let reader = ReaderView()
        reader.textSize = writer.textSize
        reader.allowsRemoteImages = false
        reader.onOpenDocument = owner.reader.onOpenDocument
        reader.onExternalLink = owner.reader.onExternalLink
        reader.onMedia = owner.reader.onMedia
        reader.onFullScreenMedia = owner.reader.onFullScreenMedia
        reader.onHeadingLink = { [weak writer] id in writer?.draftSurface?.scrollToHeading(id: id) }
        let url =
            writer.draft.fileURL
            ?? (writer.directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(writingString("untitled") + ".md")
        if mode == .compare {
            let session = DocumentReviewSession(reader: reader)
            self.comparison = session
            view = session.view
            session.setTextSize(writer.textSize)
            let baseline = writer.draft.fileURL == nil ? "emptyDocument" : "lastSaved"
            session.showCheckpoint(
                root: url.deletingLastPathComponent(), path: url.lastPathComponent,
                original: writer.draft.text, current: writer.editor.string, excerpt: "",
                labels: (writingString(baseline), writingString("draft")), rendering: .rendered,
                layout: writer.draft.text.isEmpty ? .inline : .sideBySide)
            guard session.isReady else { throw CocoaError(.fileReadCorruptFile) }
            surface = session.focusedReader
        } else {
            comparison = nil
            view = reader
            surface = reader
            reader.enablePropertiesHeader(title: localized("Document properties"))
            _ = try reader.showDocument(writer.editor.string, at: url)
            reader.propertiesExpanded = writer.propertiesExpanded
        }
        let draftView = surface
        draftView.selectionRelated = { [weak owner] in owner?.relatedPassages.selectionAction() }
        draftView.selectionActions = { [weak writer, weak owner, weak draftView] in
            guard let writer, let owner, let draftView, owner.writer === writer,
                writer.draftSurface === draftView, !writer.isViewingBaseline,
                let selection = draftView.selectedPassageRange, writer.canPerformCommands
            else { return nil }
            let ask = owner.review?.askAboutSelection?(draftView).map { (assistantString("Ask Assistant"), $0) }
            guard let file = writer.draft.fileURL, file == owner.documentURL, owner.review != nil,
                draftView.sourceRange(for: selection) != nil
            else { return ReaderSelectionActions(askAssistant: ask) }
            return ReaderSelectionActions(commentTitle: reviewString("Comment"), askAssistant: ask) {
                [weak writer, weak owner, weak draftView] in
                guard let writer, let owner, let draftView, writer.draftSurface === draftView,
                    !writer.isViewingBaseline, writer.canPerformCommands, owner.documentURL == file,
                    draftView.selectedPassageRange == selection
                else { return }
                owner.review?.commentOnDraft(draftView, file: file, source: writer.editor.string)
            }
        }
    }

    var isViewingBaseline: Bool { comparison?.isViewingBaseline == true }

    func capture(source: String) -> PassagePosition? {
        if let comparison { return comparison.capturePassage(source: source) }
        return PassagePosition.capture(surface)
    }

    func restore(_ position: PassagePosition) {
        if let comparison {
            comparison.restoreCurrentPassage(position)
        } else {
            position.restore(in: surface)
        }
    }

    func resize(_ size: ReaderTextSize) {
        if let comparison { comparison.setTextSize(size) } else { surface.textSize = size }
    }
}

extension WritingWindow {
    var mode: ReaderDocumentMode { presentation?.mode ?? .edit }
    var needsDraftView: Bool { hasChanges || draft.fileURL == nil }

    func mount(_ view: NSView, above anchor: NSView) {
        guard let parent = anchor.superview else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(view, positioned: .above, relativeTo: anchor)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: anchor.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: anchor.trailingAnchor),
            view.topAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: anchor.bottomAnchor),
        ])
    }

    func present(_ nextMode: ReaderDocumentMode, in sidebar: ContentsSidebar) throws {
        guard let owner = readerOwner else { return }
        let next = nextMode == .edit ? nil : try DraftPresentation(writer: self, owner: owner, mode: nextMode)
        display(next, in: sidebar)
    }

    /// The baseline has changed. Retire the old projection even when a
    /// workspace is covering this document, without moving keyboard focus.
    func retireProjection(in sidebar: ContentsSidebar) {
        guard presentation != nil else { return }
        display(nil, in: sidebar)
    }

    private func display(_ next: DraftPresentation?, in sidebar: ContentsSidebar) {
        let position = capturePosition()
        draftOutline.disconnect()
        if mode == .read, let presentation {
            editor.style.expandHeader = presentation.surface.propertiesExpanded
            editor.applyWritingStyle(textSize)
        }
        presentation?.view.removeFromSuperview()
        presentation = next
        scroll.isHidden = next != nil
        if let next {
            mount(next.view, above: scroll)
            sidebar.update(next.surface.headings)
            sidebar.follow(next.surface)
        } else {
            draftOutline.connect(to: editor, in: sidebar)
        }
        updateWritingToolbar()
        if readerOwner?.reviewContent == nil { host?.makeFirstResponder(visibleText) }
        if let position { restorePosition(position) }
    }

    var isViewingBaseline: Bool { presentation?.isViewingBaseline == true }
    var draftSurface: ReaderView? { presentation?.surface }
    var visibleText: NSTextView { draftSurface?.textView ?? editor }

    func capturePosition() -> PassagePosition? {
        if let presentation { return presentation.capture(source: editor.string) }
        return PassagePosition.captureEditor(editor)
    }

    func restorePosition(_ position: PassagePosition) {
        if let presentation { presentation.restore(position) } else { position.restoreEditor(editor) }
    }

    func showEditor() {
        guard mode != .edit else { return }
        readerOwner?.showDraftMode(.edit)
    }
}
