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
        if large {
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
        style.apply(
            to: self, selection: selectedRange(), live: live, textSize: textSize,
            pendingClosingMarker: pendingClosingMarker)
    }

    func validate(_ command: MarkdownWritingChooser.Command, for item: NSMenuItem) -> Bool {
        lazy var input = MarkdownWritingInput(source: self.string, selection: self.selectedRange())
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
        _ kind: MarkdownInsertController.Kind, in window: NSWindow, replacing trigger: NSRange?,
        stillCurrent: @escaping () -> Bool
    ) {
        let input = MarkdownWritingInput(source: string, selection: selectedRange())
        let range = trigger ?? input.trimmed(input.enclosingObject(kind) ?? input.selection)
        let text = string as NSString
        let selection = trigger == nil ? text.substring(with: range) : ""
        MarkdownInsertController.present(kind, in: window, url: documentURL, selection: selection) {
            [weak self] value in
            guard let self, self.window === window, isEditable, !hasMarkedText(), stillCurrent(),
                string.utf8.elementsEqual((text as String).utf8)
            else { return }
            var markdown = value
            var start = range.location
            switch kind {
            case .table, .mermaid:
                if range.location > 0, text.character(at: range.location - 1) != 10 {
                    markdown = "\n\n" + markdown
                    start += 2
                }
                if range.upperBound < text.length {
                    if text.character(at: range.upperBound) != 10 { markdown += "\n\n" }
                } else if selection.isEmpty {
                    markdown += "\n"
                }
            default: break
            }
            window.makeFirstResponder(self)
            if insertLiteral(markdown, replacing: range), kind == .table, live {
                MarkdownWritingTable.focusEmptyTable(in: self, at: start)
            }
        }
    }

}
