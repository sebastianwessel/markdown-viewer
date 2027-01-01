import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class ExploreAnchorTests: XCTestCase {
    func testSentenceContextKeepsBoundariesAndOriginalUnicodeOffsets() {
        func excerpt(_ text: String, _ focus: String) -> String {
            let source = text as NSString
            let selection = source.range(of: focus)
            return source.substring(with: ExploreAnchor.context(for: selection, in: text))
        }
        XCTAssertEqual(
            excerpt("🌿 Erst prüfen. Die Frist endet um 17 Uhr. Intern bleiben.", "endet um"),
            "Die Frist endet um 17 Uhr.")
        XCTAssertEqual(excerpt("開店は朝です。閉店は午後です。次の文。", "閉店"), "閉店は午後です。")
        XCTAssertEqual(
            excerpt("Private. Set the request timeout to 30. Next.", "timeout to 30"),
            "Set the request timeout to 30.")
        XCTAssertEqual(excerpt("- [ ] Set the limit to 30. Private.", "30"), "Set the limit to 30.")
        XCTAssertEqual(excerpt("  2) [X] 🌿 Prüfe 20 Geräte.", "20"), "🌿 Prüfe 20 Geräte.")
        XCTAssertEqual(excerpt("* [x] Open [this](secret) after 5 minutes.", "5"), "5")
        XCTAssertEqual(excerpt("- [ ] Do not disclose.", "[ ]"), "[ ]")
        let longSentence = "受付は" + String(repeating: "別の窓口を経由してから、", count: 40) + "予約がある場合のみ可能です。"
        XCTAssertEqual(excerpt("前の文。" + longSentence + "次の文。", "受付"), longSentence)
        XCTAssertEqual(excerpt("See [private](hidden) first.", "private"), "private")
        XCTAssertEqual(excerpt("| Secret | Open |", "Open"), "Open")
        XCTAssertEqual(excerpt("First. Second. Third.", "First. Second."), "First. Second.")
        XCTAssertEqual(excerpt("Left\nRight", "ft\nRi"), "ft\nRi")
    }

    private func project(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for (file, source) in files {
            try Data(source.utf8).write(to: root.appendingPathComponent(file))
        }
        return root
    }

    private func explore(_ source: String, selection: String, guides: [String] = []) throws -> [RelatedPassage] {
        var documents = ["question.md": source]
        for (index, guide) in guides.enumerated() { documents["guide-\(index).md"] = guide }
        let root = try project(documents)
        let url = root.appendingPathComponent("question.md")
        let range = (source as NSString).range(of: selection)
        let index = try RelatedPassageIndex.scan(
            root: root, document: url, source: source, focus: selection, focusRange: range,
            includeAdditional: true, includeOrigin: true)
        return [index.selection(in: url, range: range, text: selection, bytes: Data(source.utf8))] + index.matches
    }

    func testCompactFieldsUseExactIdentifiersAndKeepAlternativeValues() throws {
        for name in ["shelfDepth", "shelf2B", "shelf_Depth", "étageMax", "rack.rows", "rack-rows"] {
            let question = "What value is configured for \(name)?"
            let expected = ["\(name) = narrow", "\(name): 31"]
            let others = [
                "\(name.uppercased()) = 81", "\(name)Limit: 61", "other.\(name) = 72",
                "The index mentions \(name).", "---\nstatus: archived\n---\n\n\(name): 41",
            ]
            let rows = try explore(question, selection: question, guides: others + expected)
            let selected = RelatedPassageIndex.exploreRows(in: rows)
            XCTAssertEqual(Set(selected.map { rows[$0].quote }), Set(expected))
        }
    }

    func testBareFieldSelectionDoesNotTreatLookalikesOrComparisonsAsDefinitions() throws {
        let key = "refreshTokenCount"
        let definition = "refreshTokenCount = 6"
        let rows = try explore(
            key, selection: key,
            guides: [
                definition, "refreshtokencount = 4", "refreshTokenCountOld = 2", "refreshTokenCount == 10",
                "---\nstatus: archived\n---\n\nrefreshTokenCount: 3", "# Sandbox\n\nrefreshTokenCount: 4",
            ])
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: rows).map { rows[$0].quote }, [definition])
    }

    func testACommonWordAloneDoesNotMakeAFieldRelevant() throws {
        let question = "What is the limit for evening visitors?"
        let rows = try explore(question, selection: question, guides: ["limit: 92"])
        XCTAssertTrue(RelatedPassageIndex.exploreRows(in: rows).isEmpty)
    }

    func testConflictingRulesSurviveFileOrderButCopiesStayCollapsed() throws {
        for (question, left, right) in [
            (
                "What is the inverter output limit?", "The inverter output limit is 12 mW.",
                "The inverter output limit is 12 MW."
            ),
            (
                "What is the report attachment limit?", "The report attachment limit is 12 Mb.",
                "The report attachment limit is 12 MB."
            ),
            (
                "Must operators log the export request?", "Operators must log the export request.",
                "Operators must not log the export request."
            ),
        ] {
            for guides in [[left, right, left], [right, left, right], [left + "\n\n" + right]] {
                let rows = try explore(question, selection: question, guides: guides)
                let chosen = RelatedPassageIndex.exploreRows(in: rows).map { rows[$0].quote }
                XCTAssertEqual(chosen.sorted(), [left, right].sorted())
            }
            let rows = try explore(left + "\n\n" + right, selection: left)
            XCTAssertTrue(rows.dropFirst().contains { $0.quote == right })
            XCTAssertTrue(RelatedPassageIndex.exploreRows(in: rows).isEmpty)
        }
    }

    func testCaseMutationsSurviveSelectionWithoutRepeatingExactCopies() throws {
        let question = "Which symbol is used for the instrument channel?"
        for symbol in ["Co", "pH", "relay2", "cacheID", "Ωmega"] {
            let rule = "The instrument channel uses the symbol \(symbol)."
            for index in symbol.indices where symbol[index].isLetter {
                var other = symbol
                let letter = symbol[index]
                other.replaceSubrange(
                    index...index, with: letter.isUppercase ? letter.lowercased() : letter.uppercased())
                let variant = "The instrument channel uses the symbol \(other)."
                for guides in [[rule, variant, rule], [variant, rule, variant]] {
                    let rows = try explore(question, selection: question, guides: guides)
                    let selected = RelatedPassageIndex.exploreRows(in: rows).map { rows[$0].quote }
                    XCTAssertEqual(selected.sorted(), [rule, variant].sorted())
                }
            }
        }
    }

    func testContextLabelsAreOptionalExactExcerptsAndRefreshWithTheSource() throws {
        let source = "🧭\r\nMode | Delay | Private\r\n:--- | ---: | ---\r\n🌱 Seed \\| test | 9 | Secret\r\n"
        let rows = try explore(source, selection: "9")
        let labels = rows.filter { $0.reason == .context }
        XCTAssertEqual(labels.map(\.quote), ["🌱 Seed \\| test", "Delay"])
        XCTAssertTrue(RelatedPassageIndex.exploreRows(in: rows).isEmpty)
        let checked = [rows[0]] + labels
        let excerpts = checked.map(AssistantPassage.init)
        let selected = try XCTUnwrap(AssistantProject(passages: excerpts))
        XCTAssertFalse(selected.source.contains("Secret"))
        for (file, row) in zip(selected.files, checked) {
            XCTAssertEqual((selected.source as NSString).substring(with: file.range), row.quote)
            XCTAssertEqual((source as NSString).substring(with: row.range), row.quote)
        }
        try Data("Changed".utf8).write(to: rows[0].url)
        XCTAssertNil(AssistantProject(passages: excerpts))

        let longLabel = String(repeating: "冷却 ", count: 160) + "🌿"
        let wide = try explore("Part | Delay\n---|---\n" + longLabel + " | 9", selection: "9")
        XCTAssertEqual(wide.filter { $0.reason == .context }.map(\.quote), [longLabel, "Delay"])
        let heading = try explore("## Wartezeit\n\n30 ms", selection: "30")
        XCTAssertEqual(heading.filter { $0.reason == .context }.map(\.quote), ["## Wartezeit"])
        let underlined = try explore("Delay\n=====\n\n15 s", selection: "15")
        XCTAssertEqual(underlined.filter { $0.reason == .context }.map(\.quote), ["Delay"])
        for text in ["A | B\nno table\nX | 9", "## [Title](hidden)\n\n9", "<!--\n## Hidden\n9\n-->"] {
            XCTAssertFalse(try explore(text, selection: "9").contains { $0.reason == .context })
        }
    }

    func testHistoricalLabelsSurviveQuestionRemovalWithoutSharingFrontMatter() throws {
        let question = "What is the export timeout?"
        let fact = "Set the export timeout to 20 seconds."
        let header = "---\nsuperseded_by: private-target\n---\n\n"
        let rows = try explore(header + question, selection: question, guides: [header + fact])
        let old = try XCTUnwrap(rows.dropFirst().first { $0.quote == fact })
        XCTAssertTrue(rows[0].isRetired && old.isRetired)
        let excerpts = [rows[0], old].map(AssistantPassage.init)
        let project = try XCTUnwrap(AssistantProject(passages: excerpts, includeSourceStatus: true))
        XCTAssertEqual(project.files.map(\.isRetired), [true, true])
        XCTAssertTrue(project.files.allSatisfy { !$0.snapshot && $0.current })
        XCTAssertFalse(project.source.contains("private-target"))
        XCTAssertFalse(try XCTUnwrap(AssistantProject(passages: [excerpts[0]])).source.contains("Historical"))
        var conversation = AssistantConversation(markdown: nil, diff: nil, selection: nil)
        conversation.setContext(project.source, for: .project)
        let prompt = conversation.prompt(
            question, scope: .project, provider: .external(.codex), explainPassages: true, exploring: true)
        XCTAssertTrue(prompt.contains("Historical source"))
        XCTAssertTrue(prompt.contains(project.source))
        let turn = AssistantTurn(
            question: question, provider: .onDevice, scope: .project, project: project, replying: nil,
            analyzing: false, focused: nil, exploring: true, requireCheckedEvidence: false)
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        XCTAssertEqual(context.input.passages, [fact])
        XCTAssertEqual(context.input.historicalIDs, [1])
        XCTAssertEqual(context.input.source(1), "S1 (historical source, does not establish current policy): \(fact)")
        XCTAssertFalse(context.input.history.contains("private-target"))
    }

    func testArchivedDefinitionCannotSupplyMissingUnitForCurrentInstruction() throws {
        let value = "Set the settling interval to 17."
        let definition = "The settling interval is measured in minutes."
        for retired in [false, true] {
            let header = retired ? "---\nstatus: archived\n---\n\n" : ""
            let rows = try explore(value, selection: value, guides: [header + definition])
            let rule = try XCTUnwrap(rows.first { $0.quote == definition })
            let project = try XCTUnwrap(
                AssistantProject(
                    passages: [rows[0], rule].map(AssistantPassage.init), includeSourceStatus: true))
            let answer = PassageAnswer("The settling interval is 17 minutes. [[cite:@1]] [[cite:@2]]", project: project)
            XCTAssertEqual(answer == nil, retired)
            XCTAssertNotNil(PassageAnswer("The unit is minutes. [[cite:@2]]", project: project))
            var conversation = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            conversation.setContext(project.source, for: .project)
            let turn = AssistantTurn(
                question: "How long is the settling interval?", provider: .onDevice, scope: .project, project: project,
                replying: nil, analyzing: false, focused: nil, exploring: true, requireCheckedEvidence: false)
            let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
            let response = LocalEvidenceReasoner.Response(points: [
                .init(detail: "Interval", sources: [1, 2], answer: "The settling interval is 17 minutes.")
            ])
            if retired {
                XCTAssertThrowsError(try context.render(response))
            } else {
                XCTAssertNoThrow(try context.render(response))
            }
        }
    }

    func testSupplementaryEvidenceDoesNotDisplacePrimaryResultsOrRepeatQuotes() throws {
        let subject = "harvest_window"
        let source = "Choose the harvest_window setting."
        let details = """
            🍇 harvest_window = Thursday
            harvest_window = Friday
            harvest_window = Friday
            harvest_window = Saturday
            harvest_window = Sunday
            unrelated settings
            """
        let root = try project(["decision.md": source, "orchard.md": details, "fallow.md": "harvest_window = unset"])
        let url = root.appendingPathComponent("decision.md")
        let first = try RelatedPassageIndex.scan(root: root, document: url, source: source, focus: subject)
        let expanded = try RelatedPassageIndex.scan(
            root: root, document: url, source: source, focus: subject, previous: first.library, includeAdditional: true)
        XCTAssertEqual(first.matches.count, 2)
        XCTAssertEqual(expanded.matches.prefix(2).map(\.url), first.matches.map(\.url))
        let quotes = expanded.matches.filter { $0.url.lastPathComponent == "orchard.md" }
        let rules = Set(details.split(separator: "\n").map(String.init).filter { $0.contains(subject) })
        XCTAssertEqual(quotes.map(\.quote).sorted(), rules.sorted())
        for passage in quotes {
            XCTAssertTrue(passage.quote.contains(subject))
            XCTAssertEqual((details as NSString).substring(with: passage.range), passage.quote)
        }
    }

    func testDraftReadAndCompareExploreOnlyVisibleCurrentSelections() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let saved = "# Staffing\n\nLast Monday.\n"
        let root = try project(["shift.md": saved])
        let url = root.appendingPathComponent("shift.md")
        let owner = try ReaderWindow(root: root, document: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setContentSize(NSSize(width: 1280, height: 720))
        owner.showWindow(nil)
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        let phrase = "Next Friday"
        XCTAssertTrue(
            writer.editor.insertLiteral("**Next Friday**.", replacing: (saved as NSString).range(of: "Last Monday.")))
        writer.editor.setSelectedRange(NSRange(location: 2, length: 8))
        var oldAction: (() -> Void)?
        for mode in [ReaderDocumentMode.read, .compare] {
            owner.showDraftMode(mode)
            XCTAssertEqual(writer.mode, mode)
            window.contentView?.layoutSubtreeIfNeeded()
            let visible = writer.visibleText
            XCTAssertTrue(window.makeFirstResponder(visible))
            let occurrence = (visible.string as NSString).range(of: phrase)
            guard occurrence.location != NSNotFound else { return XCTFail("Missing rendered draft") }
            visible.setSelectedRange(occurrence)
            oldAction?()
            XCTAssertFalse(owner.exploreActive)
            oldAction = try XCTUnwrap(owner.relatedPassages.selectionAction()).perform
            let pin = try XCTUnwrap(owner.captureExploreAnchor())
            XCTAssertTrue(pin.isDraft)
            XCTAssertEqual(pin.source, writer.editor.string)
            XCTAssertEqual(pin.saved, saved)
            XCTAssertEqual((pin.source as NSString).substring(with: pin.range), phrase)
            visible.setSelectedRange(NSRange())
            XCTAssertNil(owner.captureExploreAnchor())
            XCTAssertTrue(owner.restoreExploreAnchor(pin))
            XCTAssertEqual(writer.mode, mode)
            XCTAssertEqual(visible.selectedRange(), occurrence)
            if mode == .compare {
                func readers(_ view: NSView) -> [ReaderView] {
                    if let reader = view as? ReaderView { return [reader] }
                    return view.subviews.flatMap(readers)
                }
                let comparison = try XCTUnwrap(writer.presentation?.view)
                let previous = try XCTUnwrap(
                    readers(comparison).first {
                        $0 !== writer.draftSurface && !$0.isHiddenOrHasHiddenAncestor
                            && $0.textView.string.contains("Last Monday.")
                    })
                XCTAssertTrue(window.makeFirstResponder(previous.textView))
                XCTAssertTrue(writer.isViewingBaseline)
                XCTAssertNil(owner.captureExploreAnchor())
                XCTAssertNil(owner.relatedPassages.selectionAction())
            }
        }
        writer.showEditor()
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), Data(saved.utf8))
        XCTAssertNil(window.attachedSheet)
    }

    func testExploreBarAndEditorMenuUseOnlyTheSelectedPassage() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let phrase = "entrée des artistes"
        let source = "# Répétition\n\nRetrouvez le groupe à l’\(phrase).\n\nLe studio ouvre à 10 h."
        let root = try project(["Accueil.md": source])
        let url = root.appendingPathComponent("Accueil.md")
        let owner = try ReaderWindow(root: root, document: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 780, height: 520))
        owner.showWindow(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let reader = owner.reader
        XCTAssertTrue(window.makeFirstResponder(reader.textView))
        let range = (reader.textView.string as NSString).range(of: phrase)
        reader.textView.setSelectedRange(range)
        reader.revealRange(range)
        reader.finishSelection()
        let bar = try XCTUnwrap(reader.selectionToolbar)
        XCTAssertEqual(bar.buttons.first?.accessibilityLabel(), passageString("related"))
        for button in bar.buttons {
            XCTAssertNotNil(button.image)
            XCTAssertEqual(button.accessibilityLabel(), button.title)
        }
        if let first = bar.buttons.first, let last = bar.buttons.last, first !== last {
            let rtl = reader.textView.userInterfaceLayoutDirection == .rightToLeft
            XCTAssertEqual(first.frame.midX > last.frame.midX, rtl)
        }
        let line = try XCTUnwrap(reader.selectionRects(for: range).last)
        XCTAssertGreaterThanOrEqual(bar.frame.minY, line.minY, "Keep the actions off the unrelated heading")
        try await captureExploreWindow(window, named: "reader-selection-narrow")
        reader.dismissSelectionActions()

        // Reproduce the single-line layout seen with both panes at their
        // narrow settings, independent of the test Mac’s restored divider positions.
        let panes = try XCTUnwrap(window.contentViewController as? NSSplitViewController).splitView
        panes.setPosition(205, ofDividerAt: 0)
        panes.setPosition(panes.bounds.maxX - 180, ofDividerAt: 1)
        window.contentView?.layoutSubtreeIfNeeded()
        reader.revealRange(range)
        reader.finishSelection()
        let adjusted = try XCTUnwrap(reader.selectionToolbar)
        let title = (reader.textView.string as NSString).range(of: "Répétition")
        let titleFrame = try XCTUnwrap(reader.selectionAnchorRect(for: title))
        XCTAssertGreaterThanOrEqual(adjusted.frame.minY, titleFrame.maxY)
        XCTAssertFalse(reader.selectionRects(for: range).contains(where: adjusted.frame.intersects))
        try await captureExploreWindow(window, named: "reader-selection-adjusted")
        reader.dismissSelectionActions()

        let sessions = WritingSessions()
        defer { withExtendedLifetime(sessions) {} }
        let writer = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        let editor = writer.editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        window.contentView?.layoutSubtreeIfNeeded()
        func exploreItem(for range: NSRange) throws -> NSMenuItem? {
            editor.setSelectedRange(range)
            let rect = window.convertFromScreen(editor.firstRect(forCharacterRange: range, actualRange: nil))
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: NSPoint(x: rect.midX, y: rect.midY),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return editor.menu(for: event)?.item(withTitle: passageString("related"))
        }
        let sourceText = editor.string as NSString
        let item = try XCTUnwrap(exploreItem(for: sourceText.range(of: phrase)))
        XCTAssertEqual(item.toolTip, owner.relatedPassages.selectionHelp)
        XCTAssertNotNil(item.image)
        XCTAssertNil(try exploreItem(for: sourceText.range(of: " ", options: .backwards)))
        editor.setSelectedRange(NSRange())
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertFalse(owner.relatedPassages.hasWorkspace)
        XCTAssertNil(window.attachedSheet)
    }

    func testEditorScrollAndResizeDismissExploreWithoutChangingThePassage() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let phrase = "équipe 🛰"
        let source = "# Réunion\n\nUne **\(phrase)**.\n\n" + String(repeating: "Ordre du jour.\n\n", count: 60)
        let root = try project(["agenda.md": source])
        let url = root.appendingPathComponent("agenda.md")
        let owner = try ReaderWindow(root: root, document: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 940, height: 540))
        owner.showWindow(nil)
        let sessions = WritingSessions()
        defer { withExtendedLifetime(sessions) {} }
        let writer = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        let editor = writer.editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        window.contentView?.layoutSubtreeIfNeeded()
        let selection = (source as NSString).range(of: phrase)
        editor.setSelectedRange(selection)
        editor.scrollRangeToVisible(selection)
        editor.showSelectionBar()
        XCTAssertNotNil(editor.selectionBar)
        let clip = writer.scroll.contentView
        let origin = clip.bounds.origin
        clip.scroll(to: NSPoint(x: origin.x, y: origin.y + 24))
        writer.scroll.reflectScrolledClipView(clip)
        XCTAssertNotEqual(clip.bounds.origin, origin)
        XCTAssertNil(editor.selectionBar)
        clip.scroll(to: origin)
        writer.scroll.reflectScrolledClipView(clip)
        editor.showSelectionBar()
        XCTAssertNotNil(editor.selectionBar)
        let size = clip.frame.size
        window.setContentSize(NSSize(width: 1100, height: 640))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNotEqual(clip.frame.size, size)
        XCTAssertNil(editor.selectionBar)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertEqual(editor.string, source)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertFalse(owner.relatedPassages.hasWorkspace)
    }

    func testReadAndEditorPinExactOccurrenceAcrossFocusModeAndRevisionChanges() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let phrase = "équipe 🛰"
        let source = "\u{feff}# Réunion\r\n\r\nUne **\(phrase)**.\r\n\r\nUne autre **\(phrase)**.\r\n"
        let root = try project(["agenda.md": source])
        let url = root.appendingPathComponent("agenda.md")
        let owner = try ReaderWindow(root: root, document: url)
        defer { owner.close() }
        let sessions = WritingSessions()
        owner.onEditMarkdown = { [weak owner] url, range, source in
            if let owner { sessions.edit(url, selection: range, source: source, owner: owner) }
        }
        let window = try XCTUnwrap(owner.window)
        window.setContentSize(NSSize(width: 1024, height: 640))
        owner.showWindow(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let text = owner.reader.textView
        let second = (text.string as NSString).range(of: phrase, options: .backwards)
        text.setSelectedRange(second)
        let read = try XCTUnwrap(owner.captureExploreAnchor())
        XCTAssertEqual(read.range, (read.source as NSString).range(of: phrase, options: .backwards))
        text.setSelectedRange(NSRange())
        XCTAssertNil(owner.captureExploreAnchor())
        XCTAssertTrue(owner.restoreExploreAnchor(read))
        XCTAssertEqual(text.selectedRange(), second)
        owner.editMarkdown(nil)
        for _ in 0..<200 where owner.writer == nil { try await Task.sleep(for: .milliseconds(20)) }
        let editor = try XCTUnwrap(owner.writer?.editor)
        XCTAssertTrue(owner.exploreAnchorIsCurrent(read))
        XCTAssertTrue(window.makeFirstResponder(editor))
        let draftRange = (editor.string as NSString).range(of: phrase, options: .backwards)
        editor.setSelectedRange(draftRange)
        let clean = try XCTUnwrap(owner.captureExploreAnchor())
        XCTAssertEqual(clean.range, draftRange)
        XCTAssertNotEqual(clean.range, read.range)
        XCTAssertEqual(clean.saved, editor.string)
        editor.showSelectionBar()
        let action = try XCTUnwrap(editor.selectionBar)
        let selected = editor.convert(
            window.convertFromScreen(editor.firstRect(forCharacterRange: draftRange, actualRange: nil)), from: nil)
        XCTAssertGreaterThanOrEqual(action.frame.minY, selected.maxY, "Keep Explore with the second occurrence")
        try await captureExploreWindow(window, named: "editor-selection")
        editor.setSelectedRange(NSRange())
        XCTAssertNil(editor.selectionBar)
        editor.insertText("!", replacementRange: NSRange())
        XCTAssertFalse(owner.exploreAnchorIsCurrent(clean))
        XCTAssertFalse(owner.restoreExploreAnchor(read))
        editor.setSelectedRange((editor.string as NSString).range(of: phrase, options: .backwards))
        let modified = try XCTUnwrap(owner.captureExploreAnchor())
        XCTAssertNotEqual(modified.source, modified.saved)
        editor.setSelectedRange(NSRange())
        XCTAssertTrue(owner.restoreExploreAnchor(modified))
        XCTAssertEqual(editor.selectedRange(), modified.range)
        editor.insertText("", replacementRange: NSRange(location: 0, length: 1))
        XCTAssertFalse(owner.exploreAnchorIsCurrent(modified))
        XCTAssertTrue(owner.restoreExploreAnchor(read))
        XCTAssertNil(owner.writer)
        XCTAssertTrue(owner.exploreAnchorIsCurrent(clean))
        XCTAssertTrue(owner.restoreExploreAnchor(clean))
        for _ in 0..<200 where owner.writer == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(owner.writer?.editor.selectedRange(), draftRange)
    }
}
