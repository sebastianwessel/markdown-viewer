#if !APP_STORE
    import AppKit

    /// A sharing choice applies to exactly one provider, across all reader windows.
    /// No file path, document contents or previous file grants are used.
    @MainActor
    struct AssistantPermission {
        enum Mode: String {
            // Older versions remembered "always" for saved documents and Git.
            // Preserve that narrower permission without granting Explore.
            case ask, always, connected, never

            static let menuChoices: [Self] = [.ask, .never]

            var allowsRoutineRequests: Bool { self == .connected || self == .always }

            @MainActor var title: String {
                switch self {
                case .ask: return permissionString("Ask")
                case .always: return permissionString("savedOnly")
                case .connected: return permissionString("connected")
                case .never: return permissionString("Never Allow")
                }
            }
        }

        static let changed = Notification.Name("AssistantPermission.changed")
        let provider: AssistantProvider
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

        func alert(context: String, content: String, once: Bool = false, files: String = "") -> NSAlert {
            let alert = NSAlert()
            let destination: String
            switch provider {
            case .claude: destination = "Anthropic"
            case .codex: destination = "OpenAI"
            case .opencode: destination = provider.title
            }
            alert.messageText = assistantString(once ? "Share once with %@?" : "Share this chat with %@?")
                .replacingOccurrences(
                    of: "%@", with: destination)
            let size = ByteCountFormatter.string(fromByteCount: Int64(content.utf8.count), countStyle: .file)
            alert.informativeText = [
                provider.title + " · " + size + " · " + context,
                assistantString(
                    "Your question, selected content and recent messages can include personal data. Your organization may route or log requests."
                ),
                provider == .opencode
                    ? openCodeString("cost")
                    : assistantString("Your account determines storage and fees. You can’t take back a sent message."),
            ].joined(separator: "\n\n")
            if !once {
                alert.informativeText +=
                    "\n\n"
                    + String(
                        format: Self.permissionString("connectHint"), provider.title)
            }
            let send = alert.addButton(withTitle: assistantString(once ? "Send Once" : "Send and Allow This Chat"))
            send.keyEquivalent = ""
            alert.addButton(withTitle: assistantString("Cancel")).keyEquivalent = "\u{1b}"
            alert.accessoryView = Options(provider: provider, context: context, content: content, files: files)
            return alert
        }

        private static func permissionString(_ key: String) -> String {
            localized(key, table: "AssistantPermission")
        }

        @discardableResult
        static func showContent(_ content: String, context: String, from anchor: NSView) -> NSPopover {
            let view = AssistantTranscript(frame: NSRect(x: 0, y: 0, width: 440, height: 264))
            view.showSharedContent(content)
            let heading = NSTextField(wrappingLabelWithString: context)
            heading.font = .preferredFont(forTextStyle: .headline)
            heading.preferredMaxLayoutWidth = view.frame.width - 2 * view.textView.textContainerInset.width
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
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.behavior = .transient
            popover.contentViewController = controller
            popover.contentSize = stack.fittingSize
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            return popover
        }

        private final class Options: NSView {
            private let provider: AssistantProvider
            private let content: String
            private let context: String

            init(provider: AssistantProvider, context: String, content: String, files: String) {
                self.content = content
                self.context = context
                self.provider = provider
                let privacy = NSButton(title: assistantString("Data use…"), target: nil, action: #selector(openDataUse))
                privacy.bezelStyle = .accessoryBarAction
                privacy.sizeToFit()
                let review = NSButton(
                    title: assistantString("Review Shared Content"), target: nil, action: #selector(inspect(_:)))
                review.bezelStyle = .accessoryBarAction
                review.sizeToFit()
                let width = max(284, privacy.frame.width + review.frame.width + 8)
                let buttonsHeight = max(privacy.frame.height, review.frame.height)
                super.init(frame: NSRect(x: 0, y: 0, width: width, height: buttonsHeight))
                let mirrored = userInterfaceLayoutDirection == .rightToLeft
                for button in [review, privacy] {
                    button.target = self
                    let trailing = (button === privacy) != mirrored
                    button.setFrameOrigin(NSPoint(x: trailing ? width - button.frame.width : 0, y: 0))
                    addSubview(button)
                }
                // Long paths must remain inspectable without pushing the
                // consent buttons or the account disclosure off the screen.
                if !files.isEmpty {
                    let list = NSTextView.scrollableTextView()
                    guard let text = list.documentView as? NSTextView else { return }
                    text.isEditable = false
                    text.isSelectable = true
                    text.isRichText = false
                    list.borderType = .bezelBorder
                    text.font = .preferredFont(forTextStyle: .callout)
                    text.textContainerInset = NSSize(width: 4, height: 4)
                    text.setAccessibilityLabel(assistantString("Selected files"))
                    list.frame = NSRect(x: 0, y: buttonsHeight + 8, width: width, height: 80)
                    text.string = files
                    setFrameSize(NSSize(width: width, height: list.frame.maxY))
                    addSubview(list)
                    text.scrollToBeginningOfDocument(nil)
                }
            }

            required init?(coder: NSCoder) { nil }

            @objc private func inspect(_ sender: NSButton) {
                AssistantPermission.showContent(content, context: provider.title + " · " + context, from: sender)
            }

            @objc private func openDataUse() {
                let path: String
                switch provider {
                case .claude: path = "https://code.claude.com/docs/en/data-usage"
                case .codex: path = "https://openai.com/policies/privacy-policy/"
                case .opencode: path = "https://opencode.ai/docs/console/models/#privacy"
                }
                if let url = URL(string: path) { NSWorkspace.shared.open(url) }
            }
        }
    }
#endif
