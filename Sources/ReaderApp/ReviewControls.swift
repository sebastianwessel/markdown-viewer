import AppKit

extension NSProgressIndicator {
    static func smallSpinner() -> NSProgressIndicator {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        return spinner
    }

    func indicate(_ activity: String?) {
        isHidden = activity == nil
        setAccessibilityLabel(activity)
        if activity == nil { stopAnimation(nil) } else { startAnimation(nil) }
    }
}

extension NSAlert {
    /// Keep Escape available and never let Return discard a draft or delete a review.
    static func reviewConfirmation(
        _ title: String, detail: String, action: String, cancel: String = reviewString("Cancel")
    ) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: cancel)
        alert.addButton(withTitle: action).hasDestructiveAction = true
        alert.layout()
        alert.window.defaultButtonCell = nil
        alert.buttons[0].keyEquivalent = "\u{1b}"
        alert.buttons[1].keyEquivalent = ""
        return alert
    }
}

extension NSTextView {
    func allowsFindAction(_ item: NSMenuItem) -> Bool {
        switch NSTextFinder.Action(rawValue: item.tag) {
        case .showReplaceInterface: return isEditable
        case .setSearchString: return selectedRange().length > 0
        case .showFindInterface, .nextMatch, .previousMatch: return true
        default: return false
        }
    }
}
