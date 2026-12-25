import AppKit

private func reportString(_ key: String) -> String {
    localized(key, table: "ProblemReporter")
}

/// The only information allowed to cross the browser boundary. Keep this
/// independent of Error, the reader window and the user's documents.
struct ProblemReport {
    enum Area: String, CaseIterable {
        case general = "General"
        case opening = "Opening a document"
        case notes = "Notes"
        case editing = "Opening an external editor"

        var identifier: String {
            switch self {
            case .general: "general"
            case .opening: "open"
            case .notes: "notes"
            case .editing: "editor"
            }
        }
    }

    /// Avoid transporting arbitrary error domains, codes, descriptions or userInfo.
    struct Failure {
        let identifier: String

        init?(_ error: NSError) {
            guard error.domain == NSCocoaErrorDomain else { return nil }
            let known: [CocoaError.Code] = [
                .fileReadNoPermission, .fileReadCorruptFile, .fileReadNoSuchFile, .fileReadTooLarge,
                .fileReadUnknownStringEncoding, .fileReadInapplicableStringEncoding, .fileWriteNoPermission,
                .fileWriteFileExists, .fileWriteOutOfSpace, .fileWriteVolumeReadOnly,
            ]
            guard let code = known.first(where: { $0.rawValue == error.code }) else { return nil }
            identifier = "cocoa-\(code.rawValue)"
        }
    }

    let area: Area
    let diagnosticID: String?
    let version: String
    let system: String

    init(
        area: Area, failure: Failure? = nil,
        version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        build: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
        os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) {
        self.area = area
        diagnosticID = failure.map { "\(area.identifier)/\($0.identifier)" }
        self.version = "\(Self.numericVersion(version)) (\(Self.numericVersion(build)))"
        #if arch(arm64)
            let architecture = "arm64"
        #elseif arch(x86_64)
            let architecture = "x86_64"
        #else
            let architecture = "unknown"
        #endif
        system = "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(architecture)"
    }

    private static func numericVersion(_ value: String?) -> String {
        guard let value, value.utf8.count <= 32,
            value.wholeMatch(of: #/[0-9]+(?:\.[0-9]+){0,2}/#) != nil
        else { return "unknown" }
        return value
    }

    private var context: String {
        [area.rawValue, diagnosticID].compactMap { $0 }.joined(separator: " · ")
    }

    var preview: String {
        "Markdown Viewer \(version)\n\(system)\n\(reportString(area.rawValue))"
            + (diagnosticID.map { "\n\($0)" } ?? "")
    }

    var issueURL: URL {
        // Field names match the IDs in .github/ISSUE_TEMPLATE/bug_report.yml.
        // Leave the title, problem and reproduction steps for the user to fill in on GitHub.
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "github.com"
        parts.path = "/sebastianwessel/markdown-viewer/issues/new"
        parts.queryItems = [
            URLQueryItem(name: "template", value: "bug_report.yml"),
            URLQueryItem(name: "version", value: version),
            URLQueryItem(name: "macos", value: system),
            URLQueryItem(name: "context", value: "Markdown Viewer · \(context)"),
        ]
        return parts.url!
    }
}

@MainActor
final class ProblemReporter: NSObject {
    static let shared = ProblemReporter()
    static var helpTitle: String { reportString("Help") }
    private let run: @MainActor (NSAlert) -> NSApplication.ModalResponse
    private let open: @MainActor (URL) -> Bool

    init(
        run: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
        open: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.run = run
        self.open = open
    }

    func addItems(to menu: NSMenu) {
        menu.addItem(
            withTitle: reportString("Markdown Viewer User Guide"), action: #selector(openGuide), keyEquivalent: ""
        )
        .target = self
        menu.addItem(withTitle: reportString("Privacy Policy"), action: #selector(openPrivacy), keyEquivalent: "")
            .target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: reportString("Report a Problem…"), action: #selector(reportProblem), keyEquivalent: "")
            .target = self
    }

    @objc private func openGuide() {
        let guide = URL(string: "https://sebastianwessel.github.io/markdown-viewer/guide.html")!
        openBrowser(guide, fallback: guide)
    }

    @objc private func openPrivacy() {
        let policy = URL(string: "https://sebastianwessel.github.io/markdown-viewer/privacy.html")!
        openBrowser(policy, fallback: policy)
    }

    @objc private func reportProblem() {
        review(.general)
    }

    /// Keep actionable system recovery choices. Offer a reporting shortcut
    /// on ordinary errors, without passing the error object to the reporter.
    func present(_ error: Error, during area: ProblemReport.Area, in window: NSWindow? = nil) {
        let local = error as NSError
        if local.recoveryAttempter != nil || local.localizedRecoveryOptions != nil
            || (local.domain == NSCocoaErrorDomain && local.code == NSUserCancelledError)
        {
            if let window {
                window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            } else {
                NSApp.presentError(error)
            }
            return
        }
        let failure = ProblemReport.Failure(local)
        // A button added to NSAlert(error:) can replace its implicit OK
        // button. Declare both explicitly so Return always dismisses the error.
        let alert = NSAlert()
        alert.messageText = local.localizedDescription
        alert.informativeText = [local.localizedFailureReason, local.localizedRecoverySuggestion]
            .compactMap { $0 }
            .filter { !alert.messageText.contains($0) }
            .joined(separator: "\n")
        alert.addButton(withTitle: reportString("OK"))
        alert.addButton(withTitle: reportString("Report a Problem…"))
        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertSecondButtonReturn else { return }
                self?.review(area, failure: failure)
            }
        } else if run(alert) == .alertSecondButtonReturn {
            review(area, failure: failure)
        }
    }

    private func review(_ area: ProblemReport.Area, failure: ProblemReport.Failure? = nil) {
        let report = ProblemReport(area: area, failure: failure)
        let preview = NSAlert()
        preview.alertStyle = .informational
        preview.messageText = reportString("Review your report")
        preview.informativeText = [reportString("intro"), report.preview, reportString("privacy")].joined(
            separator: "\n\n")
        preview.addButton(withTitle: reportString("Open GitHub"))
        preview.addButton(withTitle: reportString("Cancel")).keyEquivalent = "\u{1b}"
        guard run(preview) == .alertFirstButtonReturn else { return }
        openBrowser(
            report.issueURL, fallback: URL(string: "https://github.com/sebastianwessel/markdown-viewer/issues")!)
    }

    func openBrowser(_ url: URL, fallback: URL) {
        guard !open(url) else { return }
        _ = run(Self.browserError(fallback))
    }

    /// Only the safe fallback address belongs on the clipboard, never a prefilled report.
    static func browserError(_ fallback: URL) -> NSAlert {
        let failure = NSAlert()
        failure.messageText = reportString("browserError")
        failure.accessoryView = CopyableAlertValue(fallback.absoluteString)
        return failure
    }
}
