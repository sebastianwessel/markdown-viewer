import AppKit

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

@MainActor
private final class TranscriptTextView: NSTextView {
    var bubbles: [(range: NSRange, user: Bool)] = []

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard !bubbles.isEmpty, let layout = textLayoutManager, let content = layout.textContentManager,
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
        for bubble in bubbles {
            let span = NSIntersectionRange(visible, bubble.range)
            guard span.length > 0 else { continue }
            var frame = NSRect.null
            segments(span) { frame = frame.union($0) }
            guard !frame.isNull else { continue }
            if span != bubble.range {
                // A long reply should not acquire a new corner mid-paragraph as it scrolls.
                frame = frame.union(
                    NSRect(x: origin.x, y: frame.minY, width: bounds.width - 2 * origin.x, height: frame.height))
            }
            frame = frame.insetBy(dx: -11, dy: -9).intersection(bounds.insetBy(dx: 6, dy: 0))
            guard frame.intersects(rect) else { continue }
            let color =
                bubble.user
                ? NSColor.controlAccentColor.withAlphaComponent(0.13) : NSColor.labelColor.withAlphaComponent(0.055)
            color.setFill()
            NSBezierPath(roundedRect: frame, xRadius: 13, yRadius: 13).fill()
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

/// Selectable text only. Neither provider replies nor prompt previews enter
/// the document renderer, which can resolve links and load external images.
@MainActor
final class AssistantTranscript: NSScrollView, NSTextViewDelegate {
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
    private let inset: CGFloat = 18

    override init(frame: NSRect) {
        super.init(frame: frame)
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        backgroundColor = .textBackgroundColor

        textView.delegate = self
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor]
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
        textView.backgroundColor = .textBackgroundColor
        documentView = textView
    }

    required init?(coder: NSCoder) { nil }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard textView === transcript, let token = link as? Citation,
            let storage = transcript.textStorage, charIndex >= 0, charIndex < storage.length,
            storage.attribute(.link, at: charIndex, effectiveRange: nil) as? Citation === token
        else { return true }
        onCitation?(token.turn, token.number)
        return true
    }

    func preview(_ text: String) {
        textView.setAccessibilityLabel(assistantString("Prompt preview"))
        guard thread != nil || !textView.string.utf8.elementsEqual(text.utf8) else { return }
        thread = nil
        transcript.bubbles.removeAll()
        reveal = nil
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.code))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
    }

    func show(_ turns: [AssistantConversation.Turn], provider: String, pending: String?) {
        textView.setAccessibilityLabel(assistantString("Conversation"))
        let next = Thread(turns: turns, provider: provider, pending: pending)
        guard next != thread, let storage = textView.textStorage else { return }
        // Append only the new messages. In particular, keep the pending
        // question in place when its answer arrives.
        let preceding = thread?.turns.count ?? 0
        let append =
            thread?.provider == provider && turns.starts(with: thread?.turns ?? [])
            && (thread?.pending == nil || turns.dropFirst(preceding).first?.question == thread?.pending)
        let answering = append && thread?.pending != nil
        let readingHistory = answering && browsingEarlierMessages
        let prior = documentVisibleRect.origin
        thread = next
        storage.beginEditing()
        if !append {
            transcript.bubbles.removeAll()
            storage.setAttributedString(NSAttributedString())
        }
        var reply = 0
        for index in (append ? preceding : 0)..<turns.count {
            let turn = turns[index]
            if !(answering && index == preceding) { addQuestion(turn.question, to: storage) }
            reply = addSpeaker(provider, user: false, to: storage)
            storage.append(Self.answer(turn, index: index))
            transcript.bubbles.append((NSRange(location: reply, length: storage.length - reply), false))
        }
        if let pending {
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
        transcript.bubbles.append((NSRange(location: lastQuestion, length: text.length - lastQuestion), true))
    }

    private func addSpeaker(_ name: String, user: Bool, to text: NSTextStorage) -> Int {
        if text.length > 0 { text.append(NSAttributedString(string: "\n", attributes: Self.body)) }
        let start = text.length
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = start == 0 ? 0 : (user ? 34 : 28)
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
    private static let code = body.merging([.font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)]) {
        _, new in new
    }

    /// Style headings, bullets, emphasis and literal code. Unknown syntax stays
    /// visible and large responses can be read immediately as plain text.
    private static func answer(_ turn: AssistantConversation.Turn, index: Int) -> NSAttributedString {
        // Mark only verified UTF-16 ranges, before removing any Markdown delimiters.
        // An identical number elsewhere in the answer is always ordinary text.
        let source = turn.answer
        let original = NSMutableAttributedString(string: source, attributes: body)
        for evidence in turn.evidence {
            let range = evidence.markerRange
            guard evidence.number > 0, range.location >= 0, range.length > 0,
                range.location <= original.length - range.length,
                (source as NSString).substring(with: range) == "[\(evidence.number)]"
            else { continue }
            let tooltip = assistantString("Show source") + " · " + evidence.quote
            original.addAttributes(
                [
                    .link: Citation(turn: index, number: evidence.number), .toolTip: tooltip,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                ], range: range)
        }
        guard source.utf8.count <= 64 * 1024,
            source.contains("**") || source.contains("`") || source.contains("#") || source.contains("- ")
                || source.contains("* "),
            source.lazy.filter({ $0 == "`" || $0 == "*" }).prefix(512).count < 512
        else {
            return original
        }
        let result = NSMutableAttributedString()
        func append(_ fragment: Substring, attributes: Attributes = [:]) {
            let range = NSRange(fragment.startIndex..<fragment.endIndex, in: source)
            let start = result.length
            result.append(original.attributedSubstring(from: range))
            if !attributes.isEmpty {
                result.addAttributes(attributes, range: NSRange(location: start, length: range.length))
            }
        }
        var start = source.startIndex
        for match in source.matches(
            of:
                #/(?m)^```[^\r\n]*\R([\s\S]*?)^```\h*$|`([^`\r\n]+)`|\*\*([^*\r\n]+)\*\*|^[#]{1,6}\h+([^\r\n]+)|^([-*])\h+(?=\S)/#
        ) {
            append(source[start..<match.range.lowerBound])
            var attributes = body
            let value: Substring
            if var block = match.1 {
                attributes = code
                if block.last?.isNewline == true { block = block.dropLast() }
                value = block
            } else if let inline = match.2 {
                attributes = code
                attributes[.backgroundColor] = NSColor.quaternaryLabelColor
                value = inline
            } else if let bold = match.3 {
                attributes[.font] = NSFont.systemFont(ofSize: 14, weight: .semibold)
                value = bold
            } else if let title = match.4 {
                attributes[.font] = NSFont.systemFont(ofSize: 16, weight: .semibold)
                value =
                    title.hasPrefix("**") && title.hasSuffix("**") && title.count > 4
                    ? title.dropFirst(2).dropLast(2) : title
            } else if match.5 != nil {
                result.append(NSAttributedString(string: "• ", attributes: body))
                start = match.range.upperBound
                continue
            } else {
                continue
            }
            append(value, attributes: attributes)
            start = match.range.upperBound
        }
        append(source[start...])
        return result
    }
}
