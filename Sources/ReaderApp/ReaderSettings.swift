import AppKit

@MainActor
final class ReaderSettings: NSObject {
    private let preferences: ReadingPreferences
    private(set) lazy var window = makeWindow()
    private var readingChoices = [NSPopUpButton]()
    var scan: () async -> (AppleAssistant.Availability, [AssistantInstallation]) = {
        await AssistantInstallation.scan()
    }
    private let localStatus = NSTextField(wrappingLabelWithString: "")
    private let rescan = NSButton()
    private let progress = NSProgressIndicator.smallSpinner()
    private var discovery: Task<Void, Never>?
    #if !APP_STORE
        var updates: UpdateController?
        var openGuide: (URL) -> Bool = { NSWorkspace.shared.open($0) }
        private let defaultAssistant = NSPopUpButton()
        private var toolStatus = [AssistantProvider: NSTextField]()
        private var sharingChoices = [(AssistantPermission, NSPopUpButton)]()
        private var automatic: NSButton?
        private var manual: NSButton?
    #endif

    init(preferences: ReadingPreferences? = nil) {
        self.preferences = preferences ?? .shared
    }

    func addItem(to menu: NSMenu) {
        menu.addItem(
            withTitle: localized("menu", table: "Settings"), action: #selector(show), keyEquivalent: ","
        ).target = self
    }

    @objc private func show() {
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 20, right: 20)
        let width: CGFloat = 456
        let pickerWidth: CGFloat = 170

        func row(_ label: String, _ picker: NSPopUpButton, leading: [NSView]? = nil) {
            picker.setAccessibilityLabel(label)
            picker.widthAnchor.constraint(equalToConstant: pickerWidth).isActive = true
            let row = NSStackView(views: (leading ?? [NSTextField(labelWithString: label), NSView()]) + [picker])
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
            form.addArrangedSubview(row)
        }

        func separator() {
            let separator = NSBox()
            separator.boxType = .separator
            separator.widthAnchor.constraint(equalToConstant: width).isActive = true
            form.addArrangedSubview(separator)
        }

        func detail(_ field: NSTextField) {
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.textColor = .secondaryLabelColor
            field.preferredMaxLayoutWidth = width
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            form.addArrangedSubview(field)
        }

        func heading(_ title: String) -> NSTextField {
            let field = NSTextField(labelWithString: title)
            field.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            return field
        }

