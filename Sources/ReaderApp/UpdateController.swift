#if !APP_STORE
    import AppKit

    func updateString(_ key: String) -> String {
        localized(key, table: "Update")
    }

    @MainActor
    final class UpdateController: NSObject, NSMenuItemValidation {
        static let changed = Notification.Name("UpdateController.changed")
        static let homebrewUpgrade = "brew upgrade --cask sebastianwessel/tap/markdown-viewer"
        private static let enabledKey = "AutomaticallyCheckForUpdates"
        private static let lastCheckKey = "LastUpdateCheck"
        private let defaults: UserDefaults
        private let lookup: (String) async throws -> ReleaseCheck.Result
        private let present: (ReleaseCheck.Result?, String) async -> Void
        private let canPresent: () -> Bool
        private let installed: String
        private var schedule: Task<Void, Never>?
        private var check: Task<Void, Never>? {
            didSet {
                manualItem?.title = checkTitle
                NotificationCenter.default.post(name: Self.changed, object: self)
            }
        }
        private var automaticRequest = false
        private weak var manualItem: NSMenuItem?

        static func canShowAlert() -> Bool {
            NSApp.isActive && NSApp.modalWindow == nil
                && !NSApp.windows.contains { $0.isVisible && ($0.attachedSheet != nil || $0 is NSSavePanel) }
        }

        override convenience init() {
            self.init(
                defaults: .standard,
                installed: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                lookup: ReleaseCheck.latest,
                canPresent: Self.canShowAlert,
                present: Self.showResult)
        }

        init(
            defaults: UserDefaults, installed: String,
            lookup: @escaping (String) async throws -> ReleaseCheck.Result,
            canPresent: @escaping () -> Bool,
            present: @escaping (ReleaseCheck.Result?, String) async -> Void
        ) {
            self.defaults = defaults
            self.installed = installed
            self.lookup = lookup
            self.canPresent = canPresent
            self.present = present
        }

        deinit {
            schedule?.cancel()
            check?.cancel()
        }

        var automatic: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        var checking: Bool { check != nil }
        var checkTitle: String { updateString(checking ? "checking" : "check") }
        var canCheck: Bool { check == nil && canPresent() }

        func addItem(to menu: NSMenu) {
            let manual = menu.addItem(withTitle: checkTitle, action: #selector(checkNow), keyEquivalent: "")
            manual.target = self
            manualItem = manual
        }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { canCheck }

        @objc func toggleAutomatic() {
            defaults.set(!automatic, forKey: Self.enabledKey)
            if !automatic && automaticRequest {
                check?.cancel()
                check = nil
            } else {
                NotificationCenter.default.post(name: Self.changed, object: self)
            }
            start()
        }

        // One delayed task handles both short launches and a reader left open for days.
        func start() {
            schedule?.cancel()
            guard automatic, check == nil, !installed.isEmpty else { return }
            let delay = max(15, remainingDelay)
            schedule = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.checkIfDue()
            }
        }

        private var remainingDelay: TimeInterval {
            guard let last = defaults.object(forKey: Self.lastCheckKey) as? Date else { return 0 }
            let elapsed = Date().timeIntervalSince(last)
            return elapsed >= 0 ? max(0, 86400 - elapsed) : 0
        }

        func checkIfDue() {
            guard automatic else { return }
            guard remainingDelay == 0 else {
                start()
                return
            }
            begin(automatically: true)
        }

        @objc func checkNow() { begin(automatically: false) }

        private func begin(automatically: Bool) {
            guard check == nil else { return }
            schedule?.cancel()
            defaults.set(Date(), forKey: Self.lastCheckKey)
            automaticRequest = automatically
            check = Task { [weak self, installed, lookup] in
                let result = try? await lookup(installed)
                guard !Task.isCancelled else { return }
                defer {
                    if !Task.isCancelled {
                        self?.check = nil
                        self?.start()
                    }
                }
                if automatically {
                    guard case .available = result else { return }
                }
                // Avoid interrupting an open chooser, an editor sheet or another application.
                while self?.canPresent() == false {
                    do { try await Task.sleep(for: .seconds(NSApp.isActive ? 1 : 15)) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                self.automaticRequest = false
                await self.present(result, installed)
            }
        }

        static func resultAlert(_ result: ReleaseCheck.Result?, installed: String) -> NSAlert {
            let alert = NSAlert()
            alert.alertStyle = .informational
            switch result {
            case .unpublished:
                alert.messageText = updateString("unpublished")
                alert.informativeText = updateString("unpublished.detail")
            case .current:
                alert.messageText = updateString("current")
                alert.informativeText = String(format: updateString("current.detail"), installed)
            case .none:
                alert.alertStyle = .warning
                alert.messageText = updateString("failed")
                alert.informativeText = updateString("failed.detail")
            case .available(let version, let download):
                alert.messageText = String(format: updateString("available"), version)
                alert.informativeText = String(
                    format: updateString(download == nil ? "unverified" : "offer"), installed)
                if download != nil {
                    alert.accessoryView = CopyableAlertValue(Self.homebrewUpgrade, command: true)
                    alert.addButton(withTitle: updateString("download"))
                }
                alert.addButton(withTitle: updateString("notes"))
                alert.addButton(withTitle: updateString("later")).keyEquivalent = "\u{1b}"
                return alert
            }
            alert.addButton(withTitle: updateString("ok"))
            return alert
        }

        private static func showResult(_ result: ReleaseCheck.Result?, installed: String) async {
            let response = resultAlert(result, installed: installed).runModal()
            await respond(to: result, with: response, browser: .shared)
        }

        static func respond(
            to result: ReleaseCheck.Result?, with response: NSApplication.ModalResponse, browser: ProblemReporter
        ) async {
            guard case .available(let version, let download) = result else { return }
            if response == .alertFirstButtonReturn, let download {
                await download.present()
            } else if response == (download == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
                let releases = "https://github.com/sebastianwessel/markdown-viewer/releases/tag/v"
                if let url = URL(string: releases + version) { browser.openBrowser(url, fallback: url) }
            }
        }
    }
#endif
