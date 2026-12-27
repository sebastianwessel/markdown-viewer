import AppKit
import CryptoKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

/// Fixed synthetic documents only. The answer key is never copied into the opened folder.
@MainActor
final class FreshKnowledgeTests: XCTestCase {
    private struct Sample {
        let id: String
        let question: String
        let file: URL
        let root: URL
        let originals: [URL: Data]
        let required: Set<String>
        let wrong: Set<String>

        func address(_ url: URL, _ range: NSRange) throws -> String {
            let text = String(decoding: try XCTUnwrap(originals[url]), as: UTF8.self)
            let span = try XCTUnwrap(Range(range, in: text))
            let line = 1 + text[..<span.lowerBound].filter { $0 == "\n" }.count
            return "\(url.lastPathComponent):\(line)"
        }
    }

    private func fixtures(_ library: String, _ run: (Sample) async throws -> Void) async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("KnowledgeEvaluation").appendingPathComponent(library)
        let lines = try String(contentsOf: root.appendingPathComponent("key.tsv"), encoding: .utf8).split(
            separator: "\n")
        let manager = FileManager.default
        for line in lines.dropFirst() {
            let columns = line.split(separator: "\t").map(String.init)
            guard columns.count == 4 else { throw CocoaError(.fileReadCorruptFile) }
            let parts = columns[0].split(whereSeparator: { $0 == "/" || $0 == ":" }).map(String.init)
            guard parts.count == 3, let n = Int(parts[2]), n > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let folder = root.appendingPathComponent(parts[0])
            let temp = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
                UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: temp, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: temp) }
            var originals = [URL: Data]()
            var digest = SHA256()
            for item in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted(by: {
                $0.path < $1.path
            }) where item.pathExtension == "md" {
                let data = try ReaderFileData.read(item, maximumBytes: 65536, requireSingleLink: true)
                digest.update(data: Data(item.lastPathComponent.utf8) + Data([0]) + data + Data([0]))
                let copy = temp.appendingPathComponent(item.lastPathComponent)
                try data.write(to: copy)
                originals[copy] = data
            }
            let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard Self.approved[parts[0]] == hash else { throw CocoaError(.fileReadNoPermission) }
            let doc = temp.appendingPathComponent(parts[1])
            let source = String(decoding: try XCTUnwrap(originals[doc]), as: UTF8.self)
            let text = source.components(separatedBy: "\n")
            guard n <= text.count else { throw CocoaError(.fileReadCorruptFile) }
            let question = text[n - 1].replacing(#/^\s*(?:[-*+] |\d+[.)] )(?:\[[ xX]\] )?/#, with: "")
            func labels(_ col: Int) -> Set<String> {
                columns[col] == "-" ? [] : Set(columns[col].components(separatedBy: ","))
            }
            let sample = Sample(
                id: columns[0], question: question, file: doc, root: temp,
                originals: originals, required: labels(1), wrong: labels(2))
            try await run(sample)
            for (file, bytes) in originals { XCTAssertEqual(try Data(contentsOf: file), bytes) }
        }
    }

    private static let approved: [String: String] = [
        "bakery-pl": "4fae29fe32de471262fca386d4aa73f55f18dc5b64ddb2c242e0049df98f80b3",
        "pool-it": "be4e5b40949a890773b679cc808d064c1aacca41f9daeb814c6ce26be6f853f2",
        "tools-nl": "98a518047918ac6f86c4602702a12a49713d0b7eb29d2deb3ef69d4be41429ce",
        "ceramics-de": "629189f9bc9ceb0077cc272343bc839626f7bae64050623669a48f9c3dcfe590",
        "cinema-fr": "faabe39cc325d591d4cbac520b167ba229c7f5d2b5cbbf81bcd51e4c6859295c",
        "garden-es": "4cd7978509756f95559e54e92f185d5058349a571852949cba82a41eec23924b",
        "press-en": "f0891a4ea0bee53045d133454d8218e529264a8bacfd4c76b0402195ffac0e40",
        "rail-ja": "d2275338409e2b18465e9fe0de0607bd23d0837f3e31fcde4949bb045764811b",
        "costume-en": "ea603bbd876c884cb0b51d20ffc599ac36859bd2d8546102654c8d49eb90a94f",
        "courier-de": "428ebe8a829490f9ad1c10182167f051846f8770419c4a7cd47f6bc920b7afe0",
        "radio-es": "c1296f6cad7858894d5d85ee2d0bc52e8438efb7b40c32f010c33be92b72e0f3",
    ]

    func testTransferRetrieval() async throws {
        try await evaluate("transfer", expected: 9)
    }

    func testTransferRetrievalWithoutLanguageModels() async throws {
        try await evaluate("transfer", expected: 9, useLanguageModels: false)
    }

    func testFreshRetrieval() async throws {
        try await evaluate("fresh", expected: 25)
    }

    func testBlindRetrieval() async throws {
        try await evaluate("blind", expected: 12)
    }

    private func evaluate(_ library: String, expected: Int, useLanguageModels: Bool = true) async throws {
        var count = 0
        var needed = 0
        var hits = 0
        var checked = 0
        var good = 0
        var wrong = 0
        var complete = 0
        var abstained = 0
        try await fixtures(library) { sample in
            let bytes = try XCTUnwrap(sample.originals[sample.file])
            let text = String(decoding: bytes, as: UTF8.self)
            let span = NSRange(try XCTUnwrap(text.range(of: sample.question)), in: text)
            let start = ProcessInfo.processInfo.systemUptime
            let context = AssistantRelatedContext(
                document: sample.file, source: text, root: sample.root, included: [sample.file])
            let index = try RelatedPassageIndex.scan(
                context, focus: sample.question, focusRange: span, forAssistant: false,
                includeAdditional: true, includeOrigin: true,
                useLanguageModels: useLanguageModels)
            if !useLanguageModels { XCTAssertFalse(index.semantic) }
            let rows =
                [index.selection(in: sample.file, range: span, text: sample.question, bytes: bytes)] + index.matches
            let selected = RelatedPassageIndex.suggestedRows(in: rows)
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let addresses = try rows.map { row in
                let original = try XCTUnwrap(sample.originals[row.url])
                XCTAssertEqual(row.bytes, original)
                let source = String(decoding: original, as: UTF8.self)
                XCTAssertEqual(String(source[try XCTUnwrap(Range(row.range, in: source))]), row.quote)
                return try sample.address(row.url, row.range)
            }
            let scope = Set(RelatedPassageIndex.exploreRows(in: rows).map { addresses[$0] })
            RetrievalRegression.check(
                sample.id, required: sample.required, results: addresses.dropFirst(), selected: scope,
                semantic: index.semantic)
            let first = Set(addresses.dropFirst().prefix(20))
            let chosen = Set(
                try selected.map { try XCTUnwrap(addresses.indices.contains($0) ? addresses[$0] : nil) })
            XCTAssertFalse(selected.contains(0), sample.id)
            XCTAssertEqual(chosen.count, selected.count, sample.id)
            RetrievalRegression.check(
                sample.id, required: sample.required, results: addresses.dropFirst(), selected: chosen,
                semantic: index.semantic)
            count += 1
            needed += sample.required.count
            hits += sample.required.intersection(first).count
            checked += selected.count
            good += sample.required.intersection(chosen).count
            wrong += sample.wrong.intersection(chosen).count
            if sample.required.isEmpty {
                if chosen.isEmpty { abstained += 1 }
            } else if sample.required.isSubset(of: chosen) {
                complete += 1
            }
            print(
                "Fresh", sample.id, ms, "checked", chosen.sorted(), "missed",
                sample.required.subtracting(first).sorted())
        }
        print(
            "Fresh TOTAL", library, count, "recall", hits, needed, "useful", good, checked, "wrong", wrong, "complete",
            complete,
            "abstained", abstained)
        // Fixture inventory only. All cases above are checked individually.
        XCTAssertEqual(count, expected)
    }
}

