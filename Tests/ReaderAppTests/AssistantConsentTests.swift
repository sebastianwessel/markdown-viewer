#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class AssistantConsentTests: XCTestCase {
        private func request(
            _ provider: AssistantProvider = .codex, _ scope: AssistantConversation.Scope = .document,
            mode: AssistantPermission.Mode = .ask, question: Bool = true, focused: Bool = false,
            expanding: Bool = false, writer: Bool = false, checked: AssistantProject? = nil
        ) -> AssistantConsent.Request {
            let singleUse = AssistantConsent.requiresSingleUse(
                scope: scope, mode: mode, focused: focused, expanding: expanding, writer: writer,
                verifiedExploration: checked)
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
            XCTAssertEqual(consent.decision(for: request(mode: .connected, expanding: true)), .askOnce)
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

        func testConnectedExemptsOnlyCheckedSavedExplorePassages() throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
            let bytes = Data("Pin\nPrivate detail".utf8)
            try bytes.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let pin = AssistantPassage(url: url, bytes: bytes, range: NSRange(location: 0, length: 3))
            let saved = try XCTUnwrap(AssistantProject(passages: [pin]))
            let draft = try XCTUnwrap(AssistantProject(passages: [pin], pinnedRevision: "Draft"))
            let file = try XCTUnwrap(AssistantProject([url]))
            var consent = AssistantConsent()
            XCTAssertEqual(consent.decision(for: request(.codex, .project, mode: .connected, checked: saved)), .allowed)
            XCTAssertEqual(consent.decision(for: request(.codex, .project, mode: .always, checked: saved)), .askOnce)
            for approval in [
                request(.codex, .project, mode: .connected, checked: draft),
                request(.codex, .project, mode: .connected, checked: file),
                request(.codex, .project, mode: .connected),
                request(.codex, .selection, mode: .connected, writer: true),
                request(.codex, .notes, mode: .connected),
                request(.codex, .checkpoint, mode: .connected),
                request(.codex, .feedback, mode: .connected),
            ] {
                XCTAssertEqual(consent.decision(for: approval), .askOnce)
                consent.confirmed(approval)
                XCTAssertFalse(consent.contains(.codex, for: approval.scope))
            }
        }
    }
#endif
