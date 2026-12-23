import AppKit
import ReaderRendering

/// Non-URL values keep clicks inside the transcript, even for text that looks like a link.
private final class Citation: NSObject, NSCopying {
    let turn: Int
    let number: Int

    init(turn: Int, number: Int) {
        self.turn = turn
        self.number = number
    }

    func copy(with zone: NSZone? = nil) -> Any { self }
}

/// A disclosure belongs to the attributed answer. It retains only the checked
/// quotes and their display labels, never a document or an executable URL.
private final class SourceDisclosure: NSObject, NSCopying {
    let details: NSAttributedString
    var expanded = false

    init(_ details: NSAttributedString) { self.details = details }
    func copy(with zone: NSZone? = nil) -> Any { self }

    @MainActor var label: NSAttributedString {
        let title = assistantString(expanded ? "Hide sources" : "View sources")
        let spacing = NSMutableParagraphStyle()
        spacing.paragraphSpacingBefore = 8
        spacing.paragraphSpacing = 6
        return NSAttributedString(
            string: title,
            attributes: [.link: self, .paragraphStyle: spacing, .font: NSFont.systemFont(ofSize: 13, weight: .medium)])
    }
}

@MainActor
private final class TranscriptTextView: NSTextView {
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layout = textLayoutManager, let content = layout.textContentManager,
            let viewport = layout.textViewportLayoutController.viewportRange
        else { return }
        let origin = textContainerOrigin
        let first = content.offset(from: content.documentRange.location, to: viewport.location)
        let last = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        guard let storage = textStorage, first >= 0, last > first, last <= storage.length else { return }
        let visible = NSRange(location: first, length: last - first)
        // Keep the entire conversation selectable in one TextKit view. Only
        // ask for geometry inside the current viewport, including after reflow.
        func segments(_ range: NSRange, _ draw: (NSRect) -> Void) {
            guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                let end = content.location(start, offsetBy: range.length),
                let span = NSTextRange(location: start, end: end)
            else { return }
            layout.enumerateTextSegments(in: span, type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
                if frame.width > 0 { draw(frame.offsetBy(dx: origin.x, dy: origin.y)) }
                return true
            }
        }
        storage.enumerateAttribute(.link, in: visible) { token, range, _ in
            guard token is Citation else { return }
            segments(range) { box in
                NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
                NSBezierPath(roundedRect: box.insetBy(dx: -1.5, dy: -0.5), xRadius: 5, yRadius: 5).fill()
            }
        }
    }
}

/// Selectable text only. Neither provider replies nor shared content enter
/// the document renderer, which can resolve links and load external images.
@MainActor
final class AssistantTranscript: NSScrollView, NSTextViewDelegate, NSMenuItemValidation {
    private let transcript = TranscriptTextView(usingTextLayoutManager: true)
    var textView: NSTextView { transcript }
    var onCitation: ((Int, Int) -> Void)?

    private struct Thread: Equatable {
        let turns: [AssistantConversation.Turn]
        let provider: String
        let pending: String?
    }

    private var thread: Thread?
    private var lastQuestion = 0
    private var reveal: (question: Int, reply: Int)?
    private var previewStart: Int?
    private let inset: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false

