import AppKit
import Observation
import ReaderRendering
import SwiftUI

@MainActor
final class ReaderSettings: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private let preferences: ReadingPreferences
    private(set) lazy var window = makeWindow()
    private var readingChoices: [(menu: NSMenu, picker: NSSegmentedControl)] = []
    var scan: () async -> (AppleAssistant.Availability, [AssistantInstallation]) = {
        await AssistantInstallation.scan()
    }
    private let prepareLocal = NSButton(
        checkboxWithTitle: localized("prepareLocal", table: "Settings"), target: nil, action: nil)
    private let localStatus = NSTextField(wrappingLabelWithString: "")
    private let sample = NSTextField(wrappingLabelWithString: localized("sample", table: "Settings"))
    private let rescan = NSButton()
    private let progress = NSProgressIndicator.smallSpinner()
    private(set) var discovery: Task<Void, Never>?
    private var scanStopped = false
    private var available = [AssistantModel]()
    #if !APP_STORE
        var toolSetup = ToolSetup()
        private weak var setupOrigin: ReviewAssistant?
        var updates: UpdateController?
        private let nextAssistant = NSTextField(wrappingLabelWithString: "")
        private let defaultAssistant = NSPopUpButton()
        private let destinations: [AssistantModel] =
            [.onDevice] + AssistantProvider.allCases.map(AssistantModel.external)
        private var providers = [SettingsView.Provider]()
        private var updateControls: SettingsView.UpdateControls?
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
        #if !APP_STORE
            if navigation.selected == .setup && !window.isVisible { toolSetup.rescan() }
        #endif
        window.makeKeyAndOrderFront(nil)
        if !window.isKeyWindow { refreshActivePane() }
    }

    func showSetup(returningTo origin: ReviewAssistant? = nil) {
        #if APP_STORE
            navigation.visit(.assistant)
        #else
            setupOrigin = origin
            toolSetup.returnToAssistant = origin == nil ? nil : { [weak self] in self?.window.close() }
            navigation.visit(.setup)
        #endif
        show()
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

    @objc private func chooseReadingOption(_ sender: NSSegmentedControl) {
        guard let menu = readingChoices.first(where: { $0.picker === sender })?.menu,
            menu.items.indices.contains(sender.selectedSegment)
        else { return }
        menu.performActionForItem(at: sender.selectedSegment)
    }

    private func makeWindow() -> NSWindow {
        let center = NotificationCenter.default
        for menu in [preferences.makeAppearanceMenu(), preferences.makeSizeMenu()] {
            let picker = NSSegmentedControl(
                labels: menu.items.map(\.title), trackingMode: .selectOne, target: self,
                action: #selector(chooseReadingOption(_:)))
            for (index, item) in menu.items.enumerated() {
                picker.setImage(item.image, forSegment: index)
                picker.setToolTip(item.title, forSegment: index)
            }
            picker.setAccessibilityLabel(menu.title)
            readingChoices.append((menu, picker))
        }
        center.addObserver(self, selector: #selector(refresh), name: ReadingPreferences.changed, object: preferences)

        rescan.target = self
        rescan.action = #selector(toggleDiscovery)
        rescan.bezelStyle = .push
        rescan.imagePosition = .imageLeading
        rescan.identifier = .init("rescanAssistants")
        updateDiscoveryControl()
        localStatus.setAccessibilityLabel(AssistantModel.onDevice.title)
        localStatus.font = .preferredFont(forTextStyle: .callout)
        localStatus.textColor = .secondaryLabelColor
        sample.setAccessibilityLabel(localized("sampleTitle", table: "Settings"))
        prepareLocal.target = self
        prepareLocal.action = #selector(setPrepareLocal)
        prepareLocal.setAccessibilityHelp(localized("prepareLocalHelp", table: "Settings"))
        var root = SettingsView(
            navigation: navigation, reading: readingChoices, sample: sample, localStatus: localStatus,
            prepareLocal: prepareLocal, rescan: rescan, progress: progress)

        #if !APP_STORE
            defaultAssistant.addItem(withTitle: localized("lastUsed", table: "Settings"))
            for model in destinations {
                defaultAssistant.addItem(withTitle: model.title)
                defaultAssistant.lastItem?.representedObject = model.preference
            }
            defaultAssistant.target = self
            defaultAssistant.action = #selector(setDefaultAssistant)
            defaultAssistant.setAccessibilityLabel(localized("defaultAssistant", table: "Settings"))
            root.toolSetup = toolSetup
            root.defaultAssistant = defaultAssistant
            nextAssistant.font = .preferredFont(forTextStyle: .callout)
            nextAssistant.textColor = .secondaryLabelColor
            nextAssistant.setAccessibilityLabel(localized("newChat", table: "Settings"))
            root.nextAssistant = nextAssistant
            providers = AssistantProvider.allCases.map { provider in
                let row = SettingsView.Provider(provider, defaults: preferences.defaults)
                row.sharing.target = self
                row.sharing.action = #selector(setPermission(_:))
                return row
            }
            root.providers = providers
            center.addObserver(
                self, selector: #selector(refreshOpenCode), name: .openCodeSessionChanged, object: nil)
            center.addObserver(
                self, selector: #selector(refresh), name: AssistantPermission.changed, object: preferences.defaults)
            if let updates {
                updateControls = SettingsView.UpdateControls(updates)
                root.updateControls = updateControls
                center.addObserver(self, selector: #selector(refresh), name: UpdateController.changed, object: updates)
            }
        #endif

        refresh()
        // The direct edition includes model, sharing and session controls for
        // three providers. Keep the form scrollable on smaller displays.
        #if APP_STORE
            let size = NSSize(width: 724, height: 552)
        #else
            let size = NSSize(width: 724, height: 660)
        #endif
        let panel = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        panel.title = localized("title", table: "Settings")
        panel.delegate = self
        panel.toolbarStyle = .unified
        let host = NSHostingController(rootView: root)
        host.sizingOptions = [.minSize]
        panel.contentViewController = host
        panel.setContentSize(size)
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed
        panel.center()
        panel.setFrameAutosaveName("ReaderSettingsNavigation")
        navigation.onChange = { [weak self, weak panel] pane in
            guard let self, panel?.isVisible == true else { return }
            if pane != .assistant { leaveAssistant() }
            #if !APP_STORE
                if pane == .setup { toolSetup.rescan() } else { toolSetup.cancel() }
            #endif
            refreshActivePane()
        }
        center.addObserver(
            self, selector: #selector(refreshActivePane), name: NSWindow.didBecomeKeyNotification, object: panel)
        center.addObserver(
            self, selector: #selector(leaveAssistant), name: NSWindow.willCloseNotification, object: panel)
        #if !APP_STORE
            center.addObserver(
                self, selector: #selector(stopSetup), name: NSWindow.willCloseNotification, object: panel)
        #endif
        return panel
    }

    @objc private func setPrepareLocal() {
        preferences.defaults.set(prepareLocal.state == .on, forKey: LocalDocumentReview.key)
        NotificationCenter.default.post(name: LocalDocumentReview.changed, object: nil)
    }

    // Tools checks installations independently. Wait until Assistant is visible
    // to discover providers, so a hidden scan cannot race a newer Tools result.
    @objc private func refreshActivePane() {
        refresh()
        if navigation.selected == .assistant && !scanStopped { scanAssistants() }
    }

    private func updateDiscoveryControl() {
        let running = discovery != nil
        rescan.title = running ? localized("cancelCheck", table: "Settings") : assistantString("Rescan")
        rescan.image = NSImage(
            systemSymbolName: running ? "xmark" : "arrow.clockwise", accessibilityDescription: nil)
        rescan.keyEquivalent = running ? "\u{1b}" : ""
        rescan.keyEquivalentModifierMask = []
        rescan.setAccessibilityHelp(running ? assistantString("Looking for assistants…") : nil)
    }

    @objc private func toggleDiscovery() {
        guard discovery != nil else { return scanAssistants() }
        stopScan()
        scanStopped = true
        // A stopped discovery cannot turn the previous snapshot into new permission.
        #if APP_STORE
            localStatus.stringValue = flowString("stopped")
        #else
            refreshDestination()
        #endif
    }

    private func scanAssistants() {
        guard discovery == nil else { return }
        scanStopped = false
        let activity = assistantString("Looking for assistants…")
        progress.indicate(activity)
        // A previous installation cannot authorize a new connection during
        // discovery. Keep the current policy visible and revocable.
        available.removeAll()
        #if APP_STORE
            localStatus.stringValue = activity
        #else
            // Announce a single search for all providers. Leave the last
            // snapshot in place so status rows don't jump during a rescan.
            for item in defaultAssistant.itemArray { item.subtitle = nil }
            nextAssistant.stringValue = activity
            refreshSharing()
        #endif
        discovery = Task { [weak self, scan] in
            guard !Task.isCancelled else { return }
            let (availability, installations) = await scan()
            guard !Task.isCancelled, let self else { return }
            stopScan()
            localStatus.stringValue = availability.hint
            available = availability == .available ? [.onDevice] : []
            #if !APP_STORE
                available += installations.map { .external($0.provider) }
                refreshDestination()
                refreshSharing()
                for row in providers {
                    let tool = installations.first { $0.provider == row.provider }
                    if row.provider == .opencode {
                        row.installation = tool == nil ? .missing : .installed
                        row.status.stringValue = openCodeString(tool == nil ? "missing" : "session")
                        row.access?.refresh()
                        continue
                    }
                    let source = AssistantInstallation.source(of: row.provider, executable: tool?.executable)
                    let installation = tool.map {
                        SetupTool.Report(.installed, source: source, executable: $0.executable)
                    }
                    toolSetup.reconcile(row.provider, installation: installation)
                    row.installation = tool == nil ? .missing : .installed
                    row.status.stringValue = source?.label ?? localized("notFound", table: "Settings")
                    row.status.toolTip = tool?.executable?.path
                }
            #endif
        }
        updateDiscoveryControl()
    }

    @objc private func leaveAssistant() {
        scanStopped = false
        stopScan()
    }

    private func stopScan() {
        discovery?.cancel()
        discovery = nil
        progress.indicate(nil)
        updateDiscoveryControl()
    }

    @objc private func refresh() {
        // A reader can turn off preparation before the local model becomes available.
        prepareLocal.state = LocalDocumentReview.preferred(in: preferences.defaults) ? .on : .off
        sample.font = .systemFont(ofSize: CGFloat(preferences.textSize.rawValue))
        for (menu, picker) in readingChoices {
            if let selected = menu.items.firstIndex(where: { preferences.validateMenuItem($0) && $0.state == .on }) {
                picker.selectedSegment = selected
            }
        }
        #if !APP_STORE
            refreshDestination()
            let pinned = preferences.defaults.string(forKey: AssistantModel.defaultKey)
            defaultAssistant.select(defaultAssistant.itemArray.first { $0.representedObject as? String == pinned })
            refreshSharing()
            if let updates { updateControls?.refresh(updates) }
        #endif
    }

    #if !APP_STORE
        @objc private func stopSetup() {
            toolSetup.cancel()
            let origin = setupOrigin
            setupOrigin = nil
            toolSetup.returnToAssistant = nil
            origin?.returnFromSetup()
        }

        @objc private func refreshOpenCode() {
            stopScan()
            // Assistant scans again whenever it comes into view.
            if window.isVisible && navigation.selected == .assistant { scanAssistants() }
        }

        @objc private func setDefaultAssistant() {
            preferences.defaults.set(
                defaultAssistant.selectedItem?.representedObject as? String, forKey: AssistantModel.defaultKey)
            refreshDestination()
            NotificationCenter.default.post(name: LocalDocumentReview.changed, object: nil)
        }

        private func refreshDestination() {
            guard discovery == nil else { return }
            if scanStopped {
                nextAssistant.stringValue = flowString("stopped")
                return
            }
            let defaults = preferences.defaults
            let last = defaults.string(forKey: AssistantModel.lastUsedKey)
            defaultAssistant.itemArray.first?.subtitle = destinations.first { $0.preference == last }?.title
            for (item, model) in zip(defaultAssistant.itemArray.dropFirst(), destinations) {
                if !available.contains(model) {
                    item.subtitle = localized("notFound", table: "Settings")
                } else if let provider = model.externalProvider {
                    item.subtitle = AssistantPermission(provider: provider, defaults: defaults).mode.title
                } else {
                    item.subtitle = localized("state.ready", table: "Settings")
                }
            }

            // A missing preference is still the intended recipient. Never
            // describe another installed assistant as the user's choice.
            let preference = AssistantModel.preferred(in: defaults)
            let intended = preference == nil ? available.first : destinations.first { $0.preference == preference }
            guard let intended, !available.isEmpty else {
                nextAssistant.stringValue = localized("noAssistants", table: "Settings")
                return
            }
            let key: String
            if !available.contains(intended) {
                key = "noDestination"
            } else if let provider = intended.externalProvider,
                AssistantPermission(provider: provider, defaults: defaults).mode == .never
            {
                key = "blockedDestination"
            } else {
                key = "newChatDestination"
            }
            nextAssistant.stringValue = String(format: localized(key, table: "Settings"), intended.title)
        }

        private func refreshSharing() {
            for row in providers {
                let mode = row.permission.mode
                let installed = available.contains(.external(row.provider))
                for item in row.sharing.itemArray {
                    guard let option = item.representedObject as? AssistantPermission.Mode else { continue }
                    // Older saved-file grants remain visible only while active.
                    item.isHidden = option == .always && mode != .always
                    item.isEnabled = option == mode || (option != .always && (option != .connected || installed))
                    if mode == option { row.sharing.select(item) }
                }
                row.canChooseModel = installed && mode != .never
                if row.canChooseModel {
                    row.model.configure(provider: row.provider, defaults: preferences.defaults)
                }
            }
        }

        @objc private func setPermission(_ picker: NSPopUpButton) {
            guard let row = providers.first(where: { $0.sharing === picker }),
                let mode = picker.selectedItem?.representedObject as? AssistantPermission.Mode,
                mode != .always, mode != .connected || available.contains(.external(row.provider))
            else {
                refreshSharing()
                return
            }
            row.permission.mode = mode
        }
    #endif
}

@MainActor
final class SettingsNavigation: ObservableObject {
    enum Pane: CaseIterable {
        case reading, assistant
        #if !APP_STORE
            case setup, updates
        #endif

        var title: String {
            switch self {
            case .reading: return localized("reading", table: "Settings")
            case .assistant: return assistantString("Assistant")
            #if !APP_STORE
                case .setup: return localized("tools", table: "Settings")
                case .updates: return localized("updates", table: "Settings")
            #endif
            }
        }

        var symbol: String {
            switch self {
            case .reading: return "textformat.size"
            case .assistant: return "sparkles"
            #if !APP_STORE
                case .setup: return "wrench.and.screwdriver"
                case .updates: return "arrow.triangle.2.circlepath"
            #endif
            }
        }
    }

    private var history: [Pane] = [.reading]
    var onChange: ((Pane) -> Void)?
    @Published private var index = 0 {
        didSet { onChange?(selected) }
    }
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
    let reading: [(menu: NSMenu, picker: NSSegmentedControl)]
    let sample: NSTextField
    let localStatus: NSTextField
    let prepareLocal: NSButton
    let rescan: NSButton
    let progress: NSProgressIndicator
    #if !APP_STORE
        @MainActor
        @Observable
        final class Provider {
            let provider: AssistantProvider
            let permission: AssistantPermission
            var installation: SetupTool.Status?
            let status = NSTextField(labelWithString: "")
            let model = AssistantModelPicker()
            let access: OpenCodeAccessButton?
            // An open AppKit menu must respect revocation immediately. SwiftUI
            // also needs this value when it mounts the row after a new scan.
            var canChooseModel = false {
                didSet { model.isEnabled = canChooseModel }
            }
            let sharing = NSPopUpButton()

            init(_ provider: AssistantProvider, defaults: UserDefaults) {
                self.provider = provider
                permission = AssistantPermission(provider: provider, defaults: defaults)
                access = provider == .opencode ? OpenCodeAccessButton(permission: permission) : nil
                status.font = .preferredFont(forTextStyle: .callout)
                status.textColor = .secondaryLabelColor
                status.setAccessibilityLabel(provider.title)
                model.configure(provider: provider, defaults: defaults)
                model.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
                sharing.identifier = NSUserInterfaceItemIdentifier("sharing." + provider.rawValue)
                sharing.setAccessibilityLabel(permission.menuTitle)
                sharing.setAccessibilityHelp(localized("sharingHelp", table: "Settings"))
                sharing.autoenablesItems = false
                for mode in [AssistantPermission.Mode.ask, .connected, .never, .always] {
                    sharing.addItem(withTitle: mode.title)
                    sharing.lastItem?.representedObject = mode
                }
            }
        }

        var toolSetup: ToolSetup?
        var defaultAssistant: NSPopUpButton?
        var nextAssistant: NSTextField?
        var providers: [Provider] = []
        @MainActor
        @Observable
        final class UpdateControls {
            let automatic: NSButton
            let manual: NSButton
            let progress = NSProgressIndicator.smallSpinner()
            var scheduled = false
            var checking = false

            init(_ updates: UpdateController) {
                automatic = NSButton(
                    checkboxWithTitle: updateString("automatic"), target: updates,
                    action: #selector(UpdateController.toggleAutomatic))
                manual = NSButton(
                    title: updates.checkTitle, target: updates, action: #selector(UpdateController.checkNow))
            }

            func refresh(_ updates: UpdateController) {
                scheduled = updates.automatic
                checking = updates.checking
                automatic.state = scheduled ? .on : .off
                automatic.setAccessibilityHelp(scheduled ? updateString("schedule") : nil)
                manual.title = updates.checkTitle
                manual.isEnabled = updates.canCheck
                progress.indicate(checking ? updates.checkTitle : nil)
            }
        }

        var updateControls: UpdateControls?
    #endif

    private var panes: [SettingsNavigation.Pane] {
        #if APP_STORE
            SettingsNavigation.Pane.allCases
        #else
            SettingsNavigation.Pane.allCases.filter { $0 != .updates || updateControls != nil }
        #endif
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .navigationSplitViewColumnWidth(min: 138, ideal: 150, max: 162)
                .toolbar(removing: .sidebarToggle)
                .navigationTitle(localized("title", table: "Settings"))
        } detail: {
            Form {
                switch navigation.selected {
                case .reading:
                    Section {
                        let width = reading.map { $0.picker.intrinsicContentSize.width }.max()
                        ForEach(reading, id: \.picker) { option in
                            LabeledContent(option.menu.title) {
                                SettingControl(option.picker).frame(width: width)
                            }
                        }
                    }
                    Section(localized("sampleTitle", table: "Settings")) {
                        SettingControl(sample).fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 8)
                    }
                case .assistant: assistant
                #if !APP_STORE
                    case .setup:
                        if let toolSetup { ToolSetupPane(model: toolSetup) }
                    case .updates:
                        if let controls = updateControls {
                            Section {
                                VStack(alignment: .leading, spacing: 4) {
                                    SettingControl(controls.automatic)
                                    if controls.scheduled {
                                        Text(updateString("schedule"))
                                            .font(.callout).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityHidden(true)
                                    }
                                }
                                HStack {
                                    if !controls.checking { SettingControl(controls.manual).fixedSize() }
                                    SettingControl(controls.progress).fixedSize()
                                    if controls.checking {
                                        Text(updateString("checking")).accessibilityHidden(true)
                                    }
                                }
                                .frame(minHeight: ReaderChrome.actionSize)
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
                    Button(localized("Back"), systemImage: "chevron.backward", action: navigation.back)
                        .disabled(!navigation.canGoBack).help(localized("Back"))
                    Button(localized("Forward"), systemImage: "chevron.forward", action: navigation.forward)
                        .disabled(!navigation.canGoForward).help(localized("Forward"))
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 662, minHeight: 380)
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
        list.scrollEdgeEffectStyle(.soft, for: .all)
    }

    private func choice(_ picker: NSPopUpButton) -> some View {
        SettingControl(picker).frame(width: 166)
    }

    @ViewBuilder private var discoveryControls: some View {
        SettingControl(progress).fixedSize()
        SettingControl(rescan).fixedSize()
    }

    @ViewBuilder private var assistant: some View {
        #if !APP_STORE
            if let defaultAssistant, let nextAssistant {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(localized("defaultAssistant", table: "Settings"))
                            Spacer()
                            choice(defaultAssistant)
                        }
                        HStack {
                            SettingControl(nextAssistant).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            discoveryControls
                        }
                    }
                }
            }
        #endif
        Section {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AssistantModel.onDevice.title)
                        SettingControl(localStatus).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    #if APP_STORE
                        discoveryControls
                    #endif
                }
                SettingControl(prepareLocal).fixedSize(horizontal: false, vertical: true)
                Text(localized("prepareLocalHelp", table: "Settings"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #if !APP_STORE
            Section {
                ForEach(providers, id: \.provider) { tool in
                    let provider = SetupTool(rawValue: tool.provider.rawValue)
                    let check = provider.flatMap { toolSetup?.lastChecks[$0] }
                    HStack(alignment: .top, spacing: ReaderChrome.gap) {
                        Group {
                            if tool.access != nil {
                                Image(systemName: "key").foregroundStyle(.secondary).accessibilityHidden(true)
                            } else {
                                ToolStatusIcon(status: check?.report.status ?? tool.installation)
                            }
                        }.frame(height: ReaderChrome.actionSize)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: ReaderChrome.gap) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tool.access == nil ? tool.provider.cliTitle : tool.provider.title).fontWeight(
                                        .medium)
                                    SettingControl(tool.status).fixedSize()
                                }
                                Spacer(minLength: 0)
                                SettingControl(tool.sharing).fixedSize()
                            }
                            if let access = tool.access {
                                Text(openCodeString("cost")).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack {
                                    Link(openCodeString("guide"), destination: tool.provider.setupGuide)
                                    Spacer(minLength: 0)
                                    SettingControl(access).fixedSize()
                                }
                            }
                            if tool.installation == .installed {
                                LabeledContent(
                                    tool.access == nil
                                        ? localized("model", table: "Settings") : assistantString("model.name")
                                ) {
                                    SettingControl(tool.model).fixedSize().disabled(!tool.canChooseModel)
                                }
                                if let toolSetup, let provider {
                                    LastToolCheck(model: toolSetup, tool: provider)
                                }
                            }
                        }
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    SettingsSectionHeader(title: assistantString("Sharing")) {
                        Button(localized("checkTools", table: "Settings"), systemImage: "wrench.and.screwdriver") {
                            navigation.visit(.setup)
                        }
                    }
                    Text(localized("sharingHelp", table: "Settings"))
                        .font(.callout).fontWeight(.regular).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        #endif
    }
}

#if !APP_STORE
    /// Keep a section title and its actions distinct, even with long translations.
    struct SettingsSectionHeader<Actions: View>: View {
        let title: String
        @ViewBuilder let actions: () -> Actions

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ReaderChrome.inset) {
                    heading.fixedSize()
                    Spacer(minLength: 0)
                    buttons.fixedSize()
                }
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    heading
                    buttons
                }
            }
        }

        private var heading: some View {
            Text(verbatim: title).accessibilityAddTraits(.isHeader)
        }

        private var buttons: some View {
            HStack(spacing: ReaderChrome.gap) { actions() }
                .buttonStyle(.bordered)
                .font(.body).fontWeight(.regular)
                .textCase(nil)
        }
    }
#endif
