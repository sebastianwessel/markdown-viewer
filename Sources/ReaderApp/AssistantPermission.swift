#if !APP_STORE
    import AppKit
    import CryptoKit

    /// A remembered grant follows one file across edits, including atomic saves
    /// that replace the file's inode. It never follows a rename to a new path.
    @MainActor
    struct AssistantPermission {
        private let provider: AssistantProvider
        private let defaults: UserDefaults
        private let key: String?

        init(document: URL, provider: AssistantProvider, defaults: UserDefaults) {
            self.provider = provider
            self.defaults = defaults
            guard document.isFileURL, !document.hasDirectoryPath, !document.path.isEmpty else {
                key = nil
                return
            }
            let digest = SHA256.hash(data: Data(document.standardizedFileURL.path.utf8))
            key = "AssistantPermission." + provider.rawValue + "." + Data(digest).base64EncodedString()
        }

        var isRemembered: Bool {
            guard let key else { return false }
            return defaults.bool(forKey: key)
        }

        var forgetTitle: String {
            Self.localized("Forget permission for %@").replacingOccurrences(of: "%@", with: provider.title)
        }

        var forgottenMessage: String {
            Self.localized("You’ll be asked before sending to %@ again.").replacingOccurrences(
                of: "%@", with: provider.title)
        }

        func forget() {
            if let key { defaults.removeObject(forKey: key) }
        }

        /// Called only after an affirmative response and after the reader
        /// revalidates the provider, file snapshot and exact preview.
        func rememberIfRequested(in alert: NSAlert) {
            guard let key, let accessory = alert.accessoryView as? Options, accessory.key == key,
                accessory.remember.state == .on
            else { return }
            defaults.set(true, forKey: key)
        }

        func alert(context: String, prompt: String) -> NSAlert {
            let alert = NSAlert()
            let destination = provider == .claude ? "Anthropic" : "OpenAI"
            alert.messageText = assistantString("Share this chat with %@?").replacingOccurrences(
                of: "%@", with: destination)
            let size = ByteCountFormatter.string(fromByteCount: Int64(prompt.utf8.count), countStyle: .file)
            alert.informativeText = [
                provider.title + " · " + context + " · " + size,
                assistantString(
                    "Each time you send, this assistant receives your question, the selected context and recent messages in this chat, including any personal data. Your organization may route or log requests."
                ),
                assistantString("Retention and charges depend on your account. You cannot recall a sent prompt."),
            ].joined(separator: "\n\n")
            alert.addButton(withTitle: assistantString("Send and Allow This Chat")).keyEquivalent = ""
            alert.addButton(withTitle: assistantString("Cancel")).keyEquivalent = "\u{1b}"
            alert.accessoryView = Options(key: key, provider: provider)
            return alert
        }

        private static func localized(_ key: String) -> String {
            let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
            return bundle.localizedString(forKey: key, value: nil, table: "AssistantPermission")
        }

        private final class Options: NSView {
            let key: String?
            let remember: NSButton
            private let provider: AssistantProvider

            init(key: String?, provider: AssistantProvider) {
                self.key = key
                self.provider = provider
                remember = NSButton(
                    checkboxWithTitle: localized("Remember for this document"), target: nil, action: nil)
                remember.identifier = NSUserInterfaceItemIdentifier("rememberDocument")
                remember.state = .off
                remember.sizeToFit()
                let description = localized(
                    "Also covers future edits and Git versions you send to %@. You can forget this permission in the chat."
                ).replacingOccurrences(of: "%@", with: provider.title)
                let detail = NSTextField(wrappingLabelWithString: description)
                detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                detail.textColor = .secondaryLabelColor
                let privacy = NSButton(title: assistantString("Data use…"), target: nil, action: #selector(openDataUse))
                privacy.controlSize = .small
                privacy.sizeToFit()
                let width = max(284, remember.frame.width, privacy.frame.width)
                let indent: CGFloat = 20
                detail.preferredMaxLayoutWidth = width - indent
                detail.frame = NSRect(
                    x: indent, y: privacy.frame.height + 8, width: width - indent,
                    height: ceil(detail.fittingSize.height))
                remember.setFrameOrigin(NSPoint(x: 0, y: detail.frame.maxY + 4))
                super.init(
                    frame: NSRect(
                        x: 0, y: 0, width: width, height: key == nil ? privacy.frame.height : remember.frame.maxY))
                if key != nil {
                    remember.setAccessibilityHelp(description)
                    addSubview(remember)
                    addSubview(detail)
                }
                privacy.target = self
                addSubview(privacy)
            }

            required init?(coder: NSCoder) { nil }

            @objc private func openDataUse() {
                let path =
                    provider == .claude
                    ? "https://code.claude.com/docs/en/data-usage" : "https://openai.com/policies/privacy-policy/"
                if let url = URL(string: path) { NSWorkspace.shared.open(url) }
            }
        }
    }
#endif
