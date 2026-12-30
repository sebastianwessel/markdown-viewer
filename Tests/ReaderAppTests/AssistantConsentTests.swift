#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class AssistantConsentTests: XCTestCase {
        private func request(
            _ provider: AssistantProvider = .codex, _ scope: AssistantConversation.Scope = .document,
            mode: AssistantPermission.Mode = .ask, question: Bool = true, focused: Bool = false,
            expanding: Bool = false, writer: Bool = false
        ) -> AssistantConsent.Request {
            let singleUse = AssistantConsent.requiresSingleUse(
                scope: scope, mode: mode, focused: focused, expanding: expanding, writer: writer)
            return AssistantConsent.Request(
                installation: .init(provider: provider, executable: URL(fileURLWithPath: "/test-provider")),
                mode: mode, scope: scope, singleUse: singleUse, ordinaryQuestion: question)
        }

        func testChatGrantCannotAuthorizeAnotherRecipientAnalysisOrExpandedDraft() {
            var consent = AssistantConsent()
            let ordinary = request()
            XCTAssertEqual(consent.decision(for: ordinary), .askChat)
            consent.confirmed(ordinary)
            XCTAssertEqual(consent.decision(for: ordinary), .allowed)
            XCTAssertEqual(consent.decision(for: request(.claude)), .askChat)
            XCTAssertEqual(consent.decision(for: request(question: false)), .askChat)
            XCTAssertEqual(consent.decision(for: request(focused: true)), .askOnce)
            XCTAssertEqual(consent.decision(for: request(expanding: true)), .askOnce)
            XCTAssertEqual(consent.decision(for: request(mode: .never)), .blocked)
            XCTAssertEqual(consent.decision(for: request(mode: .connected, expanding: true)), .allowed)
            consent.clear(.document)
            XCTAssertEqual(consent.decision(for: ordinary), .askChat)
        }

        func testRevokingOneProviderClearsItsGrantsAcrossAllScopesOnly() {
            var consent = AssistantConsent()
            let document = request()
            let selection = request(.codex, .selection)
            let other = request(.claude, .selection)
            for approval in [document, selection, other] { consent.confirmed(approval) }
            consent.revoke(.codex)
            XCTAssertEqual(consent.decision(for: document), .askChat)
            XCTAssertEqual(consent.decision(for: selection), .askChat)
            XCTAssertEqual(consent.decision(for: other), .allowed)
            consent.clear()
            XCTAssertEqual(consent.decision(for: other), .askChat)
        }

        func testConnectedCoversUserRequestsWithoutGrantingOtherProvidersOrWideningLegacyAccess() {
            var consent = AssistantConsent()
            for scope in [AssistantConversation.Scope.project, .selection, .notes, .checkpoint, .feedback, .draft] {
                for mode in [AssistantPermission.Mode.ask, .always, .connected, .never] {
                    let approval = request(.codex, scope, mode: mode, question: false, writer: true)
                    let expected: AssistantConsent.Decision =
                        mode == .never ? .blocked : mode == .connected ? .allowed : .askOnce
                    XCTAssertEqual(consent.decision(for: approval), expected)
                    consent.confirmed(approval)
                    XCTAssertFalse(consent.contains(.codex, for: scope))
                }
            }
            XCTAssertEqual(consent.decision(for: request(.claude)), .askChat)
        }
    }
#endif
