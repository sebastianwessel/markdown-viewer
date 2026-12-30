import AppKit
import XCTest

@testable import ReaderRendering

final class SnapshotComparisonTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/sample/Guide.md")

    @MainActor
    private func reader(width: CGFloat = 340) -> ReaderView {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.frame = NSRect(x: 0, y: 0, width: width, height: 420)
        reader.showsInlineDocumentProperties = false
        reader.allowsMediaInspection = false
        reader.allowsCodeCopy = false
        return reader
    }

    @MainActor
    func testPairedSnapshotsMatchIndividualRevisionsInAllPresentations() throws {
        let before = "---\nstatus: old\n---\n\n# Pilot\n\nWait **20 s**.\n\n```swift\nlet code = 404\n```\n"
        let current =
            before.replacingOccurrences(of: "old", with: "new")
            .replacingOccurrences(of: "20 s", with: "30 s").replacingOccurrences(of: "404", with: "403")
            + "\n- Added 🦊\n"
        let previous = reader()
        let comparison = reader()
        let single = reader()
        for leftRaw in [false, true] {
            for rightRaw in [false, true] {
                let both = try ReaderView.showComparedPair(
                    before: before, at: url, in: previous, raw: leftRaw,
                    current: current, at: url, in: comparison, raw: rightRaw)
                XCTAssertEqual(both.previous.map(\.kind), both.current.map(\.kind))
                XCTAssertEqual(both.previous.map(\.title), both.current.map(\.title))
                XCTAssertEqual(both.previous.map(\.sourceLine), both.current.map(\.sourceLine))
                XCTAssertEqual(
                    previous.documentProperties?.rawYAML, ReaderDocumentProperties(markdown: before)?.rawYAML)
                XCTAssertEqual(
                    comparison.documentProperties?.rawYAML, ReaderDocumentProperties(markdown: current)?.rawYAML)
                for (pane, changes, isCurrent) in [(previous, both.previous, false), (comparison, both.current, true)] {
                    let one = try single.showComparedSnapshot(
                        isCurrent ? current : before, at: url, against: isCurrent ? before : current,
                        otherURL: url, isCurrent: isCurrent, raw: isCurrent ? rightRaw : leftRaw,
                        otherRaw: isCurrent ? leftRaw : rightRaw)
                    XCTAssertEqual(single.textView.string, pane.textView.string)
                    XCTAssertEqual(single.headings, pane.headings)
                    XCTAssertEqual(one.map(\.range), changes.map(\.range))
                    let marks = try XCTUnwrap(pane.textView as? MediaTextView).changeMarks
                    XCTAssertEqual(marks.map(\.range), changes.map(\.range))
                    XCTAssertEqual(marks.map(\.tone), (single.textView as? MediaTextView)?.changeMarks.map(\.tone))
                }
            }
        }
    }

    @MainActor
    func testIntactRenderedSnapshotsShareChangeAnchorsAndMarkerTones() throws {
        let old = "# Intro\n\nRemoved paragraph\n\n# Shared\n\n**Old** details.\n\nStable paragraph."
        let new = "# Intro\n\n# Shared\n\n**New** details.\n\nStable paragraph.\n\nAdded ending."
        let left = reader()
        let right = reader()
        let before = try left.showComparedSnapshot(
            old, at: url, against: new, otherURL: url, isCurrent: false, raw: false)
        let after = try right.showComparedSnapshot(
            new, at: url, against: old, otherURL: url, isCurrent: true, raw: false)
        XCTAssertEqual(left.textView.string, "Intro\nRemoved paragraph\nShared\nOld details.\nStable paragraph.\n")
        XCTAssertEqual(right.textView.string, "Intro\nShared\nNew details.\nStable paragraph.\nAdded ending.\n")
        XCTAssertEqual(before.map(\.kind), [.removed, .modified, .added])
        XCTAssertEqual(after.map(\.kind), before.map(\.kind))
        XCTAssertEqual(after.map(\.title), before.map(\.title))
        XCTAssertEqual(after[0].range.length, 0)
        XCTAssertEqual(before[2].range, NSRange(location: left.textView.string.utf16.count, length: 0))
        XCTAssertEqual(right.headings.map(\.title), ["Intro", "Shared"])

        for (reader, changes, tones) in [
            (left, before, [ReaderChangeMark.Tone.removed, .removed, .added]),
            (right, after, [.removed, .added, .added]),
        ] {
            reader.layoutSubtreeIfNeeded()
            let marks = try XCTUnwrap(reader.textView as? MediaTextView).changeMarks
            XCTAssertEqual(marks.map(\.tone), tones)
            XCTAssertEqual(marks.map(\.range), changes.map(\.range))
            let anchors = try changes.map { try XCTUnwrap(reader.verticalPosition(for: $0.range)) }
            XCTAssertEqual(anchors, anchors.sorted())
            XCTAssertGreaterThan(anchors.last ?? 0, anchors.first ?? 0)
        }
        try right.showDocument(new, at: url)
        XCTAssertTrue(try XCTUnwrap(right.textView as? MediaTextView).changeMarks.isEmpty)
    }

    @MainActor
    func testRawSnapshotKeepsCRLFAndUnicodeAndMapsHeadingsAndChanges() throws {
        let old = "---\r\nstatus: old\r\n---\r\n\r\n# 🦊 **Title**\r\n\r\nKeep\r\n"
        let new = "---\r\nstatus: new\r\n---\r\n\r\n# 🦊 **Title**\r\n\r\nKeep\r\n\r\n+ new trailing line"
        let left = reader()
        let right = reader()
        let before = try left.showComparedSnapshot(
            old, at: url, against: new, otherURL: url, isCurrent: false, raw: true)
        let after = try right.showComparedSnapshot(
            new, at: url, against: old, otherURL: url, isCurrent: true, raw: true)
        XCTAssertEqual(left.textView.string, old)
        XCTAssertEqual(right.textView.string, new)
        XCTAssertEqual(before.map(\.kind), [.modified, .added])
        XCTAssertEqual(after.map(\.kind), before.map(\.kind))
        XCTAssertEqual(before[1].range, NSRange(location: old.utf16.count, length: 0))
        XCTAssertEqual((new as NSString).substring(with: after[0].range), "status: new\r\n")
        XCTAssertEqual((new as NSString).substring(with: after[1].range), "\r\n+ new trailing line")
        XCTAssertEqual(right.headings.map(\.title), ["🦊 Title"])
        let selection = (new as NSString).range(of: "🦊 **Title**")
        XCTAssertEqual(right.sourceRange(for: selection), selection)

        let empty = reader()
        let added = try empty.showComparedSnapshot(
            "", at: url, against: new, otherURL: url, isCurrent: false, raw: true)
        XCTAssertEqual(added.map(\.kind), [.added])
        XCTAssertEqual(added.first?.range, NSRange(location: 0, length: 0))
        XCTAssertNotNil(empty.verticalPosition(for: added[0].range))
        XCTAssertEqual(try XCTUnwrap(empty.textView as? MediaTextView).changeMarks.first?.tone, .added)
    }

    @MainActor
    func testMixedSnapshotsProjectTheSameSourceEditsIntoEitherRenderedPane() throws {
        let old =
            "---\r\nstatus: old\r\n---\r\n# 🦊 **Title**\r\n\r\nKeep **old** text.\r\n\r\n```swift\r\nlet name = \"🦊\"\r\nlet count = 2\r\nprint(name)\r\n```\r\n"
        let new =
            old.replacingOccurrences(of: "old", with: "new").replacingOccurrences(of: "2", with: "3")
            + "\r\nAdded ending."
        for isCurrent in [true, false] {
            let rendered = reader()
            let raw = reader()
            let source = isCurrent ? new : old
            let other = isCurrent ? old : new
            let visible = try rendered.showComparedSnapshot(
                source, at: url, against: other, otherURL: url,
                isCurrent: isCurrent, raw: false, otherRaw: true)
            let literal = try raw.showComparedSnapshot(
                other, at: url, against: source, otherURL: url,
                isCurrent: !isCurrent, raw: true, otherRaw: false)
            XCTAssertEqual(raw.textView.string, other)
            XCTAssertEqual(raw.headings, rendered.headings)
            XCTAssertEqual(literal.map(\.kind), [.modified, .modified, .modified, .added])
            XCTAssertEqual(literal.map(\.kind), visible.map(\.kind))
            XCTAssertEqual(literal.map(\.title), visible.map(\.title))
            XCTAssertEqual(literal.map(\.sourceLine), [2, 6, 10, 13])
            XCTAssertEqual(literal.map(\.sourceLine), visible.map(\.sourceLine))
            XCTAssertEqual(ReaderDocumentProperties(markdown: source)?.sourceLineCount, 3)
            let storage = try XCTUnwrap(rendered.textView.textStorage)
            XCTAssertEqual(
                visible.map { storage.mutableString.substring(with: $0.range) },
                [
                    "", isCurrent ? "Keep new text.\n" : "Keep old text.\n",
                    isCurrent ? "let count = 3\n" : "let count = 2\n", isCurrent ? "Added ending.\n" : "",
                ])
            XCTAssertEqual(visible.first?.range, NSRange(location: 0, length: 0))
            if !isCurrent {
                XCTAssertEqual(visible.last?.range, NSRange(location: storage.length, length: 0))
            }
            let marks = try XCTUnwrap(rendered.textView as? MediaTextView).changeMarks
            XCTAssertEqual(marks.map(\.range), visible.map(\.range))
            XCTAssertEqual(marks.first?.tone, isCurrent ? .added : .removed)
            for token in [isCurrent ? "new" : "old", isCurrent ? "3" : "2"] {
                let range = storage.mutableString.range(of: token)
                XCTAssertEqual(
                    rendered.sourceRange(for: range),
                    (source as NSString).range(of: token, options: .backwards))
                let tint = try XCTUnwrap(
                    storage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor)
                if storage.attribute(ReaderTextStyle.codeBlock, at: range.location, effectiveRange: nil) == nil {
                    XCTAssertEqual(tint.alphaComponent, 0.30, accuracy: 0.01)
                } else {
                    XCTAssertGreaterThan(tint.alphaComponent, 0)
                    XCTAssertNotNil(storage.attribute(.underlineStyle, at: range.location, effectiveRange: nil))
                }
            }
            XCTAssertTrue(
                try rendered.showComparedSnapshot(
                    source, at: url, against: source, otherURL: url,
                    isCurrent: isCurrent, raw: false, otherRaw: true
                ).isEmpty)
        }
    }

    @MainActor
    func testMixedSnapshotsRetainEmptyAndListAnchorsWithoutMarkingTheNextItem() throws {
        let old = "# Intro\n\n- First\n- Last\n"
        let new = "# Intro\n\n- First\n- **New**\n- Last\n"
        for source in [old, new, ""] {
            let rendered = reader()
            let changes = try rendered.showComparedSnapshot(
                source, at: url, against: source == new ? old : new,
                otherURL: url, isCurrent: source == new, raw: false, otherRaw: true)
            let change = try XCTUnwrap(changes.first)
            XCTAssertEqual(changes.count, 1)
            XCTAssertEqual(change.kind, .added)
            let text = rendered.textView.string as NSString
            XCTAssertEqual(text.substring(with: change.range), source == new ? "•\tNew\n" : "")
            XCTAssertEqual(
                change.range.location, source.isEmpty ? 0 : text.range(of: "•\tFirst\n").upperBound)
            XCTAssertNotNil(rendered.verticalPosition(for: change.range))
        }
    }

    @MainActor
    func testMixedSnapshotsKeepParagraphLinesAndTableRowsSeparate() throws {
        let source =
            "First line\nChanged **word**\nLast line\n\n| Status | Name |\n| --- | --- |\n| Changed | Alex |\n| Unchanged | Sam |\n"
        let rendered = reader()
        let edits = try rendered.showComparedSnapshot(
            source, at: url,
            against: source.replacingOccurrences(of: "Changed", with: "Before"), otherURL: url,
            isCurrent: true, raw: false, otherRaw: true)
        let text = rendered.textView.string as NSString
        XCTAssertEqual(
            edits.map { text.substring(with: $0.range).trimmingCharacters(in: .whitespacesAndNewlines) },
            ["Changed word", "Changed\tAlex"])
        XCTAssertEqual(edits.last?.range, text.range(of: "\tChanged\tAlex\n"))
        for unchanged in ["Last line", "Unchanged"] {
            let offset = text.range(of: unchanged).location
            XCTAssertNil(
                rendered.textView.textStorage?.attribute(
                    ReaderChangeMark.attribute, at: offset, effectiveRange: nil))
        }
    }

    @MainActor
    func testSemanticChangeLinesStayStableAcrossLayouts() throws {
        let old =
            "# Intro\n\nFirst line\nOld line\nLast line\n\n```swift\nlet name = \"🦊\"\nlet count = 2\nprint(name)\n```"
        let new = old.replacingOccurrences(of: "Old", with: "New").replacingOccurrences(
            of: "2", with: "3")
        let view = reader()
        let raw = try view.showRawComparison(new, at: url, comparedWith: old)
        let inline = try view.showDocument(new, at: url, comparedWith: old)
        XCTAssertEqual(raw.map(\.sourceLine), [4, 9])
        XCTAssertEqual(inline.map(\.sourceLine), raw.map(\.sourceLine))
        for current in [true, false] {
            let split = try view.showComparedSnapshot(
                current ? new : old, at: url,
                against: current ? old : new, otherURL: url, isCurrent: current, raw: false)
            XCTAssertEqual(split.map(\.sourceLine), raw.map(\.sourceLine))
        }
        let removed = try view.showComparedSnapshot(
            new.replacingOccurrences(of: "let count = 3\n", with: ""),
            at: url, against: new, otherURL: url, isCurrent: true, raw: false)
        XCTAssertEqual(removed.map(\.sourceLine), [9])
    }

    @MainActor
    func testMixedDiagramLineChangePointsToTheAttachment() throws {
        let source = "# Keep\n\n```mermaid\nflowchart LR\nA-->B\nB-->C\n```\n\nEnding."
        let rendered = reader()
        let edits = try rendered.showComparedSnapshot(
            source, at: url,
            against: source.replacingOccurrences(of: "A-->B", with: "D-->B"), otherURL: url,
            isCurrent: true, raw: false, otherRaw: true)
        let text = rendered.textView.string as NSString
        let range = try XCTUnwrap(edits.first).range
        XCTAssertEqual(text.substring(with: range), "\u{fffc}")
    }

    @MainActor
    func testRawInlineStylesDeletedAndAddedTextAndRetainsRawSyntax() throws {
        let reader = reader()
        let old = "# Title\n\n**old** 🦊\n\nKeep"
        let new = "# Title\n\n**new** 🦊\n\nKeep"
        let changes = try reader.showRawComparison(new, at: url, comparedWith: old)
        XCTAssertEqual(changes.map(\.kind), [.modified])
        let text = try XCTUnwrap(reader.textView.textStorage)
        XCTAssertEqual(text.string, "# Title\n\n**old** 🦊\n**new** 🦊\n\nKeep")
        let removed = text.mutableString.range(of: "**old** 🦊")
        let added = text.mutableString.range(of: "**new** 🦊")
        XCTAssertNotNil(text.attribute(.strikethroughStyle, at: removed.location, effectiveRange: nil))
        XCTAssertNotNil(text.attribute(.underlineStyle, at: added.location, effectiveRange: nil))
        XCTAssertEqual(reader.sourceRange(for: added), (new as NSString).range(of: "**new** 🦊"))
        XCTAssertNil(reader.sourceRange(for: removed))
        XCTAssertEqual(try XCTUnwrap(reader.textView as? MediaTextView).changeMarks.map(\.tone), [.removed, .added])
        try reader.showRawMarkdown(new, at: url)
        XCTAssertEqual(reader.textView.string, new)
        XCTAssertTrue(try XCTUnwrap(reader.textView as? MediaTextView).changeMarks.isEmpty)

        let noNewline = try reader.showRawComparison("new", at: url, comparedWith: "old")
        XCTAssertEqual(noNewline.count, 1)
        XCTAssertEqual(reader.textView.string, "old\nnew")
    }

    @MainActor
    func testNativeGutterSegmentsFollowTextKitLinesAndKeepSeparateLanes() throws {
        let reader = reader(width: 440)
        try reader.showDocument("A fresh 🦊 route.", at: url, comparedWith: "An old 🦊 route.")
        let host = try XCTUnwrap(reader.textView as? MediaTextView)
        reader.layoutSubtreeIfNeeded()
        let layout = try XCTUnwrap(host.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        let segments = host.changeMarkSegments(in: host.bounds)
        let red = try XCTUnwrap(segments.first { $0.tone == .removed })
        let green = try XCTUnwrap(segments.first { $0.tone == .added })
        XCTAssertEqual(red.frame.minY, green.frame.minY, accuracy: 1)
        XCTAssertFalse(red.frame.intersects(green.frame))
        for segment in segments {
            XCTAssertGreaterThanOrEqual(segment.frame.minX, 0)
            XCTAssertLessThan(segment.frame.maxX, host.textContainerOrigin.x)
            XCTAssertGreaterThan(segment.frame.height, 3)
        }

        try reader.showComparedSnapshot("", at: url, against: "Added", otherURL: url, isCurrent: false, raw: false)
        let tick = try XCTUnwrap(host.changeMarkSegments(in: host.bounds).first)
        XCTAssertEqual(tick.tone, .added)
        XCTAssertEqual(tick.frame.height, 2)
        XCTAssertEqual(tick.frame.minY, host.textContainerOrigin.y)
    }

    @MainActor
    func testRangeSpansRetainWrappedHeightAndZeroLengthAnchors() throws {
        let reader = reader(width: 210)
        let source =
            "# Heading\n\n" + String(repeating: "A long 🦊 paragraph with wrapping. ", count: 8)
            + "\n\n## Next\n\nEnding"
        try reader.showDocument(source, at: url)
        reader.restoreScrollPosition(.zero)
        let text = reader.textView.string as NSString
        let start = text.range(of: "A long").location
        let end = text.range(of: "Next").location
        let paragraph = NSRange(start..<end)
        let ranges = [
            paragraph, NSRange(location: start, length: 0), NSRange(location: text.length, length: 0),
            NSRange(location: text.length, length: 1),
        ]
        let spans = reader.verticalSpans(for: ranges)
        let span = try XCTUnwrap(spans[0])
        let anchor = try XCTUnwrap(spans[1])
        let eof = try XCTUnwrap(spans[2])
        let lastWord = text.range(of: "wrapping", options: .backwards)
        let lastLine = try XCTUnwrap(reader.verticalPosition(for: lastWord))
        XCTAssertGreaterThan(lastLine, anchor.upperBound)
        XCTAssertTrue(span.contains(lastLine))
        XCTAssertEqual(span.lowerBound, anchor.lowerBound, accuracy: 0.1)
        XCTAssertEqual(anchor.lowerBound, anchor.upperBound)
        XCTAssertEqual(eof.lowerBound, eof.upperBound)
        XCTAssertLessThanOrEqual(span.upperBound, try XCTUnwrap(reader.verticalPosition(forHeading: "next")))
        XCTAssertNil(spans[3])
        try reader.showRawMarkdown("", at: url)
        let empty = try XCTUnwrap(reader.verticalSpans(for: [NSRange(location: 0, length: 0)])[0])
        XCTAssertEqual(empty.lowerBound, empty.upperBound)
    }

    @MainActor
    func testInlineRemovalKeepsOnlyTheDisplayedOutlineAndCannotAnchorNotes() throws {
        let earlier = "# Removed document\r\n\r\n## Steps\r\n\r\n🦊 Old text.\r\n\r\n## Steps\r\n"
        for raw in [false, true] {
            let view = reader()
            func show(_ current: String) throws {
                if raw {
                    try view.showRawComparison(current, at: url, comparedWith: earlier)
                } else {
                    try view.showDocument(current, at: url, comparedWith: earlier)
                }
            }
            try show("")
            XCTAssertEqual(view.headings.map(\.id), ["removed-document", "steps", "steps-1"])
            let last = (view.textView.string as NSString).range(of: "Steps", options: .backwards)
            XCTAssertEqual(
                try XCTUnwrap(view.verticalPosition(forHeading: "steps-1")),
                try XCTUnwrap(view.verticalPosition(for: last)), accuracy: 0.1)
            XCTAssertNil(view.sourceRange(for: last))
            try show("No headings in the current revision.")
            XCTAssertTrue(view.headings.isEmpty)
            XCTAssertNil(view.verticalPosition(forHeading: "steps-1"))
        }
    }

    @MainActor
    func testRenderedCodeMarksOnlyEditedLinesAndKeepsAdjacentProseIndependent() throws {
        let old = "# Intro\n\nUse the old value.\n\n```swift\nlet name = \"🦊\"\nlet count = 2\nprint(name)\n```"
        let new =
            "# Intro\n\nUse the new value.\n\n```swift\nlet name = \"🦊\"\nlet count = 3\nprint(name)\nprint(count)\n```"
        for isCurrent in [true, false] {
            let view = reader()
            let changes = try view.showComparedSnapshot(
                isCurrent ? new : old, at: url,
                against: isCurrent ? old : new, otherURL: url, isCurrent: isCurrent, raw: false)
            let storage = try XCTUnwrap(view.textView.textStorage)
            XCTAssertEqual(changes.map(\.kind), [.modified, .modified, .added])
            XCTAssertEqual(changes.map(\.title), ["Use the new value.", "let count = 3", "print(count)"])
            XCTAssertEqual(
                changes.map { storage.mutableString.substring(with: $0.range) },
                [
                    isCurrent ? "Use the new value.\n" : "Use the old value.\n",
                    isCurrent ? "let count = 3\n" : "let count = 2\n", isCurrent ? "print(count)\n" : "",
                ])
            for unchanged in ["let name", "print(name)"] {
                let offset = storage.mutableString.range(of: unchanged).location
                XCTAssertNil(storage.attribute(.backgroundColor, at: offset, effectiveRange: nil))
                XCTAssertNil(storage.attribute(ReaderChangeMark.attribute, at: offset, effectiveRange: nil))
            }
            let number = storage.mutableString.range(of: isCurrent ? "3" : "2")
            let emphasized = try XCTUnwrap(
                storage.attribute(.backgroundColor, at: number.location, effectiveRange: nil) as? NSColor)
            XCTAssertGreaterThan(emphasized.alphaComponent, 0)
            XCTAssertNotNil(storage.attribute(.underlineStyle, at: number.location, effectiveRange: nil))
            XCTAssertEqual(
                view.sourceRange(for: number), ((isCurrent ? new : old) as NSString).range(of: isCurrent ? "3" : "2"))
        }
    }

    @MainActor
    func testCodeMarginSpansWrappedAndContiguousEdits() throws {
        let view = reader(width: 350)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let old = "# Intro\n\n```swift\nlet name = \"🦊\"\nlet count = 2\nprint(name)\n```"
        let new = old.replacingOccurrences(
            of: "let count = 2",
            with: "let count = 3\nlet result = count + 1 // Some very long wrapped text here\nprint(result)")
        let changes = try view.showComparedSnapshot(
            new, at: url, against: old, otherURL: url, isCurrent: true, raw: false)
        let host = try XCTUnwrap(view.textView as? MediaTextView)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: appearance)
            view.restoreScrollPosition(.zero)
            let span = try XCTUnwrap(view.verticalSpans(for: changes.map(\.range)).first ?? nil)
            let bars = host.changeMarkSegments(in: host.bounds)
            XCTAssertEqual(bars.count, 1)
            let frame = try XCTUnwrap(bars.first?.frame)
            XCTAssertEqual(frame.minY, span.lowerBound, accuracy: 1)
            XCTAssertEqual(frame.maxY, span.upperBound, accuracy: 1)
            let bounds = host.visibleRect
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
            window.effectiveAppearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: bounds, to: bitmap) }
            // Sample the right padding, away from glyphs. All three lines
            // should share one tint and the next line should remain clean.
            let panel = try XCTUnwrap(host.codePanels(in: bounds).first)
            XCTAssertEqual(panel.changedLines.count, 3)
            let x = Int((panel.frame.maxX - 6 - bounds.minX) * CGFloat(bitmap.pixelsWide) / bounds.width)
            func pixel(at y: CGFloat) throws -> NSColor {
                let row = Int((y - bounds.minY) * CGFloat(bitmap.pixelsHigh) / bounds.height)
                return try XCTUnwrap(bitmap.colorAt(x: x, y: row)?.usingColorSpace(.sRGB))
            }
            let clean = try pixel(at: span.upperBound + 8)
            for row in panel.changedLines {
                let tint = try pixel(at: row.frame.midY)
                XCTAssertGreaterThan(
                    tint.greenComponent - tint.redComponent, clean.greenComponent - clean.redComponent + 0.02)
            }
        }
    }

    @MainActor
    func testEndOfDocumentMarginTickMatchesTheConnectorExactlyOnce() throws {
        for raw in [false, true] {
            let view = reader()
            let edits = try view.showComparedSnapshot(
                "First\n", at: url, against: "First\n\nLast\n",
                otherURL: url, isCurrent: false, raw: raw)
            let host = try XCTUnwrap(view.textView as? MediaTextView)
            view.restoreScrollPosition(.zero)
            let anchor = try XCTUnwrap(view.verticalPosition(for: XCTUnwrap(edits.first).range))
            let ticks = host.changeMarkSegments(in: host.bounds)
            XCTAssertEqual(ticks.count, 1)
            XCTAssertEqual(try XCTUnwrap(ticks.first).frame.minY, anchor, accuracy: 0.1)
        }
    }

    @MainActor
    func testReplacementDetailHighlightsOnlyChangedTokens() throws {
        let old = "Keep the previous route available."
        let new = "Keep the updated route available."
        for raw in [false, true] {
            let left = reader()
            let right = reader()
            _ = try left.showComparedSnapshot(old, at: url, against: new, otherURL: url, isCurrent: false, raw: raw)
            _ = try right.showComparedSnapshot(new, at: url, against: old, otherURL: url, isCurrent: true, raw: raw)
            for (surface, word) in [(left, "previous"), (right, "updated")] {
                let storage = try XCTUnwrap(surface.textView.textStorage)
                let index = storage.mutableString.range(of: word).location
                let emphasized = try XCTUnwrap(
                    storage.attribute(.backgroundColor, at: index, effectiveRange: nil) as? NSColor)
                let unchanged = try XCTUnwrap(
                    storage.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor)
                XCTAssertGreaterThan(emphasized.alphaComponent, unchanged.alphaComponent)
                XCTAssertEqual(emphasized.alphaComponent, 0.30, accuracy: 0.01)
            }
        }
    }
}
