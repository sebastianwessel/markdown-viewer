#if !APP_STORE
    import AppKit

    /// A shared, per-provider preference. Changing the next request must never
    /// alter a pending permission sheet, send a message or grant permission.
    @MainActor
    final class AssistantModelPicker: NSPopUpButton, NSTextFieldDelegate {
        private var provider: AssistantProvider?
        private var defaults: UserDefaults?
        private(set) var options = AssistantModelOptions()
        private(set) var hasValidChoice = true
        var onChange: (() -> Void)?
        var onExternalChange: (() -> Void)?
        static let changed = Notification.Name("AssistantModelPicker.changed")
        private weak var customSheet: NSAlert?
        private weak var formatHint: NSTextField?
        var compactsInComposer = false
        private var captionWidth: CGFloat?

        override var intrinsicContentSize: NSSize {
            let size = super.intrinsicContentSize
            // Only Settings uses a fixed column. In the composer, let a long
            // translation or model ID reappear when the complete title fits.
            return NSSize(width: captionWidth ?? min(185, size.width), height: size.height)
        }

        // A recipient and the exact source matter more than a truncated
        // "Provider Default". Measure the uncompressed title once per choice
        // so resizing cannot alternate between the two representations.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            updateCaption()
        }

        private func updateCaption() {
            guard compactsInComposer, let captionWidth, let first = item(at: 0) else { return }
            let compact = bounds.width < captionWidth
            guard compact != (imagePosition == .imageOnly) else { return }
            first.image =
                compact ? NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil) : nil
            imagePosition = compact ? .imageOnly : .noImage
            (cell as? NSPopUpButtonCell)?.arrowPosition = compact ? .noArrow : .arrowAtCenter
        }

        func configure(provider: AssistantProvider, defaults: UserDefaults) {
            if self.provider == nil {
                pullsDown = true
                usesItemFromMenu = true
                cell?.lineBreakMode = .byTruncatingTail
                setContentCompressionResistancePriority(compactsInComposer ? .init(240) : .defaultLow, for: .horizontal)
                NotificationCenter.default.addObserver(
                    self, selector: #selector(refresh(_:)), name: Self.changed, object: nil)
            }
            let options = AssistantModelOptions.load(for: provider, defaults: defaults)
            guard self.provider != provider || self.defaults !== defaults || self.options != options else { return }
            // A second picker can change these preferences while this sheet is open.
            if let sheet = customSheet?.window {
                sheet.sheetParent?.endSheet(sheet, returnCode: .alertSecondButtonReturn)
            }
            self.provider = provider
            self.defaults = defaults
            self.options = options
            hasValidChoice = options.isValid(for: provider)
            rebuild(for: provider)
        }

        @objc private func refresh(_ notification: Notification) {
            guard isEnabled, let provider, let defaults, notification.object as? UserDefaults === defaults,
                notification.userInfo?["provider"] as? AssistantProvider == provider
            else { return }
            let prior = options
            configure(provider: provider, defaults: defaults)
            if prior != options { onExternalChange?() }
        }

        private func save(_ choice: AssistantModelOptions) {
            guard isEnabled, let provider, let defaults, choice != options,
                choice.save(for: provider, defaults: defaults)
            else { return }
            if provider == .opencode {
                // A different Console model can route the next request to a different company.
                let permission = AssistantPermission(provider: provider, defaults: defaults)
                if permission.mode.allowsRoutineRequests { permission.mode = .ask }
            }
            configure(provider: provider, defaults: defaults)
            NotificationCenter.default.post(name: Self.changed, object: defaults, userInfo: ["provider": provider])
            onChange?()
        }

        static func description(for options: AssistantModelOptions, provider: AssistantProvider? = nil) -> String {
            if provider == .opencode {
                return assistantString("model.name") + " · " + (options.model ?? assistantString("model.invalid"))
            }
            let model = modelTitle(options)
            let effort = options.effort.map { assistantString("effort." + $0) } ?? assistantString("model.default")
            return assistantString("model.name") + " · " + model + "\n" + assistantString("effort.name") + " · "
                + effort
        }

        /// One line for a button or a destination, beside the provider's name.
        static func caption(for options: AssistantModelOptions) -> String {
            [modelTitle(options), options.effort.map { assistantString("effort." + $0) }]
                .compactMap { $0 }.joined(separator: " · ")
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
            let isConsole = provider == .opencode
            let label = assistantString(isConsole ? "model.name" : "model.options") + " · " + provider.title
            setAccessibilityLabel(label)
            let detail = Self.description(for: options, provider: provider)
            setAccessibilityValue(detail)
            toolTip = detail + "\n" + assistantString("model.cost")
            setAccessibilityHelp(assistantString("model.cost"))
            let caption = hasValidChoice ? Self.caption(for: options) : assistantString("model.invalid")
            menu.addItem(withTitle: caption, action: nil, keyEquivalent: "")
            menu.addItem(.sectionHeader(title: assistantString("model.name")))
            func option(_ title: String, _ value: String?, _ selected: String?, in list: NSMenu, action: Selector) {
                let item = list.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = value
                item.state = value == selected ? .on : .off
            }
            if !isConsole {
                option(standard, nil, options.model, in: menu, action: #selector(chooseModel(_:)))
            }
            var suggestions = AssistantModelOptions.suggestedModels(for: provider)
            if let current = options.model, !current.isEmpty, !suggestions.contains(current) {
                suggestions.append(current)
            }
            for name in suggestions {
                option(name, name, options.model, in: menu, action: #selector(chooseModel(_:)))
            }
            if !isConsole {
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
            }
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: assistantString("model.cost")))
            self.menu = menu
            selectItem(at: 0)
            if compactsInComposer {
                imagePosition = .noImage
                (cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtCenter
                captionWidth = super.intrinsicContentSize.width
                updateCaption()
            }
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
            guard isEnabled, let window, window.attachedSheet == nil, let provider, let defaults else { return }
            let alert = NSAlert()
            alert.messageText = provider.title + " · " + assistantString("model.id")
            alert.informativeText = assistantString("model.customHelp")
            alert.addButton(withTitle: assistantString("model.use"))
            alert.addButton(withTitle: assistantString("Cancel")).keyEquivalent = "\u{1b}"
            let example = AssistantModelOptions.suggestedModels(for: provider).first ?? provider.title
            let field = NSTextField()
            field.usesSingleLineMode = true
            field.baseWritingDirection = .leftToRight
            field.setAccessibilityLabel(assistantString("model.id"))
            field.placeholderString = example
            field.stringValue = options.model ?? ""
            field.delegate = self
            // Reserve the hint's height so the buttons don't move as the user types.
            let hint = NSTextField(
                wrappingLabelWithString: String(format: assistantString("model.invalidFormat"), example))
            hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            hint.textColor = .systemRed
            hint.preferredMaxLayoutWidth = 280
            let accessory = NSStackView(views: [field, hint])
            accessory.orientation = .vertical
            accessory.spacing = 4
            accessory.detachesHiddenViews = false
            field.widthAnchor.constraint(equalToConstant: hint.preferredMaxLayoutWidth).isActive = true
            hint.widthAnchor.constraint(equalTo: field.widthAnchor).isActive = true
            accessory.setFrameSize(accessory.fittingSize)
            alert.accessoryView = accessory
            alert.window.initialFirstResponder = field
            customSheet = alert
            formatHint = hint
            validate(field)
            alert.beginSheetModal(for: window) { [weak self, alert] response in
                guard let self, self.customSheet === alert else { return }
                self.customSheet = nil
                self.formatHint = nil
                guard self.provider == provider, self.defaults === defaults,
                    self.options == AssistantModelOptions.load(for: provider, defaults: defaults),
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
            let valid = choice(field).isValid(for: provider)
            let invalid = !valid && !field.stringValue.isEmpty
            alert.buttons.first?.isEnabled = valid
            formatHint?.isHidden = !invalid
            field.setAccessibilityHelp(invalid ? formatHint?.stringValue : nil)
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { validate(field) }
        }
    }
#endif
