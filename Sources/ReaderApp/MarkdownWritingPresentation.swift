import AppKit
import ReaderRendering

/// All Markdown fields use the document editor’s style, slash commands, insert
/// sheets and large-input fallback. No rendering pass replaces the text buffer.
extension MarkdownWritingTextView {
    func configureWriting() {
        importsGraphics = false
        usesFindBar = true
        usesAdaptiveColorMappingForDarkAppearance = false
        writingToolsBehavior = .limited
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        textContainer?.lineFragmentPadding = 0
        backgroundColor = .textBackgroundColor
    }

    func resizeWritingTables() {
        style.resizeTables(in: self)
        blockPreviews.update(in: self)
    }

    func applyWritingStyle(_ textSize: ReaderTextSize) {
        guard !hasMarkedText(), !styling else { return }
        styling = true
        defer { styling = false }
        // Avoid reparsing book-sized documents on a keystroke.
        let large = (textStorage?.length ?? 0) > MarkdownWritingStyle.liveCharacterLimit
        let changingMode = large != largeDocument
        if changingMode {
            largeDocument = large
            style = MarkdownWritingStyle()
        }
        defer { updateProperties() }
        if large {
            blockPreviews.clear()
            let font = NSFont.monospacedSystemFont(ofSize: CGFloat(textSize.rawValue), weight: .regular)
            if changingMode || self.font != font || typingAttributes[.font] as? NSFont != font {
                if changingMode {
                    let range = NSRange(location: 0, length: textStorage?.length ?? 0)
                    textStorage?.setAttributes(
                        [.font: font, .foregroundColor: NSColor.labelColor], range: range)
                }
                self.font = font
                textColor = .labelColor
                typingAttributes = [.font: font, .foregroundColor: NSColor.labelColor]
            }
            return
        }
        style.foldsHeader = propertiesButton != nil
        style.imageDirectory = documentURL?.deletingLastPathComponent()
        style.loadedImage = { [weak self] url in
            guard let self, let documentURL else { return nil }
            return mediaReader?.loadedImage(for: url, in: documentURL)
        }
        style.imageSyntaxLength = { source in
            var rest = source[...]
            guard MarkdownInsertLink.consume(&rest, image: true) != nil else { return nil }
            return source[..<rest.startIndex].utf16.count
        }
        style.apply(
            to: self, selection: selectedRange(), live: live, textSize: textSize,
            pendingClosingMarker: pendingClosingMarker)
        blockPreviews.update(in: self, reparse: style.restyled != nil)
    }

    func validate(_ command: MarkdownWritingChooser.Command, for item: NSMenuItem) -> Bool {
        lazy var input = validationInput
        switch command {
        case .format(let style) where style == .details || style == .divider || style == .footnote:
            return input.canInsertExtra(style, replacingCommand: false)
        case .format(.alert(let kind)):
            let context = input.alertContext
            item.state = context?.kind == kind ? .on : .off
            return context != nil
        case .format(.alertQuote), .format(.alertPlain):
            return input.alertContext?.kind != nil
        default: return true
        }
    }

    func presentInsert(
        _ requested: MarkdownInsertController.Kind, in window: NSWindow, replacing trigger: NSRange?,
        stillCurrent: @escaping () -> Bool
    ) {
        let input = MarkdownWritingInput(source: string, selection: selectedRange())
        let text = string as NSString
        let block = requested == .mermaid || requested == .codeBlock
        let target = block ? blockPreviews.target(at: trigger ?? input.selection) : nil
        let kind = target?.kind ?? requested
        let existing: NSRange?
        if let trigger, kind == .image || kind == .link, trigger.upperBound <= text.length,
            MarkdownInsertLink.selected(text.substring(with: trigger), image: kind == .image) != nil
        {
            existing = trigger
        } else {
            existing = target?.range ?? (trigger == nil ? input.enclosingObject(kind) : nil)
        }
        if block, existing == nil, input.insideFence { return }
        let range = existing ?? trigger ?? input.trimmed(input.selection)
        guard range.upperBound <= text.length else { return }
        let selected = text.substring(with: range)
        let fromCommand = trigger != nil && existing == nil && (kind != .codeBlock || trigger != input.selection)
        let selection = fromCommand ? "" : selected
        MarkdownInsertController.present(kind, in: window, url: documentURL, selection: selection) {
            [weak self] value in
            guard let self, self.window === window, isEditable, !hasMarkedText(), stillCurrent(),
                string.utf8.elementsEqual((text as String).utf8)
            else { return }
            var markdown = value
            var start = range.location
            switch kind {
            case .table, .mermaid, .codeBlock:
                guard existing == nil else { break }
                if block, input.newline != "\n" {
                    markdown = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                        .joined(separator: input.newline)
                }
                let gaps = input.blockGaps(around: range)
                markdown = gaps.before + markdown + gaps.after
                start += gaps.before.utf16.count
                if range.upperBound == text.length, selection.isEmpty { markdown += input.newline }
            default: break
            }
            window.makeFirstResponder(self)
            guard !markdown.utf8.elementsEqual(selected.utf8) else { return }
            if insertLiteral(markdown, replacing: range), kind == .table, live {
                MarkdownWritingTable.focusEmptyTable(in: self, at: start)
            }
        }
    }

}
