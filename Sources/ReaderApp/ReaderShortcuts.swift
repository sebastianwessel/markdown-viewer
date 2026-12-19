import AppIntents
import Foundation

enum ReaderShortcutAction: Equatable, Sendable {
    case ask(String)
    case summarize
    case outline
}

/// Route to the active reader only. No document text, selection, chat reply
/// or file URL is returned to Shortcuts or Siri.
@MainActor
enum ReaderShortcutRouter {
    static var handle: ((ReaderShortcutAction) -> Bool)?

    static func perform(_ action: ReaderShortcutAction) throws {
        try Task.checkCancellation()
        guard handle?(action) == true else { throw ShortcutUnavailable() }
    }

    private struct ShortcutUnavailable: LocalizedError {
        var errorDescription: String? {
            String(
                localized: "Open a document and finish any dialogs or pending chat requests, then try again.",
                table: "ReaderShortcuts")
        }
    }
}

struct AskAboutDocumentIntent: AppIntent {
    static let title = LocalizedStringResource("Ask About Document", table: "ReaderShortcuts")
    static let description = IntentDescription(
        LocalizedStringResource(
            "Draft a question in the active reader. You choose when to send it.", table: "ReaderShortcuts"))
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true

    @available(macOS 26, *)
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: LocalizedStringResource("Question", table: "ReaderShortcuts"))
    var question: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        try ReaderShortcutRouter.perform(.ask(question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))
        return .result()
    }
}

struct SummarizeDocumentIntent: AppIntent {
    static let title = LocalizedStringResource("Summarize Document", table: "ReaderShortcuts")
    static let description = IntentDescription(
        LocalizedStringResource(
            "Prepare a summary request in Chat for you to review and send.", table: "ReaderShortcuts"))
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true

    @available(macOS 26, *)
    static var supportedModes: IntentModes { .foreground }

    @MainActor
    func perform() async throws -> some IntentResult {
        try ReaderShortcutRouter.perform(.summarize)
        return .result()
    }
}

struct ShowOutlineIntent: AppIntent {
    static let title = LocalizedStringResource("Show Outline", table: "ReaderShortcuts")
    static let description = IntentDescription(
        LocalizedStringResource("Show the headings of the current document.", table: "ReaderShortcuts"))
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true

    @available(macOS 26, *)
    static var supportedModes: IntentModes { .foreground }

    @MainActor
    func perform() async throws -> some IntentResult {
        try ReaderShortcutRouter.perform(.outline)
        return .result()
    }
}
