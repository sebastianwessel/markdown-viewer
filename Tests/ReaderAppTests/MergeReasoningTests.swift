#if !APP_STORE
    import SwiftUI
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class MergeReasoningTests: XCTestCase {
        // Literal synthetic excerpts, independent of the current checkout and
        // working files. The private identity must be absent even in live mode.
        private var atlas: MergeReasoningContext { Self.sample }
        private static let sample = MergeReasoningContext(
            id: "local-only-review-id",
            original: "The alarm fires after five consecutive complete minutes above 2% in eu-west.\n",
            proposed: "The alarm fires after five consecutive complete minutes at or above 2% in eu-west.\n",
            team:
                "The alarm fires after five consecutive complete minutes above 2% in eu-west. Each minute must include at least one eligible search.\n"
        )
        private let reply = """
            {"impact":"Only the proposed rule counts exactly 2%.","question":"Should exactly 2% count?",
            "proposedQuote":"at or above 2%","teamQuote":"minutes above 2%",
            "proposedDraft":"Count minutes at or above 2% with an eligible search.",
            "teamDraft":"Count minutes above 2% with an eligible search."}
            """

        private func services() throws -> ReviewAssistant.Services {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
            return Self.services(defaults: defaults)
        }

        private static func services(defaults: UserDefaults) -> ReviewAssistant.Services {
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            XCTAssertTrue(LiveCodex.options.save(for: .codex, defaults: defaults))
            var services = ReviewAssistant.Services()
            services.defaults = defaults
            services.availability = { .unsupported }
            services.discover = { [.init(provider: .codex, executable: URL(fileURLWithPath: "/synthetic/codex"))] }
            services.answer = { _, _ in
                XCTFail("Unapproved prompt")
                throw CancellationError()
            }
            services.confirm = { _, _ in
                XCTFail("Unexpected confirmation")
                return .cancel
            }
            services.localAnswer = { _ in
                XCTFail("Unexpected local request")
                throw CancellationError()
            }
            return services
        }

        private static func wait(_ seconds: Int = 6, until ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            while !ready() {
                guard ContinuousClock.now < deadline else { throw CocoaError(.userCancelled) }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        private static func mount(_ session: MergeReasoningSession) async throws -> (NSWindow, NSButton) {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: .init(x: 80, y: 80, width: 420, height: 480),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(
                rootView: MergeReasoningPanel(session: session) { _ in
                    XCTFail("An explanation cannot choose an edit")
                })
            window.contentView = view
            window.orderFront(nil)
            func find(_ view: NSView) -> NSButton? {
                if view.identifier?.rawValue == "MergeReasoningAction" { return view as? NSButton }
                for child in view.subviews {
                    if let button = find(child) { return button }
                }
                return nil
            }
            do {
                try await Self.wait { !session.scanning && find(view) != nil }
                let button = try XCTUnwrap(find(view))
                XCTAssertNil(session.request)
                XCTAssertEqual(button.title, mergeReasoningString("explain"))
                XCTAssertTrue(button.isEnabled)
                return (window, button)
            } catch {
                window.close()
                throw error
            }
        }

        func testPromptAndValidationStayInsideOneDecision() throws {
            XCTAssertFalse(atlas.prompt.contains(atlas.id))
            XCTAssertFalse(atlas.preview.contains(atlas.id))
            XCTAssertTrue(atlas.prompt.contains(AssistantLanguage.instruction))
            let json = try XCTUnwrap(atlas.prompt.components(separatedBy: "\n").last)
            let fields = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
            XCTAssertEqual(fields, ["original": atlas.original, "proposed": atlas.proposed, "team": atlas.team])
            for value in fields.values { XCTAssertTrue(atlas.preview.contains(value)) }
            let valid = try XCTUnwrap(atlas.checked(reply))
            XCTAssertNotNil(valid.proposedDraft)
            XCTAssertNotNil(valid.teamDraft)
            XCTAssertNil(atlas.checked(reply.replacingOccurrences(of: "minutes above 2%", with: "at or above 2%")))
            XCTAssertNil(atlas.checked(reply.replacingOccurrences(of: "exactly 2%", with: "exactly 3%")))
            XCTAssertNil(atlas.checked("The maintainer approved the change."))
            for unsafe in ["<<<<<<< HEAD", "use 8 seconds", "![a](file:///old)", "data:image/svg+xml"] {
                let revised = reply.replacingOccurrences(of: try XCTUnwrap(valid.teamDraft), with: unsafe)
                let safe = try XCTUnwrap(atlas.checked(revised))
                XCTAssertNil(safe.teamDraft)
                XCTAssertEqual(safe.proposedDraft, valid.proposedDraft)
            }
            let repeated = MergeReasoningContext(
                id: "b", original: "", proposed: atlas.proposed, team: atlas.team + atlas.team)
            XCTAssertNil(repeated.checked(reply))
            let large = MergeReasoningContext(
                id: "c", original: "", proposed: String(repeating: "a", count: 25000), team: "b")
            XCTAssertTrue(large.prompt.isEmpty)
        }

        func testMountedAskEscapeCancelRetryAndSettingsChange() async throws {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
            var services = try services()
            let present = ReviewAssistant.Services().confirm
            var alert: NSAlert?
            var calls = 0
            let reply = self.reply
            services.confirm = { sheet, window in
                alert = sheet
                return await present(sheet, window)
            }
            services.answer = { _, tool in
                XCTAssertTrue(LiveCodex.permits(tool))
                calls += 1
                return reply
            }
            let session = MergeReasoningSession(context: atlas, services: services)
            let (window, button) = try await Self.mount(session)
            defer {
                session.stop()
                window.close()
            }
            XCTAssertEqual(calls, 0)
            for attempt in 0...3 {
                alert = nil
                button.performClick(nil)
                try await Self.wait { alert?.window.sheetParent != nil }
                let sheet = try XCTUnwrap(alert)
                XCTAssertNil(sheet.window.defaultButtonCell)
                XCTAssertEqual(sheet.buttons.first?.keyEquivalent, "")
                XCTAssertEqual(sheet.buttons.first?.title, assistantString("Send Once"))
                XCTAssertTrue(sheet.informativeText.contains(LiveCodex.model))
                switch attempt {
                case 0:
                    let escape = try XCTUnwrap(
                        NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: sheet.window.windowNumber, context: nil, characters: "\u{1b}",
                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                    XCTAssertTrue(sheet.window.performKeyEquivalent(with: escape))
                case 1:
                    try XCTUnwrap(sheet.buttons.last).performClick(nil)
                case 2:
                    XCTAssertTrue(AssistantModelOptions().save(for: .codex, defaults: services.defaults))
                    try XCTUnwrap(sheet.buttons.first).performClick(nil)
                default:
                    try XCTUnwrap(sheet.buttons.first).performClick(nil)
                }
                try await Self.wait { session.request == nil && window.attachedSheet == nil }
                XCTAssertEqual(calls, attempt == 3 ? 1 : 0)
                XCTAssertEqual(session.permission?.mode, .ask)
                XCTAssertTrue(LiveCodex.options.save(for: .codex, defaults: services.defaults))
            }
            XCTAssertEqual(session.answer, atlas.checked(reply))
        }

        func testSupersededReviewCannotAuthorizeAnEarlierSheet() async throws {
            var services = try services()
            var current = true
            var context = atlas
            context.isCurrent = { current }
            services.confirm = { _, _ in
                current = false
                return .alertFirstButtonReturn
            }
            let session = MergeReasoningSession(context: context, services: services)
            let (window, button) = try await Self.mount(session)
            defer { window.close() }
            button.performClick(nil)
            try await Self.wait { !current && session.request == nil }
            XCTAssertNil(session.answer)
        }

        func testConnectedCanStopAndRetryWithoutRestoringLateAnswer() async throws {
            var services = try services()
            let permission = AssistantPermission(provider: .codex, defaults: services.defaults)
            permission.mode = .connected
            var pending: CheckedContinuation<String, Never>?
            var calls = 0
            let reply = self.reply
            services.answer = { _, _ in
                calls += 1
                if calls == 1 { return await withCheckedContinuation { pending = $0 } }
                if calls == 2 { throw AssistantRunner.Failure.network }
                return reply
            }
            let session = MergeReasoningSession(context: atlas, services: services)
            let (window, button) = try await Self.mount(session)
            defer {
                pending?.resume(returning: "")
                session.stop()
                window.close()
            }
            button.performClick(nil)
            try await Self.wait { pending != nil && button.title == assistantString("Stop") }
            button.performClick(nil)
            XCTAssertNil(session.request)
            permission.mode = .always
            button.performClick(nil)
            try await Self.wait { session.request == nil && session.retry }
            XCTAssertEqual(session.message, assistantString("Check your connection, then try again."))
            button.performClick(nil)
            try await Self.wait { session.answer != nil }
            pending?.resume(returning: "stale")
            pending = nil
            await Task.yield()
            XCTAssertEqual(session.answer, atlas.checked(reply))
            permission.mode = .never
            session.explain(from: button)
            XCTAssertNil(session.request)
            XCTAssertEqual(calls, 3)
        }

        func testSetupFailuresOfferRecoveryUntilTheNextScan() async throws {
            var services = try services()
            AssistantPermission(provider: .codex, defaults: services.defaults).mode = .connected
            let cases: [(AssistantRunner.Failure, String, Bool)] = [
                (.signIn, "setup.signIn", true), (.installation, "setup.changed", true),
                (.usageLimit, "Usage limit reached. Try later or choose another assistant.", false),
            ]
            for (failure, message, setup) in cases {
                services.answer = { _, _ in throw failure }
                let session = MergeReasoningSession(context: atlas, services: services)
                let (window, button) = try await Self.mount(session)
                defer { window.close() }
                button.performClick(nil)
                try await Self.wait { session.request == nil && session.message != nil }
                XCTAssertEqual(session.message, assistantString(message))
                XCTAssertEqual(session.needsSetup, setup)
                XCTAssertFalse(session.retry)
                await session.scan()
                XCTAssertFalse(session.needsSetup)
                XCTAssertEqual(session.message == nil, setup)
            }
        }

        func testMissingDefaultRequiresChoiceAndLocalAnswerCannotFollowASwitch() async throws {
            var services = try services()
            services.availability = { .available }
            services.discover = { [.init(provider: .claude, executable: URL(fileURLWithPath: "/synthetic/claude"))] }
            var prompts = [String]()
            let reply = self.reply
            services.localAnswer = { text in
                prompts.append(text)
                return reply
            }
            let session = MergeReasoningSession(context: atlas, services: services)
            await session.scan()
            XCTAssertNil(session.selected)
            XCTAssertNotNil(session.unavailable)
            session.select(.onDevice)
            let (window, button) = try await Self.mount(session)
            defer { window.close() }
            XCTAssertTrue(prompts.isEmpty)
            button.performClick(nil)
            try await Self.wait { session.answer != nil }
            XCTAssertEqual(prompts, [atlas.prompt])
            session.select(.external(.claude))
            XCTAssertNil(session.answer)
            XCTAssertEqual(session.permission?.mode, .ask)
            XCTAssertNil(session.request)
        }

        static func liveAnswer(_ context: MergeReasoningContext) async throws -> MergeReasoningContext.Answer {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_VIEWER_LIVE_MERGE_CODEX"] == "1",
                "Opt in to one synthetic Atlas request to Codex.")
            // The delivery test constructs a real local conflict. Check the
            // allowed bytes independently of fixture files before any send.
            let line =
                "The alarm fires after **five consecutive complete minutes above 2%** in eu-west. Count failed user searches once, after all internal retries. Exclude health checks and rejected inputs. A failure is an eligible search that times out or returns a 5xx code.\n"
            let allowed = [
                [sample.original, sample.proposed, sample.team],
                [
                    line, line.replacingOccurrences(of: "minutes above 2%", with: "minutes at or above 2%"),
                    line.replacingOccurrences(
                        of: "in eu-west. Count",
                        with: "in eu-west. Each minute must include at least one eligible search. Count"),
                ],
            ]
            let excerpts = [context.original, context.proposed, context.team]
            guard allowed.contains(where: { $0.elementsEqual(excerpts) { $0.utf8.elementsEqual($1.utf8) } }) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var services = Self.services(defaults: defaults)
            let expected = context.prompt
            let expectedPreview = context.preview
            var approved = false
            var called = false
            services.discover = { AssistantInstallation.discover().filter { $0.provider == .codex } }
            services.confirm = { alert, _ in
                guard !approved, !called, alert.messageText.contains("OpenAI"),
                    alert.informativeText.contains(LiveCodex.model),
                    alert.buttons.first?.title == assistantString("Send Once"),
                    expectedPreview.contains(context.proposed), expectedPreview.contains(context.team),
                    expectedPreview.contains(context.original), !expectedPreview.contains(context.id)
                else { return .cancel }
                approved = true
                return .alertFirstButtonReturn
            }
            services.answer = { prompt, tool in
                guard approved, !called, LiveCodex.permits(tool),
                    prompt.utf8.elementsEqual(expected.utf8), !prompt.contains(context.id)
                else { throw CocoaError(.fileReadNoPermission) }
                called = true
                let start = ContinuousClock.now
                defer { print("Atlas conflict", LiveCodex.model, "low", start.duration(to: .now)) }
                return try await AssistantRunner.answer(prompt, using: tool)
            }
            let session = MergeReasoningSession(context: context, services: services)
            let (window, button) = try await Self.mount(session)
            defer {
                session.stop()
                window.close()
            }
            XCTAssertFalse(approved || called)
            button.performClick(nil)
            try await Self.wait(130) { session.request == nil }
            XCTAssertTrue(approved && called)
            let answer = try XCTUnwrap(session.answer, session.message ?? "No verified response")
            print("Atlas impact", answer.impact, answer.question)
            return answer
        }

        func testLiveCodexAtlasConflict() async throws {
            let answer = try await Self.liveAnswer(atlas)
            XCTAssertTrue(answer.proposedQuote.contains("at or above 2%"))
            XCTAssertTrue(answer.teamQuote.contains("above 2%"))
            let proposed = try XCTUnwrap(answer.proposedDraft)
            let team = try XCTUnwrap(answer.teamDraft)
            print("Conditional drafts", proposed, team)
            XCTAssertTrue(proposed.contains("at or above 2%") && proposed.contains("eligible search"))
            XCTAssertTrue(
                team.contains("above 2%") && !team.contains("at or above 2%") && team.contains("eligible search"))
        }
    }
#endif