        textView.delegate = self
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.usesAdaptiveColorMappingForDarkAppearance = false
        textView.usesFindBar = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: inset, height: inset)
        textView.backgroundColor = .clear
        documentView = textView
    }

    required init?(coder: NSCoder) { nil }

    // Respond only while the transcript or its own Find bar has focus.
    @objc func findInDocument(_ sender: NSMenuItem) {
        if validateMenuItem(sender) { textView.performTextFinderAction(sender) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(findInDocument(_:)) else { return true }
        return !isHiddenOrHasHiddenAncestor && !textView.string.isEmpty && textView.allowsFindAction(item)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard textView === transcript, let storage = transcript.textStorage,
            charIndex >= 0, charIndex < storage.length
        else { return true }
        var span = NSRange()
        let current = storage.attribute(.link, at: charIndex, effectiveRange: &span) as AnyObject?
        if let citation = link as? Citation, current === citation {
            onCitation?(citation.turn, citation.number)
        } else if let sources = link as? SourceDisclosure, current === sources {
            if sources.expanded { span.length += sources.details.length }
            sources.expanded.toggle()
            let replacement = NSMutableAttributedString(attributedString: sources.label)
            if sources.expanded { replacement.append(sources.details) }
            let delta = replacement.length - span.length
            // Preserve offsets for subsequent turns and an in-flight reply.
            if lastQuestion > span.location { lastQuestion += delta }
            if let previewStart, previewStart > span.location { self.previewStart = previewStart + delta }
            reveal = nil
            let origin = documentVisibleRect.origin
            storage.replaceCharacters(in: span, with: replacement)
            textView.scroll(origin)
        }
        return true
    }

    func showSharedContent(_ text: String) {
        textView.setAccessibilityLabel(assistantString("Review Shared Content"))
        guard thread != nil || !textView.string.utf8.elementsEqual(text.utf8) else { return }
        thread = nil
        previewStart = nil
        reveal = nil
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.body))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
    }

    func show(
        _ turns: [AssistantConversation.Turn], provider: String, pending: String?, project: AssistantProject? = nil
    ) {
        textView.setAccessibilityLabel(assistantString("Conversation"))
        let next = Thread(turns: turns, provider: provider, pending: pending)
        guard next != thread, let storage = textView.textStorage else { return }
        // Append only the new messages. In particular, keep the pending
        // question in place when its answer arrives.
        let preceding = thread?.turns.count ?? 0
        let append =
            thread?.provider == provider && turns.starts(with: thread?.turns ?? [])
            && (thread?.pending == nil || turns.dropFirst(preceding).first?.question == thread?.pending)
        let answering = append && thread?.pending?.isEmpty == false
        let readingHistory = answering && browsingEarlierMessages
        let prior = documentVisibleRect.origin
        thread = next
        storage.beginEditing()
        if let previewStart, previewStart <= storage.length {
            storage.deleteCharacters(in: NSRange(previewStart..<storage.length))
        }
        previewStart = nil
        if !append {
            storage.setAttributedString(NSAttributedString())
        }
        var reply = 0
        for index in (append ? preceding : 0)..<turns.count {
            let turn = turns[index]
            if turn.analysis {
                lastQuestion = storage.length
            } else if !(answering && index == preceding) {
                addQuestion(turn.question, to: storage)
            }
            reply = addSpeaker(provider, user: false, to: storage)
            if turn.analysis || !turn.proposals.isEmpty {
                // Findings and verified actions live in the foldable review. A
                // conversation needs only the outcome, never the wire format.
                let first = String(turn.answer.prefix { !$0.isNewline })
                let lead = AssistantPreview.prose(first, analysis: true)
                if lead.hasPrefix("• ") || lead.isEmpty {
                    storage.append(NSAttributedString(string: assistantString("Findings"), attributes: Self.body))
                } else {
                    let summary = AssistantConversation.Turn(question: "", answer: first, evidence: turn.evidence)
                    storage.append(Self.answer(summary, index: index))
                }
            } else {
                storage.append(Self.answer(turn, index: index, includeSources: true, project: project))
            }
            if !turn.uncitedFiles.isEmpty {
                let files = ListFormatter.localizedString(byJoining: turn.uncitedFiles)
                let notice = String(format: overviewString("uncitedFiles"), files)
                storage.append(
                    NSAttributedString(
                        string: "\n" + notice,
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
                            .paragraphStyle: Self.quoteStyle,
                        ]))
            }
        }
        if let pending, !pending.isEmpty {
            addQuestion(pending, to: storage)
            reply = lastQuestion
        }
        storage.endEditing()
        transcript.needsDisplay = true
        if !append { textView.setSelectedRange(NSRange(location: 0, length: 0)) }
        if readingHistory {
            reveal = nil
            textView.scroll(prior)
        } else {
            reveal = storage.length > 0 ? (lastQuestion, reply) : nil
            revealLatest()
        }
    }

    func preview(_ text: String) {
        guard let thread, thread.pending != nil, let storage = textView.textStorage else { return }
        let prior = documentVisibleRect.origin
        let follow =
            !browsingEarlierMessages && textView.selectedRange().length == 0
            && (previewStart == nil || documentVisibleRect.maxY + 12 >= textView.bounds.maxY)
        let start = previewStart ?? storage.length
        let selected = textView.selectedRange()
        storage.beginEditing()
        storage.deleteCharacters(in: NSRange(start..<storage.length))
        previewStart = start
        if !text.isEmpty {
            _ = addSpeaker(thread.provider + " · " + overviewString("streaming"), user: false, to: storage)
            storage.append(AssistantMarkdown.render(NSAttributedString(string: text, attributes: Self.body)))
        }
        storage.endEditing()
        reveal = nil
        if follow {
            textView.scrollToEndOfDocument(nil)
        } else {
            if NSMaxRange(selected) <= start { textView.setSelectedRange(selected) }
            textView.scroll(prior)
        }
    }

    private func addQuestion(_ question: String, to text: NSTextStorage) {
        lastQuestion = addSpeaker(assistantString("You"), user: true, to: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.alignment = .right
        paragraph.firstLineHeadIndent = 22
        paragraph.headIndent = 22
        var style = Self.body
        style[.paragraphStyle] = paragraph
        text.append(NSAttributedString(string: question, attributes: style))
    }

    private func addSpeaker(_ name: String, user: Bool, to text: NSTextStorage) -> Int {
        if text.length > 0 { text.append(NSAttributedString(string: "\n", attributes: Self.body)) }
        let start = text.length
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = start == 0 ? 0 : (user ? 24 : 14)
        style.alignment = user ? .right : .natural
        style.paragraphSpacing = 4
        text.append(
            NSAttributedString(
                string: name + "\n",
                attributes: [
                    .paragraphStyle: style, .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: user ? NSColor.labelColor : NSColor.secondaryLabelColor,
                ]))
        return start
    }

    override func layout() {
        super.layout()
        revealLatest()
    }

    private var browsingEarlierMessages: Bool {
        if textView.selectedRange().length > 0 { return true }
        guard contentSize.height > 0, documentVisibleRect.maxY + 8 < textView.bounds.maxY else { return false }
        let question = paragraphTop(lastQuestion) ?? .greatestFiniteMagnitude
        return question + inset >= documentVisibleRect.maxY
    }

    private func paragraphTop(_ offset: Int) -> CGFloat? {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
            let point = content.location(content.documentRange.location, offsetBy: offset)
        else { return nil }
        return layout.textLayoutFragment(for: point)?.layoutFragmentFrame.minY
    }

    private func revealLatest() {
        guard let target = reveal, contentSize.width > 0, contentSize.height > 0,
            let layout = textView.textLayoutManager
        else { return }
        reveal = nil
        textView.scrollRangeToVisible(NSRange(location: target.reply, length: 1))
        layout.textViewportLayoutController.layoutViewport()
        guard let reply = paragraphTop(target.reply) else { return }
        // A short question remains visible above the reply. A multi-page
        // question leaves room for the opening lines of the new answer.
        let y = max(paragraphTop(target.question) ?? 0, reply - contentSize.height * 0.4)
        textView.scroll(NSPoint(x: 0, y: max(0, y)))
    }

    private typealias Attributes = [NSAttributedString.Key: Any]
    private static let body: Attributes = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 2
        return [.font: NSFont.systemFont(ofSize: 14), .paragraphStyle: paragraph, .foregroundColor: NSColor.textColor]
    }()
    private static let quoteStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 8
        style.lineSpacing = 2
        return style
    }()
    private static let code = body.merging([.font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)]) {
        _, new in new
    }

    private static func answer(
        _ turn: AssistantConversation.Turn, index: Int, includeSources: Bool = false, project: AssistantProject? = nil
    ) -> NSAttributedString {
        // Mark only verified UTF-16 ranges, before removing any Markdown delimiters.
        // An identical number elsewhere in the answer is always ordinary text.
        let source = turn.answer
        let original = NSMutableAttributedString(string: source, attributes: body)
        let details = NSMutableAttributedString()
        for evidence in turn.evidence {
            let range = evidence.markerRange
            guard evidence.number > 0, range.location >= 0, range.length > 0,
                range.location <= original.length - range.length,
                (source as NSString).substring(with: range) == "[\(evidence.number)]"
            else { continue }
            let file = project?.sourceFile(for: evidence)
            if project != nil && file == nil { continue }
            let tooltip = assistantString("Show source") + " · " + evidence.quote
            original.addAttributes(
                [
                    .link: Citation(turn: index, number: evidence.number), .toolTip: tooltip,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                ], range: range)
            guard includeSources else { continue }
            let name = file.flatMap { project?.displayName($0) } ?? ""
            let link = Citation(turn: index, number: evidence.number)
            details.append(NSAttributedString(string: "\n", attributes: body))
            details.append(
                NSAttributedString(
                    string: "[\(evidence.number)]" + (name.isEmpty ? "" : " " + name),
                    attributes: [.link: link, .toolTip: tooltip, .font: NSFont.systemFont(ofSize: 13, weight: .medium)])
            )
            // Quoted Markdown is literal. In particular it cannot mint a second link.
            details.append(
                NSAttributedString(
                    string: (name.isEmpty ? "  " : "\n") + evidence.quote,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: Self.quoteStyle,
                    ]))
        }
        let answer = NSMutableAttributedString(attributedString: AssistantMarkdown.render(original))
        if details.length > 0 {
            answer.append(NSAttributedString(string: "\n", attributes: body))
            answer.append(SourceDisclosure(details).label)
        }
        return answer
    }
}
