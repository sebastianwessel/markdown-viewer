import AppKit

/// Only an explicit user action can wait for discovery. Both Assistant and
/// Explore consume the action once, before a send can change readiness again.
@MainActor
struct DeferredAssistantCommand<Action> {
    private struct Settings: Equatable {
        let preferred: String?
        let sessionID: UUID?
        let permissions: [AssistantPermission.Mode]
        let options: [AssistantModelOptions]

        @MainActor init(_ defaults: UserDefaults) {
            preferred = AssistantModel.preferred(in: defaults)
            sessionID = OpenCodeSession.shared.installation?.sessionID
            // No provider has been chosen yet. Freeze every possible recipient.
            permissions = AssistantProvider.allCases.map {
                AssistantPermission(provider: $0, defaults: defaults).mode
            }
            options = AssistantProvider.allCases.map { AssistantModelOptions.load(for: $0, defaults: defaults) }
        }
    }

    private var pending: (action: Action, settings: Settings)?
    var isPending: Bool { pending != nil }

    mutating func prepare(_ action: Action, defaults: UserDefaults) {
        pending = (action, Settings(defaults))
    }

    mutating func cancel() { pending = nil }

    mutating func take(in window: NSWindow?, defaults: UserDefaults) -> Action? {
        defer { cancel() }
        guard let pending, let window, window.attachedSheet == nil,
            window.tabGroup == nil || window.tabGroup?.selectedWindow === window,
            pending.settings == Settings(defaults)
        else { return nil }
        return pending.action
    }
}
