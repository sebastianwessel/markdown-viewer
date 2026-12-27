import AppKit

/// Temporary permission belongs to a single chat, recipient and input scope.
/// Preferences live separately in AssistantPermission. No grant survives a
/// replacement of its input, even when the new content has identical text.
@MainActor
struct AssistantConsent {
    typealias Scope = AssistantConversation.Scope
    private var grants = [Scope: Set<AssistantProvider>]()

    func contains(_ provider: AssistantProvider, for scope: Scope) -> Bool {
        grants[scope]?.contains(provider) == true
    }

    mutating func clear() { grants.removeAll() }
    mutating func clear(_ scope: Scope) { grants[scope] = nil }
    mutating func revoke(_ provider: AssistantProvider, for scope: Scope) { grants[scope]?.remove(provider) }
    mutating func revoke(_ provider: AssistantProvider) {
        for scope in Array(grants.keys) { revoke(provider, for: scope) }
    }

    #if !APP_STORE
        enum Decision {
            case blocked, allowed, askOnce, askChat
        }

        /// Freeze the destination and request boundaries before showing the sheet.
        /// Recreate this value after awaiting the sheet and file checks.
        struct Request: Equatable {
            let installation: AssistantInstallation
            let mode: AssistantPermission.Mode
            let scope: Scope
            let singleUse: Bool
            let ordinaryQuestion: Bool

            @MainActor
            func alert(
                for decision: Decision, content: @autoclosure () -> String, label: String,
                files: String, permission: AssistantPermission
            ) -> NSAlert? {
                guard decision == .askChat || decision == .askOnce else { return nil }
                let context = [
                    label, AssistantModelPicker.description(for: installation.options, provider: installation.provider),
                ]
                .filter { !$0.isEmpty }.joined(separator: "\n")
                return permission.alert(context: context, content: content(), once: decision == .askOnce, files: files)
            }
        }

        static func requiresSingleUse(
            scope: Scope, mode: AssistantPermission.Mode?, focused: Bool, expanding: Bool, writer: Bool,
            verifiedExploration: AssistantProject?
        ) -> Bool {
            if scope == .document {
                // A scoped question never authorizes a later whole-document retry.
                return focused ? mode != .connected : expanding
            }
            if scope == .project, mode == .connected, let verifiedExploration,
                verifiedExploration.excerptsOnly, !verifiedExploration.files.contains(where: \.snapshot)
            {
                // Connected only covers visible, checked, saved Explore excerpts.
                return false
            }
            return expanding || scope.sensitive || (writer && scope == .selection)
        }

        func decision(for request: Request) -> Decision {
            guard request.mode != .never else { return .blocked }
            if request.singleUse { return .askOnce }
            let granted = request.ordinaryQuestion && contains(request.installation.provider, for: request.scope)
            return granted || request.mode.allowsRoutineRequests ? .allowed : .askChat
        }

        /// Call after explicit confirmation and a fresh check of the source and prompt.
        mutating func confirmed(_ request: Request) {
            guard decision(for: request) == .askChat else { return }
            grants[request.scope, default: []].insert(request.installation.provider)
        }
    #endif
}