        let center = NotificationCenter.default
        for menu in [preferences.makeAppearanceMenu(), preferences.makeSizeMenu()] {
            let picker = NSPopUpButton()
            picker.menu = menu
            row(menu.title, picker)
            readingChoices.append(picker)
        }
        center.addObserver(self, selector: #selector(refresh), name: ReadingPreferences.changed, object: preferences)

        separator()
        rescan.title = assistantString("Rescan")
        rescan.target = self
        rescan.action = #selector(scanAssistants)
        rescan.bezelStyle = .rounded
        let assistant = NSStackView(views: [heading(assistantString("Assistant")), NSView(), progress, rescan])
        assistant.widthAnchor.constraint(equalToConstant: width).isActive = true
        form.addArrangedSubview(assistant)

        #if !APP_STORE
            defaultAssistant.addItem(withTitle: localized("lastUsed", table: "Settings"))
            for model in [AssistantModel.onDevice] + AssistantProvider.allCases.map(AssistantModel.external) {
                defaultAssistant.addItem(withTitle: model.title)
                defaultAssistant.lastItem?.representedObject = model.preference
            }
            defaultAssistant.target = self
            defaultAssistant.action = #selector(setDefaultAssistant)
            row(localized("defaultAssistant", table: "Settings"), defaultAssistant)
            detail(NSTextField(wrappingLabelWithString: localized("defaultHelp", table: "Settings")))
        #endif
        localStatus.stringValue = assistantString("Looking for assistants…")
        localStatus.setAccessibilityLabel(AssistantModel.onDevice.title)
        detail(localStatus)
        // Keep the window stable while the model becomes ready or the user returns from setup.
        localStatus.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true

        #if !APP_STORE
            let sharing = heading(assistantString("Sharing"))
            sharing.widthAnchor.constraint(equalToConstant: pickerWidth).isActive = true
            let external = NSStackView(views: [heading(localized("sharing", table: "Settings")), NSView(), sharing])
            external.widthAnchor.constraint(equalToConstant: width).isActive = true
            form.addArrangedSubview(external)
            for provider in AssistantProvider.allCases {
                let permission = AssistantPermission(provider: provider, defaults: preferences.defaults)
                let picker = NSPopUpButton()
                for mode in AssistantPermission.Mode.allCases {
                    let item = NSMenuItem(title: mode.title, action: #selector(setPermission(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = (permission, mode)
                    picker.menu?.addItem(item)
                }
                sharingChoices.append((permission, picker))
                let status = NSTextField(labelWithString: "—")
                status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                status.textColor = .secondaryLabelColor
                status.setAccessibilityLabel(provider.title)
                toolStatus[provider] = status
                let name = NSStackView(views: [NSTextField(labelWithString: provider.title), status])
                name.orientation = .vertical
                name.alignment = .leading
                name.spacing = 2
                let setup = NSButton(
                    title: localized("guide", table: "Settings"), target: self, action: #selector(setupGuide(_:)))
                setup.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
                setup.controlSize = .small
                setup.setAccessibilityLabel(provider.title + " · " + setup.title)
                setup.toolTip = provider.setupGuide.absoluteString
                picker.setAccessibilityHelp(assistantString("All documents"))
                row(permission.menuTitle, picker, leading: [name, NSView(), setup])
            }
            detail(NSTextField(wrappingLabelWithString: localized("sharingHelp", table: "Settings")))
            center.addObserver(
                self, selector: #selector(refresh), name: AssistantPermission.changed, object: preferences.defaults)
            if let updates {
                separator()
                let toggle = NSButton(
                    checkboxWithTitle: updateString("automatic"), target: updates,
                    action: #selector(UpdateController.toggleAutomatic))
                form.addArrangedSubview(toggle)
                automatic = toggle
                detail(NSTextField(wrappingLabelWithString: updateString("schedule")))
                let check = NSButton(
                    title: updates.checkTitle, target: updates, action: #selector(UpdateController.checkNow))
                form.addArrangedSubview(check)
                manual = check
                center.addObserver(self, selector: #selector(refresh), name: UpdateController.changed, object: updates)
            }
        #endif

        refresh()
        let panel = NSWindow(
            contentRect: NSRect(origin: .zero, size: form.fittingSize),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        panel.title = localized("title", table: "Settings")
        panel.contentView = form
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed
        panel.center()
        panel.setFrameAutosaveName("ReaderSettings")
        center.addObserver(
            self, selector: #selector(scanAssistants), name: NSWindow.didBecomeKeyNotification, object: panel)
        center.addObserver(self, selector: #selector(stopScan), name: NSWindow.willCloseNotification, object: panel)
        return panel
    }

    @objc private func scanAssistants() {
        refresh()
        guard discovery == nil else { return }
        progress.indicate(assistantString("Looking for assistants…"))
        rescan.isEnabled = false
        discovery = Task { [weak self, scan] in
            let (availability, installations) = await scan()
            guard !Task.isCancelled, let self else { return }
            localStatus.stringValue = availability.hint
            #if !APP_STORE
                for (provider, status) in toolStatus {
                    let tool = installations.first { $0.provider == provider }
                    status.stringValue = localized(tool == nil ? "notFound" : "verified", table: "Settings")
                    status.toolTip = tool?.executable.path
                }
            #endif
            stopScan()
        }
    }

    @objc private func stopScan() {
        discovery?.cancel()
        discovery = nil
        progress.indicate(nil)
        rescan.isEnabled = true
    }

    @objc private func refresh() {
        for picker in readingChoices {
            picker.select(picker.itemArray.first { preferences.validateMenuItem($0) && $0.state == .on })
        }
        #if !APP_STORE
            let pinned = preferences.defaults.string(forKey: AssistantModel.defaultKey)
            defaultAssistant.select(defaultAssistant.itemArray.first { $0.representedObject as? String == pinned })
            for (permission, picker) in sharingChoices {
                picker.selectItem(withTitle: permission.mode.title)
            }
            if let updates {
                automatic?.state = updates.automatic ? .on : .off
                manual?.title = updates.checkTitle
                manual?.isEnabled = updates.canCheck
            }
        #endif
    }

    #if !APP_STORE
        @objc private func setDefaultAssistant() {
            preferences.defaults.set(
                defaultAssistant.selectedItem?.representedObject as? String, forKey: AssistantModel.defaultKey)
        }

        @objc private func setupGuide(_ button: NSButton) {
            guard let name = button.identifier?.rawValue, let provider = AssistantProvider(rawValue: name) else {
                return
            }
            if !openGuide(provider.setupGuide) {
                toolStatus[provider]?.stringValue = localized("guideError", table: "Settings")
            }
        }

        @objc private func setPermission(_ item: NSMenuItem) {
            guard let (permission, mode) = item.representedObject as? (AssistantPermission, AssistantPermission.Mode)
            else { return }
            permission.mode = mode
        }
    #endif
}
