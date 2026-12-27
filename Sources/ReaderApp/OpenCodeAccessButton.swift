#if !APP_STORE
    import AppKit

    @MainActor
    final class OpenCodeAccessButton: NSButton, NSTextFieldDelegate {
        private let permission: AssistantPermission
        private weak var alert: NSAlert?

        init(permission: AssistantPermission) {
            self.permission = permission
            super.init(frame: .zero)
            target = self
            action = #selector(changeKey)
            bezelStyle = .push
            refresh()
        }

        required init?(coder: NSCoder) { nil }

        func refresh() {
            title = openCodeString(OpenCodeSession.shared.installation == nil ? "add" : "remove")
            setAccessibilityHelp(openCodeString("cost"))
            invalidateIntrinsicContentSize()
        }

        @objc private func changeKey() {
            guard let window, window.attachedSheet == nil else { return }
            if OpenCodeSession.shared.installation != nil {
                OpenCodeSession.shared.disconnect()
                changed()
                return
            }
            let sheet = NSAlert()
            sheet.messageText = permission.provider.title
            sheet.informativeText = openCodeString("cost") + "\n\n" + openCodeString("help")
            sheet.addButton(withTitle: openCodeString("use")).isEnabled = false
            sheet.addButton(withTitle: assistantString("Cancel")).keyEquivalent = "\u{1b}"
            let key = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            key.placeholderString = openCodeString("key")
            key.setAccessibilityLabel(openCodeString("key"))
            key.baseWritingDirection = .leftToRight
            key.delegate = self
            sheet.accessoryView = key
            sheet.window.initialFirstResponder = key
            alert = sheet
            sheet.beginSheetModal(for: window) { [weak self] response in
                defer { key.stringValue = "" }
                guard let self, response == .alertFirstButtonReturn, OpenCodeSession.shared.installation == nil,
                    OpenCodeSession.shared.connect(key.stringValue)
                else { return }
                self.changed()
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSecureTextField else { return }
            alert?.buttons.first?.isEnabled = OpenCodeSession.accepts(field.stringValue)
        }

        private func changed() {
            if permission.mode.allowsRoutineRequests { permission.mode = .ask }
            refresh()
            NotificationCenter.default.post(name: .openCodeSessionChanged, object: nil)
        }
    }
#endif
