#if !APP_STORE
import AppKit

private func updateString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "Update")
}

@MainActor
final class UpdateController: NSObject, NSMenuItemValidation {
    private static let enabledKey = "AutomaticallyCheckForUpdates"
    private static let lastCheckKey = "LastUpdateCheck"
    private let defaults: UserDefaults
    private let lookup: (String) async throws -> ReleaseCheck.Result
    private let present: (ReleaseCheck.Result?, String) async -> Void
    private let canPresent: () -> Bool
    private let installed: String
    private var schedule: Task<Void, Never>?
    private var check: Task<Void, Never>?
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

    private var automatic: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    func addItems(to menu: NSMenu) {
        let manual = menu.addItem(withTitle: updateString("check"), action: #selector(checkNow), keyEquivalent: "")
        manual.target = self
        manualItem = manual
        let toggle = menu.addItem(
            withTitle: updateString("automatic"), action: #selector(toggleAutomatic(_:)), keyEquivalent: "")
        toggle.target = self
        toggle.state = automatic ? .on : .off
        toggle.toolTip = updateString("schedule")
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkNow) { return check == nil && canPresent() }
        return true
    }

    @objc private func toggleAutomatic(_ sender: NSMenuItem) {
        defaults.set(!automatic, forKey: Self.enabledKey)
        sender.state = automatic ? .on : .off
        if !automatic && automaticRequest {
            check?.cancel()
            check = nil
            manualItem?.title = updateString("check")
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

    @objc private func checkNow() { begin(automatically: false) }

    private func begin(automatically: Bool) {
        guard check == nil else { return }
        schedule?.cancel()
        defaults.set(Date(), forKey: Self.lastCheckKey)
        automaticRequest = automatically
        manualItem?.title = updateString("checking")
        check = Task { [weak self, installed, lookup] in
            let result = try? await lookup(installed)
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self?.check = nil
                    self?.manualItem?.title = updateString("check")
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
            self.manualItem?.title = updateString("check")
            await self.present(result, installed)
        }
    }

    private static func showResult(_ result: ReleaseCheck.Result?, installed: String) async {
        let alert = NSAlert()
        switch result {
        case .unpublished:
            alert.messageText = updateString("unpublished")
            alert.informativeText = updateString("unpublished.detail")
        case .current:
            alert.messageText = updateString("current")
            alert.informativeText = String(format: updateString("current.detail"), installed)
        case .none:
            alert.messageText = updateString("failed")
            alert.informativeText = updateString("failed.detail")
        case .available(let version, let download):
            alert.messageText = String(format: updateString("available"), version)
            alert.informativeText = String(format: updateString(download == nil ? "unverified" : "offer"), installed)
            if download != nil { alert.addButton(withTitle: updateString("download")) }
            let notes = alert.addButton(withTitle: updateString("notes"))
            alert.addButton(withTitle: updateString("later")).keyEquivalent = "\u{1b}"
            let response = alert.runModal()
            if response == .alertFirstButtonReturn, let download {
                await download.present()
            } else if response == (notes === alert.buttons.first ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
                let releases = "https://github.com/sebastianwessel/markdown-viewer/releases/tag/v"
                if let url = URL(string: releases + version) { NSWorkspace.shared.open(url) }
            }
            return
        }
        alert.addButton(withTitle: updateString("ok"))
        alert.runModal()
    }
}
#endif
