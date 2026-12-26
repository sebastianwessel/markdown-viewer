#if !APP_STORE
    import AppKit
    import CryptoKit
    import XCTest

    @testable import ReaderApp
    @testable import ReaderRendering

    /// Explicit live benchmark. Follow-up mode adds only the verified first exchange
    /// and one fixed question to the two synthetic excerpts.
    /// No expected outcomes or scoring instructions enter the temporary project.
    @MainActor
    final class ExploreProviderEvaluationTests: XCTestCase {
        private struct Pair: Decodable {
            let selection, heading, related, otherHeading: String
        }

        private struct Measurement: Encodable {
            let set: String
            let pair: Int
            let language: String
            var followUp: Bool?
            var searchMS = 0
            var modelMS: Int?
            var failure: String?
            var totalMS = 0
            var status = "retrievalMiss"
            var answer = ""
            var sources = [String]()
            var quotes = [String]()
        }

        private func elapsed(_ start: ContinuousClock.Instant) -> Int {
            let time = start.duration(to: .now).components
            return Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        }

        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }

        func waitFor(
            seconds: Int = 30, file: StaticString = #filePath, line: UInt = #line,
            _ ready: @escaping @MainActor () -> Bool
        ) async throws {
            let start = ContinuousClock.now
            while !ready() {
                guard start.duration(to: .now) < .seconds(seconds) else {
                    XCTFail("Explore did not reach the expected state.", file: file, line: line)
                    throw CocoaError(.userCancelled)
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        private enum Journey { case explain, followUp, editBoth }

        private func measure(_ pair: Pair, set: String, number: Int, journey: Journey, controlled: Bool = false)
            async throws -> [Measurement]
        {
            let atlas = set == "atlas"
            let followUp = journey == .followUp
            if followUp && !atlas {
                // Refuse to send a modified fixture under the original approval.
                let bytes = Data((pair.selection + "\0" + pair.related).utf8)
                guard
                    SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
                        == "fd0335d7cf349a21599b9a18f1a88ecb043b19ca3885a46a2debf8b82aee9431"
                else { throw CocoaError(.fileReadCorruptFile) }
            }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let sandbox = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(suite, isDirectory: true)
            try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: false)
            defer {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: sandbox)
            }
            let folder = sandbox.appendingPathComponent(atlas ? "Atlas" : "Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file: URL
            let reference: URL
            let original: Data
            let other: Data
            if atlas {
                let (files, contents) = try AtlasPilot.copy(to: folder)
                (file, reference) = (files[0], files[1])
                (original, other) = (Data(contents[0].utf8), Data(contents[1].utf8))
                try prepareComparison(file, original: contents[0], selection: pair.selection)
            } else {
                file = folder.appendingPathComponent("guide.md")
                reference = folder.appendingPathComponent("reference.md")
                original = Data("# \(pair.heading)\n\n\(pair.selection)\n\n[Reference](reference.md)\n".utf8)
                other = Data("# \(pair.otherHeading)\n\n\(pair.related)\n".utf8)
                try original.write(to: file)
                try other.write(to: reference)
            }
            let options = LiveCodex.options
            guard options.save(for: .codex, defaults: defaults) else { throw CocoaError(.userCancelled) }
            let model = AssistantModel.external(.codex)
            defaults.set(model.preference, forKey: AssistantModel.defaultKey)
            defaults.set(false, forKey: LocalDocumentReview.key)
            let owner = try ReaderWindow(root: folder, document: file)
            defer { owner.close() }
            owner.localReview.cancel()
            owner.localReview.defaults = defaults
            owner.localReview.ready = { false }
            let controller = owner.relatedPassages
            controller.chatServices.defaults = defaults
            controller.chatServices.availability = { .available }
            controller.chatServices.discover = {
                AssistantInstallation.discover().filter { $0.provider == .codex }
            }
            let sessions = WritingSessions()
            if atlas {
                owner.writingSessions = sessions
                owner.onOpenSourceTab = { _ in nil }
            }
            if controlled {
                controller.chatServices.discover = {
                    [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))]
                }
            }
            let expected =
                "\n\n## 1 · \(file.lastPathComponent)\n\n\(pair.selection)\n\n## 2 · \(reference.lastPathComponent)\n\n\(pair.related)"
            let highlight = atlas ? "timeout to 30" : pair.selection
            let focus = atlas ? assistantString("Selection") + "\n" + highlight : nil
            let explanation = passageString("explainPassages")
            let question =
                atlas
                ? "How would you rewrite that instruction to make the unit explicit? Cite both passages."
                : "Was gehört auf die zweite Tüte und warum gilt dort eine Ausnahme?"
            var permitted = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            permitted.setContext(expected, for: .project)
            var permittedPrompt = permitted.prompt(
                explanation, scope: .project, provider: model, state: focus, explainPassages: true, exploring: true)
            var destination: AssistantInstallation?
            var shared = [explanation, focus, assistantString("Selected files"), expected].compactMap { $0 }
                .joined(separator: "\n\n")
            var approved = false
            var called = false
            var result = Measurement(set: set, pair: number, language: AssistantLanguage.name)
            controller.chatServices.confirm = { [weak controller] alert, _ in
                guard !approved, !called, alert.messageText.contains("OpenAI"),
                    alert.buttons.first?.title == assistantString("Send Once"),
                    alert.informativeText.contains(LiveCodex.model),
                    let assistant = controller?.chat?.assistant, let project = assistant.project,
                    project.current, project.files.map(\.url) == [file, reference],
                    project.files.map(\.bytes) == [original, other],
                    project.files.allSatisfy({ $0.excerpt != nil && !$0.snapshot }),
                    project.source.utf8.elementsEqual(expected.utf8),
                    assistant.sharedContent.utf8.elementsEqual(shared.utf8)
                else {
                    XCTFail("Unexpected scope, provider or confirmation count")
                    return .alertSecondButtonReturn
                }
                approved = true
                return .alertFirstButtonReturn
            }
            controller.chatServices.localAnswer = { _ in
                XCTFail("Unexpected on-device reasoning")
                throw CancellationError()
            }
            let run = controller.chatServices.answer
            controller.chatServices.answer = { prompt, installation in
                guard approved, !called, LiveCodex.permits(installation),
                    destination == nil || destination == installation,
                    prompt.utf8.elementsEqual(permittedPrompt.utf8), prompt.hasSuffix(expected)
                else {
                    XCTFail("Unexpected provider, model or prompt scope")
                    throw CancellationError()
                }
                destination = installation
                called = true
                let start = ContinuousClock.now
                defer { result.modelMS = self.elapsed(start) }
                do {
                    if controlled {
                        return "Use seconds. [[cite:\(pair.selection)]] [[cite:\(pair.related)]]"
                    }
                    return try await run(prompt, installation)
                } catch let failure as AssistantRunner.Failure {
                    // Only the app's fixed error category. Never log CLI diagnostics.
                    result.failure = String(describing: failure)
                    throw failure
                }
            }

            let window = try XCTUnwrap(owner.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: 1490, height: 820))
            owner.showWindow(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            let reader = owner.reader
            let text = reader.textView.string
            let range = NSRange(try XCTUnwrap(text.range(of: highlight)), in: text)
            reader.textView.setSelectedRange(range)
            reader.revealRange(range)
            XCTAssertTrue(window.makeFirstResponder(reader.textView))
            reader.finishSelection()
            let explore = try XCTUnwrap(reader.selectionToolbar?.buttons.first { $0.title == passageString("related") })
            let start = ContinuousClock.now
            explore.performClick(nil)
            let list = try XCTUnwrap(controller.list)
            func button(_ key: String) throws -> NSButton {
                let name = passageString(key)
                return try XCTUnwrap(
                    descendants(list.view).compactMap { $0 as? NSButton }.first {
                        $0.title == name || $0.toolTip == name
                    })
            }
            let refresh = try button("refresh")
            try await waitFor { refresh.isEnabled }
            result.searchMS = elapsed(start)
            guard list.rows.first?.quote == pair.selection,
                let row = list.rows.firstIndex(where: {
                    $0.url == reference && $0.quote == pair.related && $0.bytes == other
                })
            else {
                result.totalMS = result.searchMS
                return [result]
            }
            guard list.selected == [row] else {
                result.status = "suggestionMiss"
                result.totalMS = elapsed(start)
                return [result]
            }
            let chat = try XCTUnwrap(controller.chat)
            let panel = chat.assistant.panel
            // The selection action starts the first turn. The confirmation and
            // transport closures above independently verify the approved inputs.
            var results = [Measurement]()
            for index in 0..<(followUp ? 2 : 1) {
                let started: ContinuousClock.Instant
                if index == 0 {
                    started = start
                } else {
                    let first = try XCTUnwrap(chat.assistant.lastExplorationTurn)
                    permitted.append(first, scope: .project, provider: model)
                    permittedPrompt = permitted.prompt(
                        question, scope: .project, provider: model, state: focus, exploring: true)
                    let history = first.answer + first.evidence.map { "\n[\($0.number)] “\($0.quote)”" }.joined()
                    shared = [
                        question, focus, assistantString("Earlier messages"),
                        assistantString("Question") + "\n" + explanation,
                        assistantString("Answer") + "\n" + history, assistantString("Selected files"), expected,
                    ].compactMap { $0 }.joined(separator: "\n\n")
                    approved = false
                    called = false
                    result = Measurement(set: set, pair: number, language: AssistantLanguage.name, followUp: true)
                    panel.question.string = question
                    chat.assistant.textDidChange(
                        Notification(name: NSText.didChangeNotification, object: panel.question))
                    if atlas {
                        try await switchModes(owner, chat: chat, question: question, reference: reference)
                    }
                    started = .now
                    panel.submit.performClick(nil)
                }
                try await waitFor(seconds: 140) { panel.ready }
                result.totalMS = elapsed(started)
                XCTAssertTrue(called && approved)
                XCTAssertEqual(try Data(contentsOf: file), original)
                XCTAssertEqual(try Data(contentsOf: reference), other)
                guard let turn = chat.assistant.lastExplorationTurn,
                    turn.question == (index == 0 ? explanation : question)
                else {
                    if atlas {
                        print("Atlas answer unavailable", result.failure ?? "no CLI error")
                        try await captureExploreWindow(window, named: "atlas-no-answer")
                    }
                    result.status = "noAnswer"
                    results.append(result)
                    break
                }
                result.answer = turn.answer
                result.status = "shown"
                let project = try XCTUnwrap(chat.assistant.project)
                for item in turn.evidence {
                    let (url, range) = try XCTUnwrap(project.resolve(item))
                    let source = String(decoding: try Data(contentsOf: url), as: UTF8.self)
                    let span = try XCTUnwrap(Range(range, in: source))
                    guard source[span].utf8.elementsEqual(item.quote.utf8) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    result.sources.append(url.lastPathComponent)
                    result.quotes.append(item.quote)
                }
                results.append(result)
                if atlas {
                    print(
                        "Atlas Explore", index, result.searchMS, result.modelMS ?? 0, result.totalMS, result.answer,
                        result.sources)
                    try await captureExploreWindow(window, named: "atlas-answer-\(index)")
                }
                if followUp && (!result.sources.contains(reference.lastPathComponent) || !turn.proposals.isEmpty) {
                    XCTFail("Expected a cited reference and no proposed writes")
                    break
                }
            }
            if atlas, results.last?.status == "shown" {
                try await reviewFix(
                    owner: owner, file: file, reference: reference, original: original, other: other,
                    sessions: sessions, editBoth: journey == .editBoth
                )
            }
            return results
        }

        /// Exercise the inline widget, full canvas and the real approval path.
        /// The model never chooses the bytes permitted to reach disk.
        private func reviewFix(
            owner: ReaderWindow, file: URL, reference: URL, original: Data, other: Data,
            sessions: WritingSessions, editBoth: Bool
        ) async throws {
            let window = try XCTUnwrap(owner.window)
            let list = try XCTUnwrap(owner.relatedPassages.list)
            let instruction = "Set the request timeout to 30."
            let revised = "Set the request timeout to 30 seconds."
            let expected = String(decoding: original, as: UTF8.self)
                .replacingOccurrences(of: instruction, with: revised)
            try await waitFor { list.currentFix != nil }
            guard let fix = list.currentFix, fix.source.url == file, fix.source.quote == instruction,
                fix.evidence.url == reference, fix.evidence.quote == "The request timeout is measured in seconds.",
                fix.replacement == revised
            else { return XCTFail("No exact two-source correction for the selected instruction") }
            let transcript = try XCTUnwrap(owner.relatedPassages.chat?.assistant.panel.transcript)
            let text = transcript.textView
            try await waitFor { text.string.contains(revised) }
            window.contentView?.layoutSubtreeIfNeeded()
            text.scrollToEndOfDocument(nil)
            let cards = descendants(list.view).filter { $0.identifier?.rawValue == "ExploreEvidenceWidget" }
            XCTAssertEqual(cards.count, 1)
            let widget = try XCTUnwrap(cards.first)
            XCTAssertTrue(widget.isDescendant(of: text))
            try await waitFor {
                window.contentView?.layoutSubtreeIfNeeded()
                return !widget.isHiddenOrHasHiddenAncestor && widget.visibleRect.contains(widget.bounds)
            }
            let inline = try XCTUnwrap(
                descendants(widget).first { $0.identifier?.rawValue == "EvidenceReviewFix" } as? NSButton)
            XCTAssertEqual(inline.title, suggestionString("accept"))
            XCTAssertTrue(inline.isEnabled)
            let point = widget.convert(CGPoint(x: widget.bounds.midX, y: widget.bounds.maxY - 22), to: nil)
            try sendEvidenceClick(at: point, in: window)
            var button: NSButton?
            try await waitFor {
                guard let content = owner.evidenceContent else { return false }
                let views = self.descendants(content)
                button = views.first { $0.identifier?.rawValue == "EvidenceReviewFix" } as? NSButton
                return button?.isEnabled == true && views.contains { ($0 as? EvidenceViewport)?.pageFrames.count == 2 }
            }
            XCTAssertNil(window.attachedSheet)
            XCTAssertEqual(owner.visibleReviewTitle, evidenceString("compare"))
            try await captureExploreWindow(window, named: "atlas-approval")
            if editBoth {
                owner.goBack(nil)
                XCTAssertNil(owner.evidenceContent)
                try await reviewBothPassages(
                    in: owner, sessions: sessions, files: [file, reference], originals: [original, other])
                return
            }
            var target: ReaderWindow?
            defer {
                owner.onOpenSourceTab = nil
                target?.close()
            }
            let folder = file.deletingLastPathComponent()
            owner.onOpenSourceTab = { url in
                guard url == file, let draft = try? ReaderWindow(root: folder, document: url),
                    let tab = draft.window
                else { return nil }
                draft.localReview.cancel()
                draft.localReview.ready = { false }
                draft.writingSessions = sessions
                draft.onEditMarkdown = { _, _, _ in }
                window.addTabbedWindow(tab, ordered: .above)
                draft.showWindow(nil)
                target = draft
                return draft
            }
            let papers = try XCTUnwrap(owner.evidenceContent)
            let viewport = try XCTUnwrap(descendants(papers).compactMap { $0 as? EvidenceViewport }.first)
            let board = try XCTUnwrap(viewport.documentView)
            let link = try XCTUnwrap(viewport.linkFrames[0])
            let label = board.convert(NSPoint(x: link.midX, y: link.midY), to: nil)
            try sendEvidenceClick(at: label, in: window)
            try await waitFor { target != nil }
            let visit = try XCTUnwrap(target)
            XCTAssertEqual(visit.documentURL, file)
            visit.goBack(nil)
            try await waitFor { window.tabGroup?.selectedWindow === window }
            XCTAssertTrue(owner.evidenceContent === papers)
            XCTAssertTrue(owner.relatedPassages.list === list)
            visit.close()
            target = nil
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(button?.title, inline.title, "The canvas and chat approve the same unsaved draft.")
            button?.performClick(nil)
            try await waitFor { target?.writer?.hasChanges == true }
            let writer = try XCTUnwrap(target?.writer)
            XCTAssertEqual(try Data(contentsOf: file), original)
            let undo = try XCTUnwrap(writer.editor.undoManager)
            undo.undo()
            XCTAssertEqual(Data(writer.editor.string.utf8), original)
            undo.redo()
            guard writer.editor.string == expected else { return XCTFail("Unexpected draft content") }
            var saved: Bool?
            writer.save(asCopy: false) { saved = $0 }
            try await waitFor { saved != nil }
            XCTAssertEqual(saved, true)
            XCTAssertEqual(try Data(contentsOf: file), Data(expected.utf8))
            XCTAssertEqual(try Data(contentsOf: reference), other)
            let checked = try KnowledgeIndex.scan(root: folder)
            XCTAssertTrue(checked.confirms(fix))
            XCTAssertTrue(checked.fixes.isEmpty)
            print("Atlas canvas to approved draft, undo, redo, save and exact recheck passed")
        }

        private let atlasPair = Pair(
            selection: "Set the request timeout to 30.", heading: "",
            related: "The request timeout is measured in seconds.", otherHeading: "")

        func testSelectionToApprovedCanvasDraft() async throws {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil)
            _ = NSApplication.shared
            let results = try await measure(atlasPair, set: "atlas", number: 1, journey: .explain, controlled: true)
            XCTAssertEqual(results.map(\.status), ["shown"])
        }

        private func prepareComparison(_ file: URL, original: String, selection: String) throws {
            func git(_ arguments: String...) throws {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                task.currentDirectoryURL = file.deletingLastPathComponent()
                task.environment = [
                    "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                ]
                task.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + arguments
                try task.run()
                task.waitUntilExit()
                guard task.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            }
            try git("init", "-q")
            try original.replacingOccurrences(of: selection, with: "Set the request timeout to 20.")
                .write(to: file, atomically: true, encoding: .utf8)
            try git("add", ".")
            try git("commit", "-qm", "Previous instructions")
            try original.write(to: file, atomically: true, encoding: .utf8)
        }

        private func switchModes(_ owner: ReaderWindow, chat: ExploreChat, question: String, reference: URL)
            async throws
        {
            let window = try XCTUnwrap(owner.window)
            let assistant = chat.assistant
            let first = try XCTUnwrap(assistant.lastExplorationTurn)
            let scope = try XCTUnwrap(assistant.project?.source)
            let panel = assistant.panel
            let sessions = WritingSessions()
            owner.onEditMarkdown = { [weak owner] url, range, source in
                guard let owner else { return }
                sessions.edit(url, selection: range, source: source, owner: owner)
            }
            defer { owner.onEditMarkdown = nil }
            func select(_ index: Int) throws {
                let modes = try XCTUnwrap(
                    window.toolbar?.items.first { $0.action == #selector(ReaderWindow.toggleChanges(_:)) }
                        as? NSToolbarItemGroup)
                XCTAssertTrue(modes.subitems[index].isEnabled)
                modes.selectedIndex = index
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(modes.action), to: modes.target, from: modes))
                window.contentView?.layoutSubtreeIfNeeded()
                XCTAssertNil(window.attachedSheet)
            }
            func checkResume() async throws {
                try await waitFor {
                    owner.relatedPassages.chat === chat && panel.question.window === window && panel.ready
                }
                XCTAssertTrue(owner.exploreActive)
                XCTAssertFalse(panel.question.isHiddenOrHasHiddenAncestor)
                XCTAssertEqual(panel.question.string, question)
                XCTAssertEqual(assistant.lastExplorationTurn?.answer, first.answer)
                XCTAssertEqual(assistant.project?.source, scope)
                XCTAssertTrue(assistant.explorationIsCurrent)
                let list = try XCTUnwrap(owner.relatedPassages.list)
                XCTAssertEqual(list.selected.map { list.rows[$0].url }, [reference])
            }

            let source = try ReaderWindow(root: reference.deletingLastPathComponent(), document: reference)
            source.localReview.cancel()
            source.localReview.ready = { false }
            defer {
                owner.onOpenSourceTab = { _ in nil }
                source.close()
            }
            let tab = try XCTUnwrap(source.window)
            tab.setFrameAutosaveName("")
            owner.onOpenSourceTab = { url in
                guard url == reference else { return nil }
                window.addTabbedWindow(tab, ordered: .above)
                source.showWindow(nil)
                return source
            }
            let citation = try XCTUnwrap(first.evidence.firstIndex { assistant.project?.resolve($0)?.0 == reference })
            XCTAssertTrue(assistant.onEvidence?(.project, first.evidence, citation, true) == true)
            try await waitFor { window.tabGroup?.selectedWindow === tab }
            let text = source.reader.textView
            XCTAssertEqual(
                (text.string as NSString).substring(with: text.selectedRange()), first.evidence[citation].quote)
            try await captureExploreWindow(tab, named: "atlas-reference")
            source.goBack(nil)
            try await waitFor { window.tabGroup?.selectedWindow === window }
            try await checkResume()
            print("Atlas returned from cited source")
            try toggleExplore(owner)
            XCTAssertFalse(owner.exploreActive)
            let range = owner.reader.textView.selectedRange()
            XCTAssertGreaterThan(range.length, 0)
            try select(1)
            try await waitFor { owner.writer != nil }
            let editor = try XCTUnwrap(owner.writer?.editor)
            let selection = editor.selectedRange()
            XCTAssertEqual(
                (editor.string as NSString).substring(with: selection),
                (owner.reader.textView.string as NSString).substring(with: range))
            try toggleExplore(owner)
            try await checkResume()
            try toggleExplore(owner)
            XCTAssertTrue(owner.writer?.editor === editor)
            XCTAssertEqual(editor.selectedRange(), selection)
            let saved = editor.string
            let draft = "Check with the operator."
            XCTAssertTrue(editor.insertLiteral(draft, replacing: selection))
            let insertion = editor.selectedRange()
            try toggleExplore(owner)
            XCTAssertTrue(owner.exploreActive)
            XCTAssertEqual(panel.question.string, question)
            XCTAssertFalse(assistant.explorationIsCurrent)
            try toggleExplore(owner)
            XCTAssertEqual(editor.selectedRange(), insertion)
            XCTAssertTrue(editor.string.contains(draft))
            try XCTUnwrap(editor.undoManager).undo()
            XCTAssertEqual(editor.string, saved)
            print("Atlas returned to editor selection and retained an unsaved edit through Explore")
            try select(2)
            try await waitFor { owner.comparison.isReady }
            let revision = try XCTUnwrap(owner.comparison.summaryInput?.id)
            try await captureExploreWindow(window, named: "atlas-compare")
            try toggleExplore(owner)
            try await checkResume()
            try toggleExplore(owner)
            XCTAssertEqual(owner.comparison.summaryInput?.id, revision)
            try select(0)
            XCTAssertFalse(owner.comparison.isActive)
            try toggleExplore(owner)
            try await checkResume()
            print("Atlas returned from Compare and Read with question, answer and checked source")
        }

        func testAtlasExploreContinuity() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_ATLAS_EXPLORE_CODEX"] == "1"
                    && CGSessionCopyCurrentDictionary() != nil)
            _ = NSApplication.shared
            let results = try await measure(atlasPair, set: "atlas", number: 1, journey: .followUp)
            XCTAssertEqual(results.map(\.status), ["shown", "shown"])
            XCTAssertEqual(Set(results.last?.sources ?? []), ["clarity.md", "settings.md"])
        }

        func testAtlasExploreThroughSavedRecheck() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_ATLAS_LINKED_CODEX"] == "1"
                    && CGSessionCopyCurrentDictionary() != nil)
            _ = NSApplication.shared
            let results = try await measure(atlasPair, set: "atlas", number: 1, journey: .editBoth)
            XCTAssertEqual(results.map(\.status), ["shown"])
            XCTAssertEqual(Set(results.first?.sources ?? []), ["clarity.md", "settings.md"])
        }

        func testMountedExploreCodex() async throws {
            try XCTSkipUnless(ProcessInfo.processInfo.environment["MD_VIEWER_EXPLORE_CODEX"] == "1")
            let env = ProcessInfo.processInfo.environment
            let provider = "Codex"
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a macOS desktop")
            _ = NSApplication.shared
            let sets = [
                ("lenses", Array(1...8)), ("branches", Array(1...16)), ("unfamiliar", [1, 5, 8, 10, 11]),
                ("distant", [2, 5, 6, 8]), ("final-reading", [1, 5]),
            ]
            let selected = env["MD_VIEWER_EXPLORE_SET"]
            let cases = env["MD_VIEWER_EXPLORE_CASE"]?.split(separator: ",").map(String.init)
            // Require explicit opt-in and a single pair. Never turn a full benchmark into two-turn calls.
            let followUp = env["MD_VIEWER_EXPLORE_FOLLOWUP"] == "1"
            guard !followUp || (selected == "lenses" && cases == ["1"]) else {
                return XCTFail("Follow-up requires MD_VIEWER_EXPLORE_SET=lenses and MD_VIEWER_EXPLORE_CASE=1")
            }
            let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("DiscoveryEvaluation")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var count = 0
            for (name, numbers) in sets where selected == nil || selected == name {
                let data = try Data(contentsOf: fixtures.appendingPathComponent(name + ".json"))
                let pairs = try JSONDecoder().decode([Pair].self, from: data)
                for number in numbers where cases?.contains(String(number)) != false {
                    let results = try await measure(
                        pairs[number - 1], set: name, number: number, journey: followUp ? .followUp : .explain)
                    for result in results {
                        let json = String(decoding: try encoder.encode(result), as: UTF8.self)
                        try FileHandle.standardOutput.write(contentsOf: Data("Explore \(provider) \(json)\n".utf8))
                        if result.failure != nil {
                            XCTFail("Stopping live benchmark after Codex failure")
                            return
                        }
                    }
                    if followUp { XCTAssertEqual(results.map(\.status), ["shown", "shown"]) }
                    count += 1
                }
            }
            XCTAssertGreaterThan(count, 0)
        }
    }
#endif