#if !APP_STORE
    extension FreshKnowledgeTests {
        func testFreshCodex() async throws {
            let env = ProcessInfo.processInfo.environment
            try XCTSkipUnless(env["MD_FRESH_CODEX"] == "1" && CGSessionCopyCurrentDictionary() != nil)
            _ = NSApplication.shared
            let library =
                env["MD_FRESH_TRANSFER"] == "1" ? "transfer" : env["MD_FRESH_BLIND"] == "1" ? "blind" : "fresh"
            let ids = env["MD_FRESH_IDS"]?.split(separator: ",").map(String.init)
            var count = 0
            try await fixtures(library) { sample in
                guard ids?.contains(sample.id) != false else { return }
                try await measure(sample)
                count += 1
            }
            XCTAssertGreaterThan(count, 0)
        }
        private func elapsed(_ start: ContinuousClock.Instant) -> Int {
            let time = start.duration(to: .now).components
            return Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        }

        private func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }

        private func waitFor(seconds: Int = 30, _ ready: () -> Bool) async throws {
            let start = ContinuousClock.now
            while !ready() {
                guard start.duration(to: .now) < .seconds(seconds) else { throw CocoaError(.userCancelled) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        private func measure(_ sample: Sample) async throws {
            let folder = sample.root
            let file = sample.file
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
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

            var expected = ""
            var shared = ""
            var permittedPrompt = ""
            var modelMS = 0
            var approved = false
            var called = false
            controller.chatServices.confirm = { [weak controller] alert, _ in
                guard !approved, !called, alert.messageText.contains("OpenAI"),
                    alert.informativeText.contains(LiveCodex.model),
                    alert.buttons.first?.title == assistantString("Send Once"),
                    let assistant = controller?.chat?.assistant, let project = assistant.project,
                    project.excerptsOnly, project.current,
                    project.files.allSatisfy({ sample.originals[$0.url] != nil }),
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
                    prompt.utf8.elementsEqual(permittedPrompt.utf8),
                    prompt.hasSuffix(LiveCodex.exploreSuffix(expected, explaining: true))
                else {
                    XCTFail("Unexpected provider, model or prompt scope")
                    throw CancellationError()
                }
                called = true
                let start = ContinuousClock.now
                defer { modelMS = self.elapsed(start) }
                do {
                    return try await run(prompt, installation)
                } catch let failure as AssistantRunner.Failure {
                    // Only the app's fixed error category. Never log CLI diagnostics.
                    XCTFail("Provider failure \(failure)")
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
            let range = NSRange(try XCTUnwrap(text.range(of: sample.question)), in: text)
            reader.textView.setSelectedRange(range)
            reader.revealRange(range)
            XCTAssertTrue(window.makeFirstResponder(reader.textView))
            reader.finishSelection()
            // This benchmark inspects the suggested excerpts before authorizing a request.
            let start = ContinuousClock.now
            try toggleExplore(owner)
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

            let searchMS = elapsed(start)
            try await waitFor { controller.chat?.assistant.panel.ready == true && list.explainTitle != nil }
            let pin = try XCTUnwrap(list.rows.first)
            guard pin.quote.utf8.elementsEqual(sample.question.utf8), pin.url == sample.file else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let rows = [pin] + list.selected.sorted().map { list.rows[$0] }
            let addresses = try rows.map { row in
                guard sample.originals[row.url] == row.bytes else { throw CocoaError(.fileReadNoPermission) }
                return try sample.address(row.url, row.range)
            }
            let scope = try XCTUnwrap(
                AssistantProject(passages: rows.map { AssistantPassage(url: $0.url, bytes: $0.bytes, range: $0.range) })
            )
            expected = scope.source
            var permitted = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            permitted.setContext(expected, for: .project)
            permittedPrompt = permitted.prompt(
                passageString(rows.count == 1 ? "explainPin" : "explainPassages"), scope: .project, provider: model,
                explainPassages: true, exploring: true)
            shared = [
                passageString(rows.count == 1 ? "explainPin" : "explainPassages"), assistantString("Selected files"),
                expected,
            ].joined(separator: "\n\n")
            let chat = try XCTUnwrap(controller.chat)
            let panel = chat.assistant.panel
            let primary = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
            guard !primary.isHiddenOrHasHiddenAncestor, primary.isEnabled,
                chat.assistant.explorationProvider == .external(.codex),
                primary.title == passageString(list.selected.isEmpty ? "explainPin" : "explainPassages")
            else { throw CocoaError(.fileReadNoPermission) }
            XCTAssertFalse(called || approved || chat.hasConversation)
            primary.performClick(nil)
            try await waitFor(seconds: 140) { panel.ready }

            let totalMS = elapsed(start)
            XCTAssertTrue(called && approved)
            let turn = try XCTUnwrap(
                chat.assistant.lastExplorationTurn,
                "No verified answer for \(sample.id) after \(modelMS) ms of provider time. Checked \(addresses.dropFirst())."
            )
            let project = try XCTUnwrap(chat.assistant.project)
            var citations = [String]()
            for item in turn.evidence {
                let (url, range) = try XCTUnwrap(project.resolve(item))
                let source = String(decoding: try XCTUnwrap(sample.originals[url]), as: UTF8.self)
                let span = try XCTUnwrap(Range(range, in: source))
                XCTAssertEqual(String(source[span]), item.quote)
                citations.append(try sample.address(url, range))
            }
            let record: [String: Any] = [
                "providerModel": LiveCodex.model, "id": sample.id, "language": AssistantLanguage.name,
                "checked": Array(addresses.dropFirst()),
                "sources": citations, "answer": turn.answer, "search": searchMS, "model": modelMS, "total": totalMS,
            ]
            let data = try JSONSerialization.data(
                withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
            try FileHandle.standardOutput.write(contentsOf: Data("Live ".utf8) + data + Data([10]))
        }
    }
#endif
