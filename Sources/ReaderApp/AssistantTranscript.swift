import AppKit
import ReaderRendering
import SwiftUI

private let suggestionHeading = NSAttributedString.Key("SuggestionHeading")

/// Non-URL values keep clicks inside the transcript, even for text that looks like a link.
private final class Citation: NSObject, NSCopying {
    let turn: Int
    let number: Int
    let file: String?

    init(turn: Int, number: Int, file: String? = nil) {
        self.turn = turn
        self.number = number
        self.file = file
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
            attributes: [.link: self, .paragraphStyle: spacing, .font: NSFont.systemFont(ofSize: 14, weight: .medium)])
    }
}

// TextKit 2 otherwise reserves a 1 pt placeholder for an attachment
// without an image, clipping the native activity indicator.
private final class WaitingAttachment: NSTextAttachment {
    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: NSTextLocation,
        textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        bounds
    }
}

@MainActor
private final class TranscriptTextView: NSTextView {
    private(set) var controller: NSHostingController<TranscriptEvidenceView>?
    var widget: NSView? { controller?.view }
    var attachmentOffset: Int? { didSet { needsLayout = true } }
    let progress = NSProgressIndicator.spinner(size: .regular)
    // Source disclosures can change the length of any earlier message.
    var replyTailLength = 0 { didSet { needsLayout = true } }

    func display(_ pages: EvidencePages?, prepare: EvidenceAction? = nil) {
        guard let pages else {
            widget?.removeFromSuperview()
            controller = nil
            attachmentOffset = nil
            return
        }
        let content = TranscriptEvidenceView(pages: pages, prepare: prepare)
        if let controller {
            controller.rootView = content
        } else {
            let controller = NSHostingController(rootView: content)
            controller.sizingOptions = []
            let host = controller.view
            host.identifier = .init("ExploreEvidenceWidget")
            host.isHidden = true
            addSubview(host)
            host.setAccessibilityParent(enclosingScrollView)
            self.controller = controller
        }
    }

    override func layout() {
        super.layout()
        positionAttachments()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        positionAttachments()
    }

    override func scrollToEndOfDocument(_ sender: Any?) {
        super.scrollToEndOfDocument(sender)
        // TextKit can consider the last attachment visible underneath the
        // floating composer, especially when a short answer just fits.
        guard let scroll = enclosingScrollView, scroll.contentInsets.bottom > 0 else { return }
        let clip = scroll.contentView
        let end = bounds.maxY - clip.bounds.height + scroll.contentInsets.bottom
        guard end > clip.bounds.minY else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: end))
        scroll.reflectScrolledClipView(clip)
    }

    /// A verified suggestion can replace a shorter comparison after the reply
    /// has settled. Expose a partially visible final card once, without
    /// jumping to the end of a long reply or following subsequent scrolling.
    func revealFinalCard() {
        guard let widget, let offset = attachmentOffset, offset + 1 == textStorage?.length,
            selectedRange().length == 0, let scroll = enclosingScrollView, scroll.contentInsets.bottom > 0
        else { return }
        // TextKit's scroll-to-end can use an estimated height. Let the text
        // view finish laying out its attachment before measuring the overlap.
        layoutSubtreeIfNeeded()
        positionAttachments()
        let clip = scroll.contentView
        let bottom = clip.bounds.maxY - scroll.contentInsets.bottom
        guard !widget.isHidden, widget.frame.minY >= clip.bounds.minY,
            widget.frame.minY < bottom, widget.frame.maxY > bottom
        else { return }
        let shift = min(widget.frame.minY - clip.bounds.minY, widget.frame.maxY - bottom + textContainerInset.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + shift))
        scroll.reflectScrolledClipView(clip)
    }

    private func positionAttachments() {
        if let widget {
            let frame = attachmentFrame(at: attachmentOffset)
            if widget.frame != frame { widget.frame = frame }
            widget.isHidden = frame.isEmpty
        }
        if progress.superview === self, let storage = textStorage, storage.length > replyTailLength {
            let frame = attachmentFrame(at: storage.length - replyTailLength - 1)
            if progress.frame != frame { progress.frame = frame }
        }
    }

    private func attachmentFrame(at offset: Int?) -> NSRect {
        guard let offset, let layout = textLayoutManager, let content = layout.textContentManager,
            let location = content.location(content.documentRange.location, offsetBy: offset),
            let fragment = layout.textLayoutFragment(for: location)
        else { return .zero }
        let origin = textContainerOrigin
        let box = fragment.layoutFragmentFrame
        return fragment.frameForTextAttachment(at: location)
            .offsetBy(dx: origin.x + box.minX, dy: origin.y + box.minY)
    }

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
        storage.enumerateAttribute(suggestionHeading, in: visible) { token, range, _ in
            guard token != nil else { return }
            segments(NSRange(location: range.location, length: 1)) { box in
                let width = max(0, bounds.width - 2 * origin.x)
                let y = box.minY.rounded() - 8
                NSColor.separatorColor.setFill()
                NSRect(x: origin.x, y: y, width: width, height: 1).fill()
                NSColor.controlAccentColor.setFill()
                let x = userInterfaceLayoutDirection == .rightToLeft ? origin.x + width - 32 : origin.x
                NSRect(x: x, y: y - 1, width: 32, height: 3).fill()
            }
        }
    }
}

