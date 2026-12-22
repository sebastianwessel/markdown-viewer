#if !APP_STORE
    import AppKit

    /// A shared, per-provider preference. Changing the next request must never
    /// alter a pending permission sheet, send a message or grant permission.
    @MainActor
    final class AssistantModelPicker: NSPopUpButton, NSTextFieldDelegate {
        private var provider: AssistantProvider?
        private var defaults: UserDefaults?
        private(set) var options = AssistantModelOptions()
        var onChange: (() -> Void)?
        private static let changed = Notification.Name("AssistantModelPicker.changed")
        private weak var customSheet: NSAlert?

        override var intrinsicContentSize: NSSize {
            let size = super.intrinsicContentSize
            return NSSize(width: min(185, size.width), height: size.height)
        }

        func configure(provider: AssistantProvider, defaults: UserDefaults) {
            if self.provider == nil {
                pullsDown = true
                usesItemFromMenu = true
                cell?.lineBreakMode = .byTruncatingTail
                setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                NotificationCenter.default.addObserver(
                    self, selector: #selector(refresh(_:)), name: Self.changed, object: nil)
            }
            let options = AssistantModelOptions.load(for: provider, defaults: defaults)
            guard self.provider != provider || self.defaults !== defaults || self.options != options else { return }
            self.provider = provider
            self.defaults = defaults
            self.options = options
            rebuild(for: provider)
        }

        @objc private func refresh(_ notification: Notification) {
            guard isEnabled, let provider, let defaults, notification.object as? UserDefaults === defaults,
                notification.userInfo?["provider"] as? AssistantProvider == provider
            else { return }
            configure(provider: provider, defaults: defaults)
        }

        private func save(_ choice: AssistantModelOptions) {
            guard isEnabled, let provider, let defaults, choice != options,
                choice.save(for: provider, defaults: defaults)
            else { return }
            configure(provider: provider, defaults: defaults)
            NotificationCenter.default.post(name: Self.changed, object: defaults, userInfo: ["provider": provider])
            onChange?()
        }

        static func description(for options: AssistantModelOptions) -> String {
            let model = modelTitle(options)
            let effort = options.effort.map { assistantString("effort." + $0) } ?? assistantString("model.default")
            return assistantString("model.name") + " · " + model + "\n" + assistantString("effort.name") + " · "
                + effort
        }

        private static func modelTitle(_ options: AssistantModelOptions) -> String {
            if options.model == "" { return assistantString("model.invalid") }
            return options.model ?? assistantString("model.default")
        }

        private func rebuild(for provider: AssistantProvider) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let standard = assistantString("model.default")
            let effort = options.effort.map { assistantString("effort." + $0) }
            let label = assistantString("model.options") + " · " + provider.title
            setAccessibilityLabel(label)
            let detail = Self.description(for: options)
            setAccessibilityValue(detail)
            toolTip = detail + "\n" + assistantString("model.cost")
            let caption = [Self.modelTitle(options), effort].compactMap { $0 }.joined(separator: " · ")
            menu.addItem(withTitle: caption, action: nil, keyEquivalent: "")
            menu.addItem(.sectionHeader(title: assistantString("model.name")))
            func option(_ title: String, _ value: String?, _ selected: String?, in list: NSMenu, action: Selector) {
                let item = list.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = value
                item.state = value == selected ? .on : .off
            }
            option(standard, nil, options.model, in: menu, action: #selector(chooseModel(_:)))
            var suggestions = AssistantModelOptions.suggestedModels(for: provider)
            if let current = options.model, !current.isEmpty, !suggestions.contains(current) {
                suggestions.append(current)
            }
            for name in suggestions {
                option(name, name, options.model, in: menu, action: #selector(chooseModel(_:)))
            }
            menu.addItem(withTitle: assistantString("model.custom"), action: #selector(custom), keyEquivalent: "")
                .target = self
            menu.addItem(.separator())
            let reasoning = NSMenu()
            reasoning.autoenablesItems = false
            option(standard, nil, options.effort, in: reasoning, action: #selector(chooseEffort(_:)))
            for level in AssistantModelOptions.efforts(for: provider) {
                option(
                    assistantString("effort." + level), level, options.effort, in: reasoning,
                    action: #selector(chooseEffort(_:)))
            }
            let reasoningTitle = assistantString("effort.name") + " · " + (effort ?? standard)
            menu.addItem(withTitle: reasoningTitle, action: nil, keyEquivalent: "").submenu = reasoning
            if options != AssistantModelOptions() {
                menu.addItem(
                    withTitle: assistantString("model.reset"), action: #selector(resetOptions), keyEquivalent: ""
                )
                .target = self
            }
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: assistantString("model.cost")))
            self.menu = menu
            selectItem(at: 0)
            invalidateIntrinsicContentSize()
        }

        @objc private func chooseModel(_ item: NSMenuItem) {
            var choice = options
            choice.model = item.representedObject as? String
            save(choice)
        }

        @objc private func chooseEffort(_ item: NSMenuItem) {
            var choice = options
            choice.effort = item.representedObject as? String
            save(choice)
        }

        @objc private func resetOptions() { save(AssistantModelOptions()) }

        @objc private func custom() {
            guard let window, window.attachedSheet == nil, let provider else { return }
            let alert = NSAlert()
            alert.messageText = provider.title + " · " + assistantString("model.id")
            alert.informativeText = assistantString("model.customHelp")
            alert.addButton(withTitle: assistantString("model.use"))
            alert.addButton(withTitle: assistantString("Cancel"))
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.setAccessibilityLabel(assistantString("model.id"))
            field.placeholderString = AssistantModelOptions.suggestedModels(for: provider).first
            field.stringValue = options.model ?? ""
            field.delegate = self
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            customSheet = alert
            validate(field)
            alert.beginSheetModal(for: window) { [weak self, alert] response in
                guard let self, self.customSheet === alert, self.provider == provider,
                    response == .alertFirstButtonReturn
                else { return }
                self.save(self.choice(field))
            }
        }

        private func choice(_ field: NSTextField) -> AssistantModelOptions {
            var choice = options
            choice.model = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return choice
        }

        private func validate(_ field: NSTextField) {
            guard let provider, let alert = customSheet else { return }
            alert.buttons.first?.isEnabled = choice(field).isValid(for: provider)
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { validate(field) }
        }
    }
#endif
