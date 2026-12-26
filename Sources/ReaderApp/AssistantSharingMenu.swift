#if !APP_STORE
    import AppKit

    /// A menu may outlive the recipient or the focused match it was built for.
    /// Always ask the current chat to resolve an action at invocation time.
    @MainActor
    final class AssistantSharingMenu: NSObject {
        private let button: NSButton
        private var permission: AssistantPermission?
        var onInspect: ((Bool) -> Void)?

        init(button: NSButton) {
            self.button = button
            super.init()
        }

        func update(permission: AssistantPermission?, enabled: Bool, requiresApproval: Bool) {
            self.permission = permission
            button.isEnabled = permission != nil && enabled
            let title = permission?.menuTitle ?? assistantString("Sharing")
            let configured = permission?.mode ?? .ask
            let mode = requiresApproval && configured.allowsRoutineRequests ? .ask : configured
            let symbol: String
            switch mode {
            case .ask: symbol = "lock"
            case .always, .connected: symbol = "lock.open"
            case .never: symbol = "lock.slash"
            }
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.setAccessibilityLabel(title)
            let status = requiresApproval && mode == .ask ? passageString("askEveryTime") : mode.title
            button.setAccessibilityValue(status)
            button.toolTip = title + " · " + status
        }

        func menu(
            permission: AssistantPermission, requiresApproval: Bool, canInspect: Bool, matching: @autoclosure () -> Bool
        ) -> NSMenu {
            let provider = permission.provider
            let menu = NSMenu()
            menu.autoenablesItems = false
            if permission.mode != .never && requiresApproval {
                menu.addItem(withTitle: passageString("askEveryTime"), action: nil, keyEquivalent: "").isEnabled = false
                menu.addItem(.separator())
            }
            let heading = permission.menuTitle + " · " + assistantString("All documents")
            menu.addItem(withTitle: heading, action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(.separator())
            if permission.mode.allowsRoutineRequests {
                let active = menu.addItem(withTitle: permission.mode.title, action: nil, keyEquivalent: "")
                active.isEnabled = false
                active.state = .on
            }
            for mode in AssistantPermission.Mode.menuChoices {
                let item = menu.addItem(withTitle: mode.title, action: #selector(setSharing(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode
                item.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
                item.state = permission.mode == mode ? .on : .off
            }
            if canInspect && permission.mode != .never {
                menu.addItem(.separator())
                let inspect = menu.addItem(
                    withTitle: assistantString("Review Shared Content"), action: #selector(inspectSharing(_:)),
                    keyEquivalent: "")
                inspect.target = self
                inspect.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
                if matching() {
                    let focused = menu.addItem(
                        withTitle: assistantString("focused.review"), action: #selector(inspectSharing(_:)),
                        keyEquivalent: ""
                    )
                    focused.identifier = inspect.identifier
                    focused.representedObject = true
                    focused.target = self
                }
            }
            return menu
        }

        @objc private func inspectSharing(_ item: NSMenuItem) {
            guard button.isEnabled, let permission, item.identifier?.rawValue == permission.provider.rawValue else {
                return
            }
            onInspect?(item.representedObject as? Bool == true)
        }

        @objc private func setSharing(_ item: NSMenuItem) {
            guard button.isEnabled, let permission, item.identifier?.rawValue == permission.provider.rawValue,
                let mode = item.representedObject as? AssistantPermission.Mode,
                AssistantPermission.Mode.menuChoices.contains(mode)
            else { return }
            permission.mode = mode
        }
    }
#endif
