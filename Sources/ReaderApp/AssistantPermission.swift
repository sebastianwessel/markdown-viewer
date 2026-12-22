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
                case .ask: return permissionString("Ask")
                case .always: return permissionString("Always Allow")
                case .never: return permissionString("Never Allow")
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
            Self.permissionString("Sharing with %@").replacingOccurrences(of: "%@", with: provider.title)
        }

        /// Called only after an affirmative response and after the reader
        /// revalidates the provider, file snapshot and complete request.
        func rememberIfRequested(in alert: NSAlert) {
            guard mode == .ask, let accessory = alert.accessoryView as? Options, accessory.provider == provider,
                accessory.remember.state == .on
            else { return }
            mode = .always
        }

        func alert(context: String, content: String, once: Bool = false) -> NSAlert {
            let alert = NSAlert()
            let destination = provider == .claude ? "Anthropic" : "OpenAI"
            alert.messageText = assistantString(once ? "Share once with %@?" : "Share this chat with %@?")
                .replacingOccurrences(
                    of: "%@", with: destination)
            let size = ByteCountFormatter.string(fromByteCount: Int64(content.utf8.count), countStyle: .file)
            alert.informativeText = [
                provider.title + " · " + context + " · " + size,
                assistantString(
                    "Your question, selected content and recent messages can include personal data. Your organization may route or log requests."
                ),
                assistantString("Your account determines storage and fees. You can’t take back a sent message."),
            ].joined(separator: "\n\n")
            let send = alert.addButton(withTitle: assistantString(once ? "Send Once" : "Send and Allow This Chat"))
            send.keyEquivalent = ""
            alert.addButton(withTitle: assistantString("Cancel")).keyEquivalent = "\u{1b}"
            alert.accessoryView = Options(
                provider: provider, send: send, context: context, content: content, once: once)
            return alert
        }

        private static func permissionString(_ key: String) -> String {
            localized(key, table: "AssistantPermission")
        }

        @discardableResult
        static func showContent(_ content: String, context: String, from anchor: NSView) -> NSPopover {
            let view = AssistantTranscript(frame: NSRect(x: 0, y: 0, width: 440, height: 264))
            view.showSharedContent(content)
            let heading = NSTextField(labelWithString: context)
            heading.font = .preferredFont(forTextStyle: .headline)
            heading.lineBreakMode = .byTruncatingTail
            heading.toolTip = context
            let stack = NSStackView(views: [heading, view])
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 0
            stack.edgeInsets = NSEdgeInsets(top: 16, left: 0, bottom: 0, right: 0)
            NSLayoutConstraint.activate([
                heading.widthAnchor.constraint(
                    equalTo: view.widthAnchor, constant: -2 * view.textView.textContainerInset.width),
                view.widthAnchor.constraint(equalToConstant: 440),
                view.heightAnchor.constraint(equalToConstant: 264),
            ])
            let controller = NSViewController()
            controller.view = stack
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = controller
            popover.contentSize = stack.fittingSize
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            return popover
        }

        private final class Options: NSView {
            let provider: AssistantProvider
            let remember: NSButton
            private weak var send: NSButton?

            private let content: String
            private let context: String

            init(provider: AssistantProvider, send: NSButton, context: String, content: String, once: Bool) {
                self.content = content
                self.context = context
                self.provider = provider
                self.send = send
                let title = permissionString("Always allow %@ for all documents").replacingOccurrences(
                    of: "%@", with: provider.title)
                remember = NSButton(checkboxWithTitle: title, target: nil, action: nil)
                remember.identifier = NSUserInterfaceItemIdentifier("rememberProvider")
                remember.state = .off
                remember.sizeToFit()
                let description = permissionString("alwaysAllowHelp")
                let detail = NSTextField(wrappingLabelWithString: description)
                detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                detail.textColor = .secondaryLabelColor
                let privacy = NSButton(title: assistantString("Data use…"), target: nil, action: #selector(openDataUse))
                privacy.bezelStyle = .accessoryBarAction
                privacy.sizeToFit()
                let review = NSButton(
                    title: assistantString("Review Shared Content"), target: nil, action: #selector(inspect(_:)))
                review.bezelStyle = .accessoryBarAction
                review.sizeToFit()
                let width = max(284, once ? 0 : remember.frame.width, privacy.frame.width + review.frame.width + 8)
                privacy.setFrameOrigin(NSPoint(x: width - privacy.frame.width, y: 0))
                let indent: CGFloat = 20
                detail.preferredMaxLayoutWidth = width - indent
                detail.frame = NSRect(
                    x: indent, y: privacy.frame.height + 8, width: width - indent,
                    height: ceil(detail.fittingSize.height))
                remember.setFrameOrigin(NSPoint(x: 0, y: detail.frame.maxY + 4))
                super.init(
                    frame: NSRect(x: 0, y: 0, width: width, height: once ? review.frame.height : remember.frame.maxY))
                remember.target = self
                remember.action = #selector(updateSendTitle)
                remember.setAccessibilityHelp(description)
                if !once {
                    addSubview(remember)
                    addSubview(detail)
                }
                review.target = self
                addSubview(review)
                privacy.target = self
                addSubview(privacy)
            }

            required init?(coder: NSCoder) { nil }

            @objc private func updateSendTitle() {
                send?.title =
                    remember.state == .on
                    ? permissionString("Send and Always Allow") : assistantString("Send and Allow This Chat")
            }

            @objc private func inspect(_ sender: NSButton) {
                AssistantPermission.showContent(content, context: provider.title + " · " + context, from: sender)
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
