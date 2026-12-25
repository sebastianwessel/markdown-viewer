import AppKit

extension AppleAssistant.Availability {
    var hint: String {
        switch self {
        case .available: return assistantString("local.providerHint")
        case .unsupported:
            return assistantString("On-device chat requires macOS 26 or later and a Mac with Apple Intelligence.")
        case .disabled: return assistantString("Turn on Apple Intelligence in System Settings, then click Rescan.")
        case .preparing: return assistantString("Apple Intelligence is getting ready. Rescan in a few minutes.")
        case .unavailable: return AppleAssistant.Failure.unavailable.message
        }
    }
}

/// Resolves the preferred recipient once at discovery, and never substitutes
/// another recipient for an existing chat or a restored question.
@MainActor
final class AssistantDestination {
    private let panel: AssistantPanel
    private(set) var provider: AssistantModel?
    private var models = [AssistantModel]()
    private(set) var availability = AppleAssistant.Availability.unavailable
    private(set) var preferredModel: String?
    private(set) var copyOnly = false
    private var installations = [AssistantInstallation]()
    private var discovery: Task<Void, Never>?

    init(panel: AssistantPanel) { self.panel = panel }

    var scanning: Bool { discovery != nil }
    var hasExternal: Bool { !installations.isEmpty }
    var hasModels: Bool { !models.isEmpty }
    var localHint: String { availability.hint }

    var needsModelChoice: Bool {
        #if APP_STORE
            return false
        #else
            return provider?.externalProvider != nil && !panel.modelPicker.hasValidChoice
        #endif
    }

    func restore(_ preference: String?) { preferredModel = preference }
    func cancel() { discovery?.cancel() }

    #if !APP_STORE
        var selected: AssistantInstallation? {
            guard !needsModelChoice,
                var selected = installations.first(where: { $0.provider == provider?.externalProvider })
            else { return nil }
            selected.options = panel.modelPicker.options
            return selected
        }
    #endif

    func render(busy: Bool, defaults: UserDefaults) {
        panel.sharing.isHidden = provider?.externalProvider == nil
        #if !APP_STORE
            let missingExternal = preferredModel != AssistantModel.onDevice.preference
            panel.setup.isHidden =
                busy || discovery != nil || provider != nil || !(missingExternal || installations.isEmpty)
            panel.modelPicker.isHidden = provider?.externalProvider == nil
            panel.modelPicker.isEnabled = !busy && discovery == nil
            if !busy, let external = provider?.externalProvider {
                panel.modelPicker.configure(provider: external, defaults: defaults)
            }
        #endif
    }

    /// The caller checks whether editing or replying currently locks the choice.
    @discardableResult
    func select(allowed: Bool, defaults: UserDefaults) -> AssistantModel? {
        guard allowed,
            let model = models.first(where: { $0.title == panel.providers.titleOfSelectedItem })
        else {
            panel.providers.selectItem(withTitle: provider?.title ?? assistantString("Assistant"))
            return nil
        }
        if provider == nil { panel.providers.removeItem(at: 0) }
        provider = model
        panel.providers.selectItem(withTitle: model.title)
        panel.providers.toolTip = model == .onDevice ? localHint : assistantString("Assistant")
        preferredModel = model.preference
        defaults.set(model.preference, forKey: AssistantModel.lastUsedKey)
        return model
    }

    func rescan(
        exploring: Bool, defaults: UserDefaults, check: @escaping @Sendable () -> AppleAssistant.Availability,
        discover: @escaping @Sendable () -> [AssistantInstallation], completed: @escaping () -> Void
    ) {
        guard !scanning else { return }
        let firstScan = panel.providers.numberOfItems == 0
        #if !APP_STORE
            // Capture the default before discovery. A change in Settings only affects new chats.
            if firstScan, preferredModel == nil {
                preferredModel = AssistantModel.preferred(in: defaults)
                if exploring, preferredModel == AssistantModel.onDevice.preference {
                    preferredModel = defaults.string(forKey: AssistantModel.lastUsedKey)
                }
            }
        #endif
        discovery = Task { [weak self] in
            let (local, available) = await AssistantInstallation.scan(
                availability: { exploring ? .unsupported : check() }, installations: discover)
            guard !Task.isCancelled, let self else { return }
            discovery = nil
            availability = local
            installations = available
            models = (local == .available ? [.onDevice] : []) + available.map { .external($0.provider) }
            if exploring, firstScan {
                // A new exploration has no previous recipient. Never reroute a rescan.
                if !models.contains(where: { $0.preference == self.preferredModel }) {
                    preferredModel = models.first?.preference
                }
            }
            // A missing model must never route its draft to a different provider on rescan.
            if let preferredModel {
                provider = models.first { $0.preference == preferredModel }
            } else {
                provider = models.first
                preferredModel = provider?.preference
            }
            #if APP_STORE
                copyOnly = !exploring && models.isEmpty
            #endif
            let menu = panel.providers
            menu.removeAllItems()
            menu.addItems(withTitles: models.map(\.title))
            for (idx, model) in models.enumerated() {
                menu.item(at: idx)?.toolTip =
                    available.first { $0.provider == model.externalProvider }?.executable.path ?? localHint
            }
            menu.toolTip =
                !exploring && (provider == .onDevice || models.isEmpty) ? localHint : assistantString("Assistant")
            if !exploring, local != .available && !models.isEmpty {
                menu.autoenablesItems = false
                menu.addItem(withTitle: AssistantModel.onDevice.title)
                menu.lastItem?.isEnabled = false
                menu.lastItem?.toolTip = localHint
            }
            if let provider {
                menu.selectItem(withTitle: provider.title)
            } else {
                menu.insertItem(withTitle: assistantString("Assistant"), at: 0)
                menu.selectItem(at: 0)
            }
            completed()
        }
        if firstScan { panel.providers.addItem(withTitle: assistantString("Assistant")) }
    }
}
