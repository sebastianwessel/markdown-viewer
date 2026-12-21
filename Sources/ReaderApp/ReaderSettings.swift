import AppKit
import SwiftUI

@MainActor
final class ReaderSettings: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private let preferences: ReadingPreferences
    private(set) lazy var window = makeWindow()
    private var readingChoices = [NSPopUpButton]()
    var scan: () async -> (AppleAssistant.Availability, [AssistantInstallation]) = {
        await AssistantInstallation.scan()
    }
    private let localStatus = NSTextField(wrappingLabelWithString: "")
    private let sample = NSTextField(wrappingLabelWithString: localized("sample", table: "Settings"))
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
        if !window.isKeyWindow { scanAssistants() }
    }

    let navigation = SettingsNavigation()

    // Handle Go commands in the key Settings window before the reader behind it.
    @objc func goBack(_ sender: Any?) { navigation.back() }
    @objc func goForward(_ sender: Any?) { navigation.forward() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): return navigation.canGoBack
        case #selector(goForward(_:)): return navigation.canGoForward
        default: return true
        }
    }

    private func makeWindow() -> NSWindow {
        let center = NotificationCenter.default
        for menu in [preferences.makeAppearanceMenu(), preferences.makeSizeMenu()] {
            let picker = NSPopUpButton()
            picker.menu = menu
            picker.setAccessibilityLabel(menu.title)
            readingChoices.append(picker)
        }
        center.addObserver(self, selector: #selector(refresh), name: ReadingPreferences.changed, object: preferences)

        rescan.title = assistantString("Rescan")
        rescan.target = self
        rescan.action = #selector(scanAssistants)
        rescan.bezelStyle = .push
        localStatus.stringValue = assistantString("Looking for assistants…")
        localStatus.setAccessibilityLabel(AssistantModel.onDevice.title)
        localStatus.font = .preferredFont(forTextStyle: .callout)
        localStatus.textColor = .secondaryLabelColor
        sample.setAccessibilityLabel(localized("sampleTitle", table: "Settings"))
        var root = SettingsView(
            navigation: navigation, reading: readingChoices, sample: sample, localStatus: localStatus,
            rescan: rescan, progress: progress)

        #if !APP_STORE
            defaultAssistant.addItem(withTitle: localized("lastUsed", table: "Settings"))
            for model in [AssistantModel.onDevice] + AssistantProvider.allCases.map(AssistantModel.external) {
                defaultAssistant.addItem(withTitle: model.title)
                defaultAssistant.lastItem?.representedObject = model.preference
            }
            defaultAssistant.target = self
            defaultAssistant.action = #selector(setDefaultAssistant)
            defaultAssistant.setAccessibilityLabel(localized("defaultAssistant", table: "Settings"))
            root.defaultAssistant = defaultAssistant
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
                let setup = NSButton(
                    title: localized("guide", table: "Settings"), target: self, action: #selector(setupGuide(_:)))
                setup.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
                setup.setAccessibilityLabel(provider.title + " · " + setup.title)
                setup.toolTip = provider.setupGuide.absoluteString
                picker.setAccessibilityHelp(assistantString("All documents"))
                picker.setAccessibilityLabel(permission.menuTitle)
                root.providers.append(.init(provider: provider, status: status, guide: setup, sharing: picker))
            }
            center.addObserver(
                self, selector: #selector(refresh), name: AssistantPermission.changed, object: preferences.defaults)
            if let updates {
                let toggle = NSButton(
                    checkboxWithTitle: updateString("automatic"), target: updates,
                    action: #selector(UpdateController.toggleAutomatic))
                root.automatic = toggle
                automatic = toggle
                let check = NSButton(
                    title: updates.checkTitle, target: updates, action: #selector(UpdateController.checkNow))
                root.manual = check
                manual = check
                center.addObserver(self, selector: #selector(refresh), name: UpdateController.changed, object: updates)
            }
        #endif

        refresh()
        let size = NSSize(width: 724, height: 520)
        let panel = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        panel.title = localized("title", table: "Settings")
        panel.delegate = self
        panel.toolbarStyle = .unified
        panel.minSize = NSSize(width: 662, height: 380)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setContentSize(size)
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed
        panel.center()
        panel.setFrameAutosaveName("ReaderSettingsNavigation")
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
        sample.font = .systemFont(ofSize: CGFloat(preferences.textSize.rawValue))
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

@MainActor
final class SettingsNavigation: ObservableObject {
    enum Pane: CaseIterable {
        case reading, assistant
        #if !APP_STORE
            case updates
        #endif

        var title: String {
            switch self {
            case .reading: return localized("reading", table: "Settings")
            case .assistant: return assistantString("Assistant")
            #if !APP_STORE
                case .updates: return localized("updates", table: "Settings")
            #endif
            }
        }

        var symbol: String {
            switch self {
            case .reading: return "textformat.size"
            case .assistant: return "sparkles"
            #if !APP_STORE
                case .updates: return "arrow.triangle.2.circlepath"
            #endif
            }
        }
    }

    private var history: [Pane] = [.reading]
    @Published private var index = 0
    var selected: Pane { history[index] }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < history.count - 1 }

    func visit(_ pane: Pane?) {
        guard let pane, selected != pane else { return }
        history.removeSubrange((index + 1)...)
        history.append(pane)
        index += 1
    }

    func back() { if canGoBack { index -= 1 } }
    func forward() { if canGoForward { index += 1 } }
}

/// Embed the AppKit controls that share menu targets with View and Assistant.
/// Only the surrounding navigation and grouped form belong to SwiftUI.
private struct SettingControl: NSViewRepresentable {
    let control: NSView
    init(_ control: NSView) { self.control = control }
    func makeNSView(context: Context) -> NSView { control }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    let reading: [NSPopUpButton]
    let sample: NSTextField
    let localStatus: NSTextField
    let rescan: NSButton
    let progress: NSProgressIndicator
    #if !APP_STORE
        struct Provider {
            let provider: AssistantProvider
            let status: NSTextField
            let guide: NSButton
            let sharing: NSPopUpButton
        }

        var defaultAssistant: NSPopUpButton?
        var providers: [Provider] = []
        var automatic: NSButton?
        var manual: NSButton?
    #endif

    private var panes: [SettingsNavigation.Pane] {
        #if APP_STORE
            SettingsNavigation.Pane.allCases
        #else
            SettingsNavigation.Pane.allCases.filter { $0 != .updates || manual != nil }
        #endif
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .navigationSplitViewColumnWidth(min: 154, ideal: 168, max: 180)
                .toolbar(removing: .sidebarToggle)
                .navigationTitle(localized("title", table: "Settings"))
        } detail: {
            Form {
                switch navigation.selected {
                case .reading:
                    Section {
                        ForEach(reading, id: \.self) { picker in
                            LabeledContent(picker.menu?.title ?? "") { choice(picker) }
                        }
                    }
                    Section(localized("sampleTitle", table: "Settings")) {
                        SettingControl(sample).fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 8)
                    }
                case .assistant: assistant
                #if !APP_STORE
                    case .updates:
                        if let automatic, let manual {
                            Section {
                                SettingControl(automatic)
                                SettingControl(manual).fixedSize()
                            } footer: {
                                Text(updateString("schedule"))
                            }
                        }
                #endif
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle(navigation.selected.title)
            .id(navigation.selected)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button(localized("Back"), systemImage: "chevron.left", action: navigation.back)
                        .disabled(!navigation.canGoBack).help(localized("Back"))
                    Button(localized("Forward"), systemImage: "chevron.right", action: navigation.forward)
                        .disabled(!navigation.canGoForward).help(localized("Forward"))
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder private var sidebar: some View {
        let list = List(
            selection: Binding<SettingsNavigation.Pane?>(
                get: { navigation.selected }, set: { navigation.visit($0) })
        ) {
            ForEach(panes, id: \.self) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
            }
        }.listStyle(.sidebar)
        if #available(macOS 26, *) {
            list.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            list
        }
    }

    private func choice(_ picker: NSPopUpButton) -> some View {
        SettingControl(picker).frame(width: 166)
    }

    @ViewBuilder private var assistant: some View {
        #if !APP_STORE
            if let defaultAssistant {
                Section {
                    LabeledContent(localized("defaultAssistant", table: "Settings")) {
                        choice(defaultAssistant)
                    }
                } footer: {
                    Text(localized("defaultHelp", table: "Settings"))
                }
            }
        #endif
        Section {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(AssistantModel.onDevice.title)
                    SettingControl(localStatus).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                SettingControl(progress).fixedSize()
                SettingControl(rescan).fixedSize()
            }
        }
        #if !APP_STORE
            Section {
                ForEach(providers, id: \.provider) { tool in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.provider.title)
                            SettingControl(tool.status).fixedSize()
                        }
                        Spacer(minLength: 0)
                        SettingControl(tool.guide).fixedSize()
                        choice(tool.sharing)
                    }
                }
            } header: {
                HStack {
                    Text(localized("sharing", table: "Settings"))
                    Spacer()
                    Text(assistantString("Sharing")).frame(width: 166, alignment: .leading)
                }
            } footer: {
                Text(localized("sharingHelp", table: "Settings"))
            }
        #endif
    }
}
