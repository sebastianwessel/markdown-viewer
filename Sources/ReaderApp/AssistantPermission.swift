#if !APP_STORE
    import AppKit

    /// A sharing choice applies to exactly one provider, across all reader windows.
    /// No file path, document contents or previous file grants are used.
    @MainActor
    struct AssistantPermission {
        enum Mode: String, CaseIterable {
            case ask, always, never

            @MainActor var title: String {
                switch self {
                case .ask: return localized("Ask")
                case .always: return localized("Always Allow")
                case .never: return localized("Never Allow")
                }
            }
        }

        static let changed = Notification.Name("AssistantPermission.changed")
        private let provider: AssistantProvider
        private let defaults: UserDefaults
        private var key: String { "AssistantSharing." + provider.rawValue }

        init(provider: AssistantProvider, defaults: UserDefaults) {
            self.provider = provider
            self.defaults = defaults
        }

        var mode: Mode {
            get { defaults.string(forKey: key).flatMap(Mode.init(rawValue:)) ?? .ask }
            nonmutating set {
                guard mode != newValue else { return }
                if newValue == .ask {
                    defaults.removeObject(forKey: key)
                } else {
                    defaults.set(newValue.rawValue, forKey: key)
                }
                NotificationCenter.default.post(name: Self.changed, object: defaults, userInfo: ["provider": provider])
            }
        }

        var menuTitle: String {
            Self.localized("Sharing with %@").replacingOccurrences(of: "%@", with: provider.title)
        }

        /// Called only after an affirmative response and after the reader
        /// revalidates the provider, file snapshot and exact preview.
        func rememberIfRequested(in alert: NSAlert) {
            guard mode == .ask, let accessory = alert.accessoryView as? Options, accessory.provider == provider,
                accessory.remember.state == .on
            else { return }
            mode = .always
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
            let send = alert.addButton(withTitle: assistantString("Send and Allow This Chat"))
            send.keyEquivalent = ""
            alert.addButton(withTitle: assistantString("Cancel")).keyEquivalent = "\u{1b}"
            alert.accessoryView = Options(provider: provider, send: send)
            return alert
        }

        private static func localized(_ key: String) -> String {
            let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
            return bundle.localizedString(forKey: key, value: nil, table: "AssistantPermission")
        }

        private final class Options: NSView {
            let provider: AssistantProvider
            let remember: NSButton
            private weak var send: NSButton?

            init(provider: AssistantProvider, send: NSButton) {
                self.provider = provider
                self.send = send
                let title = localized("Always allow %@ for all documents").replacingOccurrences(
                    of: "%@", with: provider.title)
                remember = NSButton(checkboxWithTitle: title, target: nil, action: nil)
                remember.identifier = NSUserInterfaceItemIdentifier("rememberProvider")
                remember.state = .off
                remember.sizeToFit()
                let description = localized(
                    "Skip confirmation for every context, including selections and Git versions. Data is shared only when you send a question. You can change this in Chat."
                )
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
                super.init(frame: NSRect(x: 0, y: 0, width: width, height: remember.frame.maxY))
                remember.target = self
                remember.action = #selector(updateSendTitle)
                remember.setAccessibilityHelp(description)
                addSubview(remember)
                addSubview(detail)
                privacy.target = self
                addSubview(privacy)
            }

            required init?(coder: NSCoder) { nil }

            @objc private func updateSendTitle() {
                send?.title =
                    remember.state == .on
                    ? localized("Send and Always Allow") : assistantString("Send and Allow This Chat")
            }

            @objc private func openDataUse() {
                let path =
                    provider == .claude
                    ? "https://code.claude.com/docs/en/data-usage" : "https://openai.com/policies/privacy-policy/"
                if let url = URL(string: path) { NSWorkspace.shared.open(url) }
            }
        }
    }
#endif
