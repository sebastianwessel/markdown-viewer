import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantProjectSearchTests: XCTestCase {
    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<500 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No UI update")
    }

    private func sample() throws -> AssistantRelatedContext {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = temporary.appendingPathComponent("Field operations", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: temporary) }
        let doc = root.appendingPathComponent("pilot.md")
        let source = "For gateway requests, set ATLAS_TIMEOUT to 30 seconds."
        try Data(source.utf8).write(to: doc)
        for (path, text) in [
            ("ops/budget.md", "Recovery\nCheck ATLAS_TIMEOUT on the gateway before restarting."),
            ("weather.md", "Prepare for rain."),
            ("vendor/doc.md", "vendor"), (".private/x.md", "hidden"), ("nested/plan.md", "foreign"),
            ("nested/.git", "invalid"),
        ] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.md"), withDestinationURL: doc)
        return AssistantRelatedContext(document: doc, source: source, root: root, included: [doc])
    }

    func testCoverageDistinguishesReadLimitsFromSampledSearch() throws {
        let context = try sample()
        let bounded = try AssistantProjectSearch.scan(context, focus: nil, limit: 1)
        XCTAssertTrue(bounded.coverage.limited)
        XCTAssertFalse(bounded.sampled)
        XCTAssertTrue(bounded.coverage.summary.contains(knowledgeString("limited")))
        let coverage = KnowledgeCoverage(checked: 100)
        XCTAssertFalse(coverage.summary.contains(knowledgeString("sampled")))
        XCTAssertTrue(coverage.summary(sampled: true).contains(knowledgeString("sampled")))
        XCTAssertFalse(coverage.summary(sampled: true).contains(knowledgeString("limited")))
    }

    func testRanksUnlinkedFilesAndBindsSuggestionsToReviewedBytes() throws {
        let context = try sample()
        let search = try AssistantProjectSearch.scan(context, focus: "ATLAS_TIMEOUT")
        XCTAssertEqual(search.matches.map { $0.id.lastPathComponent }, ["budget.md", "weather.md"])
        XCTAssertTrue(try AssistantProjectSearch.scan(context, focus: nil, limit: 1).partial)
        let first = try XCTUnwrap(search.matches.first)
        XCTAssertTrue(first.excerpt.contains("ATLAS_TIMEOUT"))
        let check = try AssistantProjectSearch.Check(search, local: false)
        XCTAssertTrue(check.prompt.contains(AssistantLanguage.instruction))
        let local = try AssistantProjectSearch.Check(search, local: true)
        XCTAssertTrue(local.prompt.contains(AssistantLanguage.instruction))
        XCTAssertFalse(check.prompt.contains(context.root.path))
        let selected = try AssistantProjectSearch.Check(search, local: false, selection: [first.id])
        XCTAssertFalse(selected.prompt.contains("Prepare for rain"))
        XCTAssertEqual(selected.candidates.map(\.id), [first.id])
        XCTAssertFalse(check.prompt.contains("30 seconds"))
        let results = try check.suggestions(
            #"[{"id":1,"reason":"Same setting"},{"id":1,"reason":"Repeated"},{"id":9,"reason":"Outside"}]"#)
        XCTAssertEqual(results, [first.id: "Same setting"])
        XCTAssertThrowsError(try check.suggestions(#"[{"id":0,"reason":"No such file"}]"#))
        XCTAssertEqual(try check.suggestions("[]"), [:])
        XCTAssertTrue(first.current)
        try Data("changed".utf8).write(to: first.id)
        XCTAssertFalse(first.current)
    }

    func testLocalFocusStaysWholeAndExternalCheckStopsBeforeAnIncompleteSentence() throws {
        let context = try sample()
        let sentence = "The publishing team owns the handbook."
        let focus = sentence + " " + String(repeating: "確認事項 ", count: 160) + "Local ending."
        let search = try AssistantProjectSearch.scan(context, focus: focus)
        let file = try XCTUnwrap(search.matches.first)
        let local = try AssistantProjectSearch.Check(search, local: true, selection: [file.id])
        let external = try AssistantProjectSearch.Check(search, local: false, selection: [file.id])
        XCTAssertTrue(local.prompt.contains(focus))
        XCTAssertTrue(external.prompt.contains(sentence))
        XCTAssertFalse(external.prompt.contains("確認事項"))
        XCTAssertFalse(external.prompt.contains("Local ending"))
        for check in [local, external] {
            XCTAssertTrue(check.prompt.contains(file.excerpt))
            XCTAssertFalse(check.prompt.contains(context.root.path))
        }
    }

    func testLongModelResponseRetainsValidReasonsWithoutTrustingExtraIDsOrControlCharacters() throws {
        let search = try AssistantProjectSearch.scan(sample(), focus: "ATLAS_TIMEOUT")
        let file = try XCTUnwrap(search.matches.first)
        let check = try AssistantProjectSearch.Check(search, local: true, selection: [file.id])
        let detail = String(repeating: "この規則も確認してください。", count: 40)
        var reasons = (2...40).map { AssistantProjectSearch.Check.Suggestion(id: $0, reason: detail) }
        reasons.append(.init(id: 1, reason: "Hidden\u{0007}control"))
        reasons.append(.init(id: 1, reason: detail))
        let response = String(decoding: try JSONEncoder().encode(reasons), as: UTF8.self)
        XCTAssertEqual(try check.suggestions(response), [file.id: detail])
    }

    #if !APP_STORE
        func testManualInclusionRechecksGitAndKeepsIgnoredFilesOutOfChat() async throws {
            _ = NSApplication.shared
            let context = try sample()
            _ = try GitInspection().run(["init", "--quiet", "--template="], in: context.root)
            let host = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 720, height: 540), styleMask: [.titled], backing: .buffered,
                defer: false)
            host.isReleasedWhenClosed = false
            let sheet = AssistantProjectSearchSheet(
                context: context, provider: .onDevice, reply: false, assess: nil
            ) { _ in
                XCTFail("An ignored file should not be included")
                return true
            }
            defer {
                sheet.close()
                host.close()
            }
            sheet.present(on: host, focus: "ATLAS_TIMEOUT") {}
            for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
            let match = try XCTUnwrap(sheet.search?.matches.first { $0.id.lastPathComponent == "budget.md" })
            sheet.selection = [match.id]
            try Data("ops/\n".utf8).write(to: context.root.appendingPathComponent(".gitignore"))
            XCTAssertTrue(match.current)
            sheet.add()
            for _ in 0..<300 where sheet.adding { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(sheet.error, relatedString("filesChanged"))
            XCTAssertTrue(sheet.window.sheetParent === host)
            sheet.refresh()
            while sheet.refreshing { await Task.yield() }
            XCTAssertNil(sheet.error)
            XCTAssertTrue(sheet.selection.isEmpty)
            XCTAssertEqual(sheet.rows.matches.map { $0.id.lastPathComponent }, ["weather.md"])
        }

        func testGitInventoryRechecksIgnoredFilesBeforeSharing() async throws {
            let context = try sample()
            let git = GitInspection()
            _ = try git.run(["init", "--quiet", "--template="], in: context.root)
            try Data("weather.md\n".utf8).write(to: context.root.appendingPathComponent(".gitignore"))
            XCTAssertEqual(
                try AssistantProjectSearch.scan(context, focus: nil).matches.map { $0.id.lastPathComponent },
                ["budget.md"])
            let search = try AssistantProjectSearch.scan(context, focus: nil)
            let request = try AssistantProjectSearch.Check(search, local: false)
            try await request.validate(in: context)
            try Data("ops/\n".utf8).write(to: context.root.appendingPathComponent(".gitignore"))
            do {
                try await request.validate(in: context)
                XCTFail("Sharing stale results after ignore rules changed")
            } catch {}
        }

        func testConnectedRelatedCheckUsesOnlyChosenExcerptsWithoutAnotherPrompt() async throws {
            _ = NSApplication.shared
            let context = try sample()
            let chat = try XCTUnwrap(
                ReviewAssistant(document: context.document, markdown: context.source, diff: nil, selection: nil))
            let window = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 720, height: 540), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            defer {
                chat.close()
                window.close()
            }
            chat.relatedRoot = { context.root }
            chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .connected
            chat.services.availability = { .unavailable }
            chat.services.discover = {
                [AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub"))]
            }
            chat.services.confirm = { _, _ in
                XCTFail("Already connected")
                return .cancel
            }
            var prompts = [String]()
            chat.services.answer = { prompt, installation in
                XCTAssertEqual(installation.provider, .codex)
                prompts.append(prompt)
                return "[]"
            }
            chat.present(in: window)
            try await wait { chat.panel.ready }
            chat.findRelated()
            let sheet = try XCTUnwrap(chat.searchSheet)
            try await wait { sheet.search != nil }
            sheet.selection = [context.root.appendingPathComponent("ops/budget.md")]
            let check = try XCTUnwrap(sheet.search?.checks(local: false, selection: sheet.selection).first)
            XCTAssertTrue(prompts.isEmpty)
            sheet.check()
            try await wait { !sheet.checking }
            XCTAssertEqual(prompts, [check.prompt])
            XCTAssertNil(chat.project)
        }

        func testExternalExcerptCheckRequiresSeparateApprovalAndRevalidatesAfterConfirmation() async throws {
            _ = NSApplication.shared
            let context = try sample()
            let chat = try XCTUnwrap(
                ReviewAssistant(document: context.document, markdown: context.source, diff: nil, selection: nil))
            let window = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 720, height: 540), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            defer {
                chat.close()
                window.close()
            }
            chat.relatedRoot = { context.root }
            let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            chat.services.defaults = defaults
            let permission = AssistantPermission(provider: .codex, defaults: defaults)
            permission.mode = .always
            chat.services.availability = { .unavailable }
            chat.services.discover = {
                [AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/usr/bin/false"))]
            }
            var prompts = 0
            let file = context.root.appendingPathComponent("ops/budget.md")
            chat.services.confirm = { alert, _ in
                XCTAssertFalse(alert.showsSuppressionButton)
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                prompts += 1
                if prompts == 1 { return .alertSecondButtonReturn }
                do { try Data("new content".utf8).write(to: file) } catch { XCTFail("Fixture update failed") }
                return .alertFirstButtonReturn
            }
            chat.services.answer = { _, _ in
                XCTFail("Unapproved or stale request")
                return "[]"
            }
            chat.present(in: window)
            for _ in 0..<300 where !chat.panel.ready { try await Task.sleep(for: .milliseconds(10)) }
            chat.findRelated()
            let sheet = try XCTUnwrap(chat.searchSheet)
            for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
            sheet.selection = [file]
            for i in 1...2 {
                sheet.check()
                for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(prompts, i)
                XCTAssertNil(sheet.reasons)
            }
            XCTAssertNotNil(sheet.error)
            sheet.add()
            for _ in 0..<300 where sheet.adding { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(sheet.error, relatedString("filesChanged"))
            XCTAssertNil(chat.project)
            permission.mode = .never
            XCTAssertFalse(sheet.window.isVisible && sheet.window.sheetParent != nil)
        }
    #endif

    func testLocalChecksCoverEveryChosenFileAndRevalidateEarlierBatches() async throws {
        _ = NSApplication.shared
        let context = try sample()
        for index in 1...8 {
            try Data("点検エリア \(index) · 確認してください。".utf8).write(
                to: context.root.appendingPathComponent("点検-\(index).md"))
        }
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 510, height: 530), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        var checked = [URL]()
        var changeFirst = true
        let sheet = AssistantProjectSearchSheet(
            context: context, provider: .onDevice, reply: false,
            assess: { check, _ in
                XCTAssertTrue(check.selected)
                XCTAssertFalse(check.prompt.contains("Prepare for rain"))
                if changeFirst, let first = checked.first {
                    try Data("Révision de la procédure".utf8).write(to: first)
                }
                checked += check.candidates.map(\.id)
                return try check.suggestions(#"[{"id":1,"reason":"Même procédure"}]"#)
            },
            include: { _ in
                XCTFail("Checking must not include any file")
                return false
            })
        defer {
            sheet.close()
            host.close()
        }
        sheet.present(on: host, focus: nil) {}
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        let search = try XCTUnwrap(sheet.search)
        let chosen = search.matches.filter { $0.id.lastPathComponent != "weather.md" }
        XCTAssertEqual(chosen.count, 9)
        sheet.selection = Set(chosen.map(\.id))
        let remote = try search.checks(local: false, selection: sheet.selection)
        XCTAssertEqual(remote.count, 1)
        XCTAssertEqual(remote.first?.candidates.map(\.id), chosen.map(\.id))
        XCTAssertEqual(sheet.count, chosen.count)
        sheet.check()
        for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(checked, chosen.map(\.id))
        XCTAssertNil(sheet.reasons, "An earlier file changed before the final batch returned.")
        XCTAssertEqual(sheet.error, relatedString("filesChanged"))
        XCTAssertFalse(sheet.canCheck)
        let first = try XCTUnwrap(chosen.first)
        changeFirst = false
        checked.removeAll()
        sheet.refresh()
        while sheet.refreshing { await Task.yield() }
        XCTAssertEqual(sheet.selection, Set(chosen.map(\.id)).subtracting([first.id]))
        sheet.selection.insert(first.id)
        let current = sheet.selected.map(\.id)
        sheet.check()
        for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(checked, current)
        XCTAssertNil(sheet.error)
        XCTAssertEqual(sheet.count, chosen.count)
        XCTAssertEqual(
            Set(try XCTUnwrap(sheet.reasons).keys), [try XCTUnwrap(current.first), try XCTUnwrap(current.last)])
    }

    func testRefreshChangedCandidatesRetainsFilterAndUnchangedSelections() async throws {
        _ = NSApplication.shared
        let context = try sample()
        let chat = try XCTUnwrap(
            ReviewAssistant(document: context.document, markdown: context.source, diff: nil, selection: nil))
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 720, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        defer {
            chat.close()
            host.close()
        }
        chat.relatedRoot = { context.root }
        chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        chat.services.availability = { .available }
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        var calls = 0
        chat.services.localAnswer = { _ in
            calls += 1
            return #"[{"id":1,"reason":"Matching setting"}]"#
        }
        chat.present(in: host)
        for _ in 0..<300 where !chat.panel.ready { try await Task.sleep(for: .milliseconds(10)) }
        chat.panel.question.string = "Keep my unsent reply."
        chat.findRelated()
        let sheet = try XCTUnwrap(chat.searchSheet)
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        let budget = context.root.appendingPathComponent("ops/budget.md")
        let weather = context.root.appendingPathComponent("weather.md")
        sheet.selection = [budget, weather]
        sheet.filter = "budget"
        sheet.check()
        while sheet.checking { await Task.yield() }
        XCTAssertNotNil(sheet.reasons)
        let revision = "Restart only after confirming the gateway timeout."
        try Data(revision.utf8).write(to: budget)
        sheet.add()
        while sheet.adding { await Task.yield() }
        XCTAssertNil(chat.project)
        XCTAssertNil(sheet.reasons)
        XCTAssertTrue(sheet.needsRefresh)
        XCTAssertFalse(sheet.canCheck)
        XCTAssertFalse(sheet.canToggle(weather))
        try await captureExploreWindow(sheet.window, named: "related-search-stale")
        sheet.refresh()
        while sheet.refreshing { await Task.yield() }
        XCTAssertNil(sheet.error)
        XCTAssertEqual(sheet.filter, "budget")
        XCTAssertEqual(sheet.selection, [weather])
        XCTAssertEqual(sheet.rows.kept.map(\.id), [weather])
        XCTAssertEqual(sheet.rows.matches.first?.excerpt, revision)
        XCTAssertTrue(sheet.canToggle(budget))
        XCTAssertTrue(sheet.canCheck)
        XCTAssertEqual(calls, 1)
        try await captureExploreWindow(sheet.window, named: "related-search-refreshed")
        sheet.selection.insert(budget)
        sheet.add()
        while sheet.adding { await Task.yield() }
        XCTAssertEqual(Set(try XCTUnwrap(chat.project).files.map(\.url)), [context.document, budget, weather])
        XCTAssertEqual(chat.panel.question.string, "Keep my unsent reply.")
        XCTAssertEqual(calls, 1)
    }

    func testChangedOriginalPreventsCheckingAndAddingAfterRefresh() async throws {
        _ = NSApplication.shared
        let context = try sample()
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 560, height: 540), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        let sheet = AssistantProjectSearchSheet(
            context: context, provider: .onDevice, reply: false,
            assess: { _, _ in
                XCTFail("The original passage is stale")
                return nil
            },
            include: { _ in
                XCTFail("No files may be added to an obsolete conversation")
                return false
            })
        defer {
            sheet.close()
            host.close()
        }
        sheet.present(on: host, focus: "gateway") {}
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        let file = try XCTUnwrap(sheet.search?.matches.first?.id)
        sheet.selection = [file]
        try Data("Use the new gateway.".utf8).write(to: file)
        sheet.add()
        while sheet.adding { await Task.yield() }
        sheet.refresh()
        while sheet.refreshing { await Task.yield() }
        XCTAssertTrue(sheet.selection.isEmpty)
        XCTAssertFalse(sheet.canCheck, "Losing the only choice must never select the top matches automatically")
        sheet.selection = [file]
        XCTAssertTrue(sheet.canCheck)
        try Data("New subject.".utf8).write(to: context.document)
        sheet.check()
        while sheet.checking { await Task.yield() }
        XCTAssertEqual(sheet.error, relatedString("sourceChanged"))
        XCTAssertFalse(sheet.canCheck)
        XCTAssertFalse(sheet.needsRefresh)
        sheet.add()
        XCTAssertFalse(sheet.adding)
    }

    func testFilteredSelectionsStayVisibleAndOnlyTheirExcerptsAreChecked() async throws {
        _ = NSApplication.shared
        let context = try sample()
        let budget = context.root.appendingPathComponent("ops/budget.md")
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 490, height: 500), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        host.makeKeyAndOrderFront(nil)
        let finished = expectation(description: "Chosen file included")
        var added: [URL] = []
        var requests = 0
        let sheet = AssistantProjectSearchSheet(
            context: context, provider: .onDevice, reply: true,
            assess: { check, window in
                requests += 1
                XCTAssertEqual(check.candidates.map(\.id), [budget])
                XCTAssertTrue(check.selected)
                if requests == 1 {
                    try await captureExploreWindow(window, named: "related-search-checking")
                    throw CocoaError(.fileReadUnknown)
                }
                return [budget: "Check the setting before restarting."]
            },
            include: { files in
                added = files.map(\.id)
                return true
            })
        defer {
            sheet.close()
            host.close()
        }
        sheet.present(on: host, focus: nil) { finished.fulfill() }
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(sheet.rows.matches.count, 2)
        sheet.filter = "weather"
        XCTAssertFalse(sheet.canCheck, "A filter cannot silently submit the top results.")
        sheet.check()
        XCTAssertEqual(requests, 0)
        sheet.filter = ""
        sheet.selection = [budget]
        sheet.filter = "weather"
        XCTAssertEqual(sheet.rows.matches.map { $0.id.lastPathComponent }, ["weather.md"])
        XCTAssertEqual(sheet.rows.kept.map(\.id), [budget])
        XCTAssertTrue(sheet.canCheck)
        try await captureExploreWindow(sheet.window, named: "related-search-filtered")
        sheet.check()
        XCTAssertTrue(sheet.checking)
        XCTAssertFalse(sheet.canToggle(budget))
        sheet.add()
        XCTAssertFalse(sheet.adding)
        for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(sheet.error, relatedString("assessmentFailed"))
        XCTAssertTrue(sheet.canCheck)
        XCTAssertTrue(added.isEmpty)
        try await captureExploreWindow(sheet.window, named: "related-search-retry")
        sheet.check()
        for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(sheet.error)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(sheet.selection, [budget])
        XCTAssertTrue(added.isEmpty)
        sheet.add()
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(added, [budget])
    }

    func testFailedCheckExplainsProviderFailuresAndKeepsTheSelection() async throws {
        _ = NSApplication.shared
        let context = try sample()
        let budget = context.root.appendingPathComponent("ops/budget.md")
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 490, height: 500), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        var cases: [(Error, String)] = [
            (AppleAssistant.Failure.busy, AppleAssistant.Failure.busy.message),
            (AppleAssistant.Failure.context, AppleAssistant.Failure.context.message),
        ]
        #if !APP_STORE
            cases += [
                (AssistantRunner.Failure.signIn, assistantString("setup.signIn")),
                (AssistantRunner.Failure.timeout, assistantString("response.timeout")),
                (AssistantRunner.Failure.unsupportedModel, assistantString("model.rejected")),
                (
                    AssistantRunner.Failure.usageLimit,
                    assistantString("Usage limit reached. Try later or choose another assistant.")
                ),
                (AssistantRunner.Failure.process, relatedString("assessmentFailed")),
            ]
        #endif
        cases.append((CocoaError(.fileReadCorruptFile), relatedString("assessmentFailed")))
        var failure: Error = CancellationError()
        let sheet = AssistantProjectSearchSheet(
            context: context, provider: .external(.codex), reply: false, assess: { _, _ in throw failure },
            include: { _ in false })
        defer {
            sheet.close()
            host.close()
        }
        sheet.present(on: host, focus: nil) {}
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        sheet.selection = [budget]
        for (error, message) in cases {
            failure = error
            sheet.check()
            for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(sheet.error, message)
            XCTAssertTrue(sheet.canCheck)
            XCTAssertEqual(sheet.selection, [budget])
        }
    }

    func testStoppingCheckKeepsChoicesAndLateResultCannotRetireRetry() async throws {
        _ = NSApplication.shared
        let context = try sample()
        let budget = context.root.appendingPathComponent("ops/budget.md")
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 490, height: 500), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        var responses = [CheckedContinuation<Void, Never>]()
        let firstReturned = expectation(description: "The cancelled check returned")
        let sheet = AssistantProjectSearchSheet(
            context: context, provider: .onDevice, reply: false,
            assess: { _, _ in
                await withCheckedContinuation { responses.append($0) }
                if Task.isCancelled {
                    firstReturned.fulfill()
                    return [budget: "Outdated advice"]
                }
                return [budget: "Current advice"]
            },
            include: { _ in
                XCTFail("Stopping and retrying a check must leave the choice with the reader.")
                return false
            })
        defer {
            sheet.close()
            for response in responses { response.resume() }
            host.close()
        }
        sheet.present(on: host, focus: nil) {}
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        sheet.selection = [budget]
        sheet.filter = "weather"
        sheet.check()
        for _ in 0..<300 where responses.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        sheet.stop()
        XCTAssertTrue(sheet.window.sheetParent === host)
        XCTAssertEqual(sheet.filter, "weather")
        XCTAssertEqual(sheet.selection, [budget])
        XCTAssertTrue(sheet.canCheck)
        sheet.check()
        for _ in 0..<300 where responses.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        guard responses.count == 2 else { return XCTFail("Both checks must start.") }
        responses.removeFirst().resume()
        await fulfillment(of: [firstReturned], timeout: 5)
        XCTAssertTrue(sheet.checking)
        XCTAssertNil(sheet.error)
        XCTAssertNil(sheet.reasons)
        responses.removeFirst().resume()
        for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(sheet.reasons, [budget: "Current advice"])
    }

    func testSearchIsLocalUntilCheckAndInclusionPreservesTheDraft() async throws {
        _ = NSApplication.shared
        let context = try sample()
        let chat = try XCTUnwrap(
            ReviewAssistant(document: context.document, markdown: context.source, diff: nil, selection: nil))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 720, height: 540), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer {
            chat.close()
            window.close()
        }
        chat.relatedRoot = { context.root }
        chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        chat.services.availability = { .available }
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        var calls = 0
        chat.services.localAnswer = { prompt in
            calls += 1
            XCTAssertFalse(prompt.contains("private answer"))
            return #"[{"id":1,"reason":"Matching setting"}]"#
        }
        chat.present(in: window)
        let panel = chat.panel
        for _ in 0..<300 where !panel.ready { try await Task.sleep(for: .milliseconds(10)) }
        panel.question.string = "private answer"
        chat.findRelated()
        let sheet = try XCTUnwrap(chat.searchSheet)
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(sheet.selection.isEmpty)
        sheet.check()
        for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(chat.project)
        XCTAssertTrue(sheet.selection.isEmpty)
        let file = try XCTUnwrap(sheet.reasons?.keys.first)
        XCTAssertFalse(sheet.canToggle(context.root.appendingPathComponent("unknown.md")))
        XCTAssertTrue(sheet.canToggle(file))
        sheet.selection = [file]
        try await captureExploreWindow(sheet.window, named: "related-search")
        sheet.add()
        for _ in 0..<300 where sheet.adding { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(chat.project?.files.map(\.url), [context.document, file])
        XCTAssertEqual(panel.question.string, "private answer")
        XCTAssertEqual(calls, 1)
    }

    func testAnalysisOffersUnlinkedAndLinkedDocumentsWithoutSharingThem() async throws {
        try await includeSuggestions(together: true)
    }

    func testAddingOneSuggestionKeepsTheOtherAndTheReply() async throws {
        try await includeSuggestions(together: false)
    }

    private func includeSuggestions(together: Bool) async throws {
        _ = NSApplication.shared
        let context = try sample()
        let root = context.root
        let file = context.document
        let source = context.source + "\n[Console](console.md)"
        let console = root.appendingPathComponent("console.md")
        let unlinked = root.appendingPathComponent("ops/budget.md")
        try Data(source.utf8).write(to: file)
        try Data("Private console definition".utf8).write(to: console)
        let chat = try XCTUnwrap(ReviewAssistant(document: file, markdown: source, diff: nil, selection: nil))
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 650, height: 520), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        defer {
            chat.close()
            host.close()
        }
        chat.relatedRoot = { root }
        chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        chat.services.availability = { .available }
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        var sent = [String]()
        chat.services.localAnswer = { prompt in
            sent.append(prompt)
            return "A short answer."
        }
        chat.services.inference.analysis = { prompt, _ in
            sent.append(prompt)
            return "Pilot\n[question] Which unit? [[cite:ATLAS_TIMEOUT to 30 seconds.]]"
        }
        let panel = chat.panel
        chat.present(in: host)
        try await wait { panel.ready && panel.related.options == [console] }
        XCTAssertTrue(sent.isEmpty)
        panel.question.string = "What is the setting?"
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
        panel.submit.performClick(nil)
        try await wait { panel.ready && sent.count == 1 }
        XCTAssertEqual(panel.related.options, [console])
        let analyze = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
        analyze.performClick(nil)
        try await wait { panel.ready && panel.related.options.contains(unlinked) }
        XCTAssertNil(chat.project)
        XCTAssertEqual(panel.related.options, [console, unlinked])
        XCTAssertNil(chat.searchSheet)
        XCTAssertFalse(sent.joined().contains("Private console definition"))
        XCTAssertFalse(sent.joined().contains("before restarting"))
        panel.contentView?.layoutSubtreeIfNeeded()
        let both = try XCTUnwrap(
            panel.related.arrangedSubviews.compactMap { $0 as? NSButton }.first {
                $0.title == relatedString("replyBoth")
            })
        XCTAssertFalse(both.isHidden)
        let progress = try XCTUnwrap(panel.related.arrangedSubviews.compactMap { $0 as? NSProgressIndicator }.first)
        if together {
            both.performClick(nil)
            XCTAssertFalse(progress.isHidden)
            XCTAssertFalse(both.isEnabled)
        } else {
            let first = try XCTUnwrap(panel.related.arrangedSubviews.first as? NSButton)
            first.performClick(nil)
            try await wait { chat.project?.files.count == 2 }
            XCTAssertEqual(panel.related.options, [unlinked])
            XCTAssertEqual(panel.replyTitle.stringValue, "Which unit?")
            panel.question.string = "Keep the approved value."
            chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            first.performClick(nil)
            try await wait { chat.project?.files.count == 3 }
            XCTAssertEqual(panel.question.string, "Keep the approved value.")
        }
        try await wait { chat.project != nil }
        XCTAssertTrue(progress.isHidden)
        XCTAssertEqual(chat.project?.files.map(\.url), [file, console, unlinked])
        XCTAssertFalse(panel.replyBanner.isHidden)
        XCTAssertEqual(panel.replyTitle.stringValue, "Which unit?")
        XCTAssertEqual(sent.count, 2)
    }

    func testAutomaticSuggestionsSkipBroadFoldersAndUnrelatedWords() throws {
        let context = try sample()
        XCTAssertFalse(AssistantProjectSearch.canSuggest(in: FileManager.default.homeDirectoryForCurrentUser))
        let result = try AssistantProjectSearch.scan(context, focus: nil, evidence: ["ATLAS_TIMEOUT"])
        XCTAssertEqual(result.matches.filter(\.suggested).map { $0.id.lastPathComponent }, ["budget.md"])
    }

    func testOpeningLooseFileDoesNotAuthorizeAutomaticFolderSearch() throws {
        _ = NSApplication.shared
        let context = try sample()
        let loose = try ReaderWindow(url: context.document)
        defer { loose.close() }
        XCTAssertFalse(loose.allowsProjectSuggestions)
        let folder = try ReaderWindow(root: context.root, document: context.document)
        defer { folder.close() }
        XCTAssertTrue(folder.allowsProjectSuggestions)
    }

    func testAtlasCitedRecoveryRuleRanksUnlinkedRolloutAndRejectsChangedBytes() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let folder = try sample().root.appendingPathComponent("Atlas")
        try FileManager.default.copyItem(at: project, to: folder)
        let document = folder.appendingPathComponent("product/clarity.md")
        let source = try String(contentsOf: document, encoding: .utf8)
        let context = AssistantRelatedContext(document: document, source: source, root: folder, included: [document])
        let quote = "If the error rate exceeds 2%, route traffic back to us-east."
        XCTAssertTrue(source.contains(quote))
        let search = try AssistantProjectSearch.scan(context, focus: nil, evidence: [quote])
        let linked = await context.suggestions()
        let result = try XCTUnwrap(search.matches.first { $0.suggested && !linked.contains($0.id) })
        XCTAssertEqual(result.id.lastPathComponent, "rollout.md")
        XCTAssertTrue(result.excerpt.contains("five consecutive minutes"))
        try Data("changed".utf8).write(to: result.id)
        do {
            try await AssistantProjectSearch.validate([result], checkout: search.checkout, in: context)
            XCTFail("A changed suggestion must be reviewed again")
        } catch {}
    }
}