/// Provider replies and shared content remain inert selectable text. Only
/// the app can add a verified local action or a source disclosure.
@MainActor
final class AssistantTranscript: NSScrollView, NSTextViewDelegate, NSMenuItemValidation {
    private let transcript = TranscriptTextView(usingTextLayoutManager: true)
    var textView: NSTextView { transcript }
    var progress: NSProgressIndicator { transcript.progress }
    var onCitation: ((Int, Int) -> Void)?
    var previewsCitations = false
    private(set) var citationPreview: NSPopover?

    // NSTextView exposes its attributed string as one accessibility element.
    // Keep the embedded controls reachable alongside it, like reader media.
    override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        for accessory in [transcript.widget, progress] {
            if let accessory, accessory.superview === transcript, !accessory.isHidden,
                !children.contains(where: { $0 as AnyObject === accessory })
            {
                children.append(accessory)
            }
        }
        return children
    }

    private struct Thread: Equatable {
        let previous: [AssistantConversation.Turn]
        let turns: [AssistantConversation.Turn]
        let provider: String
        let pending: String?
        let revision: Data?
        let stale: Bool
        var hasCurrent: Bool { pending != nil || !turns.isEmpty }
    }

    private var thread: Thread?
    private var lastQuestion = 0
    private var reveal: (question: Int, reply: Int)?
    // The pending question and streamed text always occupy the tail. Earlier
    // disclosures and evidence cards can reflow without changing these lengths.
    private struct PendingMessage {
        var questionLength = 0
        var previewLength = 0
        var preview = ""
        /// Compare against the rendering, never the storage. AppKit substitutes
        /// fonts there, which would make unchanged text look different.
        var rendered = NSAttributedString()
    }

    private var pendingMessage = PendingMessage()
    private let inset: CGFloat = 16
    private var evidence: EvidencePages?
    private var citedEnd: Int?
    private var evidenceRange: NSRange?
    private var prepare: EvidenceAction?

    func offerPreparation(_ enabled: Bool, perform: @escaping () -> Void) {
        guard enabled != (prepare != nil) else { return }
        prepare =
            enabled
            ? EvidenceAction(title: assistantDecisionString("prepare"), symbol: "square.and.pencil", perform: perform)
            : nil
        refreshEvidence()
    }

    var offersPreparation: Bool {
        prepare != nil && evidenceRange != nil && evidence?.fixAction == nil
    }

    /// Render only the latest verified reply's local affordance. A streaming
    /// answer has no citations yet and cannot displace an earlier one.
    func setEvidence(_ pages: EvidencePages?) {
        let old = evidence
        if old?.decision !== pages?.decision {
            old?.decision?.onDispositionChange = nil
            pages?.decision?.onDispositionChange = { [weak self] in self?.refreshEvidence() }
        }
        evidence = pages
        if let old, let pages, evidenceRange != nil, old.sameInlineText(as: pages) {
            transcript.display(pages, prepare: prepare)
            return
        }
        refreshEvidence()
    }

    private func refreshEvidence() {
        guard let storage = transcript.textStorage, evidenceRange != nil || citedEnd != nil else { return }
        let prior = documentVisibleRect.origin
        let followingEnd = contentView.bounds.maxY - contentInsets.bottom + 8 >= textView.bounds.maxY
        storage.beginEditing()
        removeEvidence(from: storage)
        insertEvidence(in: storage)
        storage.endEditing()
        if followingEnd, let evidenceRange, NSMaxRange(evidenceRange) == storage.length,
            textView.selectedRange().length == 0
        {
            textView.scrollToEndOfDocument(nil)
        } else {
            textView.scroll(prior)
        }
        transcript.revealFinalCard()
    }

    private func shiftOffsets(after start: Int, by delta: Int) {
        if lastQuestion > start { lastQuestion += delta }
        if let target = reveal {
            if target.question > start { reveal?.question += delta }
            if target.reply > start { reveal?.reply += delta }
        }
        if let citedEnd, citedEnd > start { self.citedEnd = citedEnd + delta }
        if var range = evidenceRange, range.location > start {
            range.location += delta
            evidenceRange = range
            transcript.attachmentOffset = NSMaxRange(range) - 1
        }
    }

    private func removeEvidence(from storage: NSTextStorage) {
        guard let range = evidenceRange else { return }
        evidenceRange = nil
        transcript.display(nil)
        storage.deleteCharacters(in: range)
        shiftOffsets(after: range.location, by: -range.length)
    }

    private func insertEvidence(in storage: NSTextStorage) {
        guard evidenceRange == nil, let pages = evidence, thread?.stale == false, let index = citedEnd else { return }
        let content = NSMutableAttributedString(string: "\n", attributes: Self.body)
        // Keep the before/after pair outside provider prose and inside the
        // same searchable text flow. Signs and labels work without color.
        if let fix = pages.fix, pages.decision?.declined != true {
            let heading = NSMutableParagraphStyle()
            heading.paragraphSpacingBefore = 18
            heading.paragraphSpacing = 4
            content.append(
                NSAttributedString(
                    string: suggestionString("heading") + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                        .foregroundColor: NSColor.labelColor, .paragraphStyle: heading, suggestionHeading: true,
                    ]))
            var detail = Self.body
            detail[.font] = NSFont.systemFont(ofSize: 13)
            detail[.foregroundColor] = NSColor.secondaryLabelColor
            if let decision = pages.decision, !decision.destination.isReview {
                content.append(NSAttributedString(string: suggestionString("draft") + "\n", attributes: detail))
            } else {
                content.append(NSAttributedString(string: knowledgeFixString("check") + "\n", attributes: detail))
            }
            let passageLabel = NSMutableParagraphStyle()
            passageLabel.paragraphSpacingBefore = 8
            passageLabel.paragraphSpacing = 3
            func passage(_ quote: String, added: Bool) {
                let title = (added ? "+ " : "− ") + suggestionString(added ? "after" : "before")
                content.append(
                    NSAttributedString(
                        string: title + "\n",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: passageLabel,
                        ]))
                var attributes = Self.body
                let color = added ? NSColor.systemGreen : NSColor.systemRed
                attributes[.backgroundColor] = color.withAlphaComponent(0.13)
                content.append(NSAttributedString(string: quote + "\n", attributes: attributes))
            }
            passage(fix.source.quote, added: false)
            passage(fix.replacement, added: true)
        }
        transcript.display(pages, prepare: prepare)
        let attachment = TranscriptEvidence(controller: transcript.controller)
        content.append(NSAttributedString(attachment: attachment))
        storage.insert(content, at: index)
        shiftOffsets(after: index, by: content.length)
        evidenceRange = NSRange(location: index, length: content.length)
        transcript.attachmentOffset = index + content.length - 1
    }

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
            if !preview(citation, at: span) { onCitation?(citation.turn, citation.number) }
        } else if let sources = link as? SourceDisclosure, current === sources {
            if sources.expanded { span.length += sources.details.length }
            sources.expanded.toggle()
            let replacement = NSMutableAttributedString(attributedString: sources.label)
            if sources.expanded { replacement.append(sources.details) }
            let delta = replacement.length - span.length
            // Preserve offsets for subsequent turns and an in-flight reply.
            shiftOffsets(after: span.location, by: delta)
            reveal = nil
            let origin = documentVisibleRect.origin
            storage.replaceCharacters(in: span, with: replacement)
            textView.scroll(origin)
        }
        return true
    }

    /// Explore can involve many tabs. A checked quote is readable in place,
    /// while opening its source still goes through the normal revision check.
    private func preview(_ citation: Citation, at span: NSRange) -> Bool {
        guard previewsCitations, let window = textView.window, let thread, !thread.stale,
            thread.turns.indices.contains(citation.turn), let file = citation.file,
            let item = thread.turns[citation.turn].evidence.first(where: { $0.number == citation.number })
        else { return false }
        let frame = window.convertFromScreen(textView.firstRect(forCharacterRange: span, actualRange: nil))
        let rect = textView.convert(frame, from: nil)
        guard rect.intersects(textView.visibleRect) else { return false }
        citationPreview?.close()
        let popover = NSPopover()
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.behavior = .transient
        let view = CitationPreview(file: file, quote: item.quote) { [weak self, weak popover] in
            guard let self, let popover, self.citationPreview === popover, popover.isShown else { return }
            popover.close()
            self.onCitation?(citation.turn, citation.number)
        }
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        citationPreview = popover
        popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
        return true
    }

    func showSharedContent(_ text: String) {
        textView.setAccessibilityLabel(assistantString("Review Shared Content"))
        guard thread != nil || !textView.string.utf8.elementsEqual(text.utf8) else { return }
        citationPreview?.close()
        citationPreview = nil
        thread = nil
        endWaiting()
        transcript.display(nil)
        evidenceRange = nil
        citedEnd = nil
        pendingMessage = PendingMessage()
        reveal = nil
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.body))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
    }

    func show(
        _ turns: [AssistantConversation.Turn], provider: String, pending: String?, project: AssistantProject? = nil,
        stale: Bool = false, previous: [AssistantConversation.Turn] = []
    ) {
        textView.setAccessibilityLabel(assistantString("Conversation"))
        let next = Thread(
            previous: previous, turns: turns, provider: provider, pending: pending,
            revision: project.map { Data($0.revision) }, stale: stale)
        guard next != thread, let storage = textView.textStorage else { return }
        citationPreview?.close()
        citationPreview = nil
        // A stopped request, a corrected question or a finished analysis
        // changes only the pending message. Keep the reader's history intact.
        let preceding = thread?.turns.count ?? 0
        let append =
            thread?.provider == provider && thread?.revision == next.revision && thread?.previous == previous
            && (previous.isEmpty || thread?.hasCurrent == next.hasCurrent) && turns.starts(with: thread?.turns ?? [])
        let answering =
            append && pendingMessage.questionLength > 0
            && turns.dropFirst(preceding).first?.question == thread?.pending
        let readingHistory = append && thread?.pending != nil && browsingEarlierMessages
        let unchangedHistory = append && turns.count == preceding && pending == nil
        let prior = documentVisibleRect.origin
        thread = next
        endWaiting()
        storage.beginEditing()
        let discard = pendingMessage.previewLength + (answering ? 0 : pendingMessage.questionLength)
        if append, discard > 0 {
            storage.deleteCharacters(in: NSRange(location: storage.length - discard, length: discard))
        }
        pendingMessage = PendingMessage()
        if stale || !append { removeEvidence(from: storage) }
        if !append {
            citedEnd = nil
            storage.setAttributedString(NSAttributedString())
            lastQuestion = 0
            if !previous.isEmpty {
                addHistory(next, to: storage)
            }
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
            var cited = false
            if let summary = Self.summary(of: turn) {
                storage.append(Self.answer(summary, index: index))
            } else {
                let answer = Self.answer(turn, index: index, includeSources: !previewsCitations, project: project)
                answer.enumerateAttribute(.link, in: NSRange(location: 0, length: answer.length)) { link, _, stop in
                    if link is Citation {
                        cited = true
                        stop.pointee = true
                    }
                }
                storage.append(answer)
            }
            let notice: String?
            if let coverage = turn.passageCoverage {
                notice = String.localizedStringWithFormat(
                    passageString("citationCoverage"), coverage.cited, coverage.available)
            } else if !turn.uncitedFiles.isEmpty {
                notice = String(format: overviewString("uncitedFiles"), AssistantLanguage.fileList(turn.uncitedFiles))
            } else {
                notice = nil
            }
            if let notice {
                storage.append(
                    NSAttributedString(
                        string: "\n" + notice,
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor,
                            .paragraphStyle: Self.quoteStyle,
                        ]))
            }
            if cited {
                reply -= evidenceRange?.length ?? 0
                removeEvidence(from: storage)
                citedEnd = storage.length
            }
        }
        if let citedEnd, evidenceRange == nil {
            insertEvidence(in: storage)
            if citedEnd < reply { reply += evidenceRange?.length ?? 0 }
        }
        if let pending {
            let start = storage.length
            if pending.isEmpty {
                lastQuestion = start
            } else {
                addQuestion(pending, to: storage)
            }
            pendingMessage.questionLength = storage.length - start
            reply = beginWaiting() ?? lastQuestion
        }
        storage.endEditing()
        transcript.needsDisplay = true
        if !append { textView.setSelectedRange(NSRange(location: 0, length: 0)) }
        if readingHistory || unchangedHistory {
            reveal = nil
            textView.scroll(prior)
        } else {
            reveal = storage.length > 0 ? (lastQuestion, reply) : nil
            revealLatest()
        }
    }

    // Historical replies stay selectable in the same transcript. They have no
    // conversation indices and cannot open a passage in the newer revision.
    private func addHistory(_ thread: Thread, to storage: NSTextStorage) {
        func marker(_ title: String) {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.paragraphSpacingBefore = storage.length == 0 ? 0 : 24
            if storage.length > 0 { storage.append(NSAttributedString(string: "\n", attributes: Self.body)) }
            storage.append(
                NSAttributedString(
                    string: title,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                        .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                    ]))
        }
        marker(timelineString("earlier"))
        for turn in thread.previous {
            if !turn.analysis { addQuestion(turn.question, to: storage) }
            _ = addSpeaker(thread.provider, user: false, to: storage)
            storage.append(Self.answer(Self.summary(of: turn) ?? turn, index: nil))
        }
        storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(0..<storage.length))
        if thread.hasCurrent { marker(summaryString("after")) }
    }

    // Findings and actions live in the review. Show the same short outcome
    // in the current conversation and its read-only history.
    private static func summary(of turn: AssistantConversation.Turn) -> AssistantConversation.Turn? {
        guard turn.analysis || !turn.proposals.isEmpty else { return nil }
        let first = String(turn.answer.prefix { !$0.isNewline })
        let lead = AssistantPreview.prose(first, analysis: true)
        if lead.hasPrefix("• ") || lead.isEmpty {
            return .init(question: "", answer: assistantString("Findings"))
        }
        return .init(question: "", answer: first, evidence: turn.evidence)
    }

    func preview(_ text: String) {
        guard let thread, thread.pending != nil, let storage = textView.textStorage,
            !pendingMessage.preview.utf8.elementsEqual(text.utf8)
        else { return }
        let prior = documentVisibleRect.origin
        let follow =
            !browsingEarlierMessages && textView.selectedRange().length == 0
            && (pendingMessage.preview.isEmpty || documentVisibleRect.maxY + 12 >= textView.bounds.maxY)
        let start = storage.length - pendingMessage.previewLength
        let selected = textView.selectedRange()
        var unchanged = start
        storage.beginEditing()
        if text.isEmpty {
            storage.deleteCharacters(in: NSRange(start..<storage.length))
            pendingMessage.rendered = NSAttributedString()
            _ = beginWaiting()
        } else {
            if pendingMessage.preview.isEmpty {
                storage.deleteCharacters(in: NSRange(start..<storage.length))
                _ = beginWaiting(streaming: true)
            }
            let next = AssistantMarkdown.render(
                NSAttributedString(string: text, attributes: Self.body), size: Self.textSize)
            let shared = Self.commonPrefix(pendingMessage.rendered, next)
            unchanged = storage.length - pendingMessage.rendered.length + shared
            storage.replaceCharacters(
                in: NSRange(unchanged..<storage.length),
                with: next.attributedSubstring(from: NSRange(shared..<next.length)))
            pendingMessage.rendered = next
            transcript.replyTailLength = next.length + 1  // Newline between the speaker and the streamed text.
        }
        pendingMessage.previewLength = storage.length - start
        pendingMessage.preview = text
        storage.endEditing()
        reveal = nil
        if follow {
            textView.scrollToEndOfDocument(nil)
        } else {
            if NSMaxRange(selected) <= unchanged { textView.setSelectedRange(selected) }
            textView.scroll(prior)
        }
    }

    /// Never split a character. A joined emoji or an accent can arrive later.
    private static func commonPrefix(_ old: NSAttributedString, _ new: NSAttributedString) -> Int {
        let before = old.string as NSString
        let after = new.string as NSString
        let limit = before.commonPrefix(with: new.string, options: .literal).utf16.count
        var end = 0
        while end < limit {
            var left = NSRange()
            var right = NSRange()
            let style = old.attributes(at: end, effectiveRange: &left) as NSDictionary
            guard style.isEqual(to: new.attributes(at: end, effectiveRange: &right)) else { break }
            end = min(limit, NSMaxRange(left), NSMaxRange(right))
        }
        for text in [before, after] where end > 0 && end < text.length {
            end = min(end, text.rangeOfComposedCharacterSequence(at: end).location)
        }
        return end
    }

    private func addQuestion(_ question: String, to text: NSTextStorage) {
        lastQuestion = addSpeaker(assistantString("You"), user: true, to: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.alignment = userInterfaceLayoutDirection == .rightToLeft ? .left : .right
        paragraph.firstLineHeadIndent = 22
        paragraph.headIndent = 22
        var style = Self.body
        style[.paragraphStyle] = paragraph
        text.append(NSAttributedString(string: question, attributes: style))
    }

    // The spacer only reserves room. Every transcript owns its own native
    // indicator, independent of the provider, operation and streaming format.
    private static let replySpacer: NSAttributedString = {
        let spacer = WaitingAttachment()
        let size = NSProgressIndicator.spinner(size: .regular).intrinsicContentSize
        let center = NSFont.systemFont(ofSize: 14, weight: .semibold).capHeight / 2
        spacer.bounds = NSRect(origin: NSPoint(x: 0, y: (center - size.height / 2).rounded()), size: size)
        return NSAttributedString(attachment: spacer)
    }()

    private func beginWaiting(streaming: Bool = false) -> Int? {
        guard let thread, !thread.stale, thread.pending != nil, let storage = transcript.textStorage else { return nil }
        let start = storage.length
        let label = streaming ? thread.provider + " · " + overviewString("streaming") : thread.provider
        let row = addSpeaker(label, user: false, to: storage, waiting: true)
        storage.append(Self.replySpacer)
        if streaming { storage.append(NSAttributedString(string: "\n", attributes: Self.body)) }
        pendingMessage.previewLength = storage.length - start
        transcript.replyTailLength = 0
        if progress.superview !== transcript {
            transcript.addSubview(progress)
            progress.setAccessibilityParent(self)
            progress.indicate(assistantString("Waiting for a reply…"))
        }
        return row
    }

    private func endWaiting() {
        guard progress.superview === transcript else { return }
        progress.indicate(nil)
        progress.removeFromSuperview()
        progress.setAccessibilityParent(nil)
    }

    private func addSpeaker(_ name: String, user: Bool, to text: NSTextStorage, waiting: Bool = false) -> Int {
        if text.length > 0 { text.append(NSAttributedString(string: "\n", attributes: Self.body)) }
        let start = text.length
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = start == 0 ? 0 : (user ? 24 : 14)
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        style.alignment = (user != rtl) ? .right : .left
        style.paragraphSpacing = 4
        text.append(
            NSAttributedString(
                string: name + (waiting ? "\u{a0}" : "\n"),
                attributes: [
                    .paragraphStyle: style, .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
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
        transcript.revealFinalCard()
    }

    private typealias Attributes = [NSAttributedString.Key: Any]
    private static let textSize: CGFloat = 16
    private static let body: Attributes = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 2
        return [
            .font: NSFont.systemFont(ofSize: textSize), .paragraphStyle: paragraph, .foregroundColor: NSColor.textColor,
        ]
    }()
    private static let quoteStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 8
        style.lineSpacing = 2
        return style
    }()
    private static func answer(
        _ turn: AssistantConversation.Turn, index: Int?, includeSources: Bool = false, project: AssistantProject? = nil
    ) -> NSAttributedString {
        // Mark only verified UTF-16 ranges, before removing any Markdown delimiters.
        // An identical number elsewhere in the answer is always ordinary text.
        let source = turn.answer
        let original = NSMutableAttributedString(string: source, attributes: body)
        let details = NSMutableAttributedString()
        var oldMarkers = IndexSet()
        for evidence in turn.evidence {
            let range = evidence.markerRange
            guard evidence.number > 0, range.location >= 0, range.length > 0,
                range.location <= original.length - range.length,
                (source as NSString).substring(with: range) == "[\(evidence.number)]"
            else { continue }
            guard let index else {
                oldMarkers.insert(integersIn: range.location..<NSMaxRange(range))
                continue
            }
            let file = project?.sourceFile(for: evidence)
            if project != nil && file == nil { continue }
            let tooltip = assistantString("Show source") + " · " + evidence.quote
            original.addAttributes(
                [
                    .link: Citation(
                        turn: index, number: evidence.number, file: file.flatMap { project?.displayName($0) }),
                    .toolTip: tooltip,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold),
                ], range: range)
            guard includeSources else { continue }
            let name = file.flatMap { project?.displayName($0) } ?? ""
            let link = Citation(turn: index, number: evidence.number)
            details.append(NSAttributedString(string: "\n", attributes: body))
            details.append(
                NSAttributedString(
                    string: "[\(evidence.number)]" + (name.isEmpty ? "" : " " + name),
                    attributes: [.link: link, .toolTip: tooltip, .font: NSFont.systemFont(ofSize: 14, weight: .medium)])
            )
            // Quoted Markdown is literal. In particular it cannot mint a second link.
            details.append(
                NSAttributedString(
                    string: (name.isEmpty ? "  " : "\n") + evidence.quote,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: Self.quoteStyle,
                    ]))
        }
        for range in oldMarkers.rangeView.reversed() { original.deleteCharacters(in: NSRange(range)) }
        let answer = NSMutableAttributedString()
        // Insert outside the Markdown so a generated link or emphasis can’t
        // change the notice or invalidate verified marker offsets.
        if !turn.historicalCitations.isEmpty {
            let notice: String
            if turn.historicalCitations.count == turn.evidence.count {
                notice = passageString("historicalOnly")
            } else {
                let numbers = turn.historicalCitations.sorted().map { "[\($0)]" }.joined(separator: " ")
                notice = String(format: passageString("historicalCitations"), index == nil ? "" : " " + numbers)
            }
            answer.append(
                NSAttributedString(
                    string: notice + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                        .foregroundColor: NSColor.labelColor, .paragraphStyle: Self.quoteStyle,
                    ]))
        }
        answer.append(AssistantMarkdown.render(original, size: textSize))
        if details.length > 0 {
            answer.append(NSAttributedString(string: "\n", attributes: body))
            answer.append(SourceDisclosure(details).label)
        }
        return answer
    }
}

private struct CitationPreview: View {
    let file: String
    let quote: String
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(file, systemImage: "doc.text").font(.headline).lineLimit(2).truncationMode(.middle)
            ReaderPopoverScroll(limit: 220) {
                Text(verbatim: quote).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(assistantString("Show source"), action: open).keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 320)
    }
}
