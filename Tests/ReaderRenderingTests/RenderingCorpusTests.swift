import AppKit
import PDFKit
import XCTest

@testable import ReaderRendering

@MainActor
final class RenderingCorpusTests: XCTestCase {
    private let corpus = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Rendering")

    func testDiagramWarningsKeepOriginalSourceAndDescriptions() throws {
        for name in ["deployment", "styling", "unsupported"] {
            let code = try String(contentsOf: corpus.appendingPathComponent("Mermaid/\(name).mmd"), encoding: .utf8)
            let source = "```mermaid\n" + code + "```\n\nAnchor"
            let doc = try MarkdownDocument(source: source, directory: corpus)
            if name == "deployment" {
                let image = try XCTUnwrap(doc.themedMedia.first?.attachment.resolvedImage)
                XCTAssertTrue(image.accessibilityDescription?.contains("Production deployment") == true)
                XCTAssertTrue(doc.codeBlocks.isEmpty)
                continue
            }
            XCTAssertEqual(doc.themedMedia.count, name == "styling" ? 1 : 0)
            XCTAssertEqual(doc.codeBlocks.values.first?.contents, code)
            let diagnostic = doc.text.mutableString.range(of: "Mermaid")
            XCTAssertNotEqual(diagnostic.location, NSNotFound)
            XCTAssertNil(doc.sourceRange(for: diagnostic))
            let line = name == "styling" ? "classDef risk" : "Review requires two approvals"
            let original = (source as NSString).range(of: line)
            let rendered = try XCTUnwrap(doc.displayRange(forSourceRange: original))
            XCTAssertEqual(doc.text.mutableString.substring(with: rendered), line)
            XCTAssertEqual(doc.sourceRange(for: rendered), original)
        }
    }

    func testBlockedImageAltMapsToItsOwnLabel() throws {
        let source = "Deployment diagram ![Deployment diagram](SVG/external.svg)"
        let doc = try MarkdownDocument(source: source, directory: corpus)
        let original = (source as NSString).range(of: "Deployment diagram", options: .backwards)
        let rendered = try XCTUnwrap(doc.displayRange(forSourceRange: original))
        XCTAssertEqual(rendered, doc.text.mutableString.range(of: "Deployment diagram", options: .backwards))
        XCTAssertEqual(doc.sourceRange(for: rendered), original)
    }

    func testReadingAndPrintKeepTheSamePassage() throws {
        _ = NSApplication.shared
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: pdf) }
        let sentence = "Review the rollout plan."
        for (file, phrase) in [
            ("GitHub.md", sentence), ("Math.md", sentence), ("Showcase.md", sentence),
            ("../Field-Notes.md", "Pack water."), ("../../README.md", "Build from source"),
        ] {
            let url = corpus.appendingPathComponent(file).standardizedFileURL
            let source = try String(contentsOf: url, encoding: .utf8)
            let original = (source as NSString).range(of: phrase)
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                let reader = ReaderView()
                reader.frame.size = NSSize(width: 320, height: 480)
                reader.appearance = NSAppearance(named: name)
                reader.textSize = .extraLarge
                reader.allowsRemoteImages = false
                try reader.openDocument(at: url)
                reader.layoutSubtreeIfNeeded()
                let range = try XCTUnwrap(reader.displayRange(forSourceRange: original), file)
                let text = reader.textView
                text.setSelectedRange(range)
                XCTAssertEqual(reader.sourceRange(for: text.selectedRange()), original, file)
                let digest = PassageAnchor.fingerprint(text.string)
                let anchor = try XCTUnwrap(
                    PassageAnchor(text: text.string, selection: range, sourceRange: original, digest: digest))
                XCTAssertEqual(anchor.quote, phrase, file)
                XCTAssertEqual(anchor.resolve(in: text.string, digest: digest), range)
                XCTAssertTrue(reader.showAssistantHighlights([original], scroll: false))
                XCTAssertEqual(reader.focusedAssistantHighlight, range)
                let info = NSPrintInfo()
                info.paperSize = NSSize(width: 595, height: 842)
                info.jobDisposition = .save
                info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = pdf
                let job = try XCTUnwrap(reader.printOperation(printInfo: info))
                job.showsPrintPanel = false
                job.showsProgressPanel = false
                XCTAssertTrue(job.run())
                let output = try XCTUnwrap(PDFDocument(url: pdf))
                let contents = try XCTUnwrap(output.string)
                XCTAssertTrue(contents.contains(phrase), file)
                if file == "Showcase.md" { XCTAssertTrue(contents.contains("Keep the database snapshot")) }
                if file == "Math.md" {
                    XCTAssertTrue(contents.contains("The final paragraph"))
                    let sum = try XCTUnwrap(output.findString(#"\sum"#, withOptions: []).first?.pages.first?.string)
                    XCTAssertEqual(sum.components(separatedBy: "$$").count, 3)
                }
                XCTAssertEqual(text.selectedRange(), range)
                try FileManager.default.removeItem(at: pdf)
            }
        }
    }

    func testMathSelectionRetainsReadableSourceAcrossReflow() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        try reader.openDocument(at: corpus.appendingPathComponent("Math.md"))
        let source = try XCTUnwrap(reader.rawMarkdown) as NSString
        let text = reader.textView
        XCTAssertTrue(text.string.contains("from $5 to $12.50. We reserved $20"))
        XCTAssertTrue(text.string.contains("Show $HOME and $x_1$ as code."))
        XCTAssertTrue(text.string.contains(#"echo "$HOME" '$x_1$'"#))
        XCTAssertTrue(text.string.contains(#"\begin{pmatrix}1 & 2 \\ 3 & 4\end{pmatrix}"#))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // A headless runner may lack a pasteboard server. Still exercise the AppKit selection and source map.
        let supportsCopy = board.setString("probe", forType: .string)
        for sample in [
            #"For $n > 0$, report $r = \frac{e}{n}$ and the trigger $r \ge 0.02$."#,
            #"\frac{e}{n}"#, #"$`\sqrt{x_1^2+x_2^2}`$"#, #"$x_{i} * y_{j} * z$"#, #"$\{x \mid x > 0\}$"#,
            #"$r = \frac{e}{n}$"#, #"$\text{cost} = \$4$"#, #"\sum_{k=1}^{n} x_k = n \bar{x}"#,
            #"\begin{pmatrix}1 & 2 \\ 3 & 4\end{pmatrix}"#, #"$\frac{1}{$"#, "$delimiter", "The final paragraph",
        ] {
            let original = source.range(of: sample)
            let range = try XCTUnwrap(reader.displayRange(forSourceRange: original), sample)
            text.setSelectedRange(range)
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                reader.appearance = NSAppearance(named: name)
                reader.frame.size = NSSize(width: name == .aqua ? 800 : 320, height: 480)
                reader.textSize = name == .aqua ? .standard : .extraLarge
                reader.layoutSubtreeIfNeeded()
                XCTAssertEqual(reader.sourceRange(for: text.selectedRange()), original, sample)
                XCTAssertEqual(text.accessibilitySelectedTextRange(), range, sample)
                XCTAssertEqual(text.accessibilitySelectedText(), sample)
                if supportsCopy {
                    XCTAssertTrue(text.writeSelection(to: board, types: text.writablePasteboardTypes))
                    XCTAssertEqual(board.string(forType: .string), sample)
                }
            }
        }
    }

    func testMathDoesNotLeakIntoCodeOrOtherParagraphs() throws {
        let source = #"""
            Before $a*b*c$ after **strong** and `$HOME`.

            \$literal and $10 or $20 with *emphasis*.

            $$
            \left\{ x_1 * x_2 * x_3 \right\}
            $$

            ```text
            $a*b*c$ and \$5
            ```

            $unclosed

            **End** $
            """#
        let doc = try MarkdownDocument(source: source, directory: corpus)
        XCTAssertTrue(doc.text.string.contains("Before $a*b*c$ after strong and $HOME."))
        XCTAssertTrue(doc.text.string.contains("$literal and $10 or $20 with emphasis."))
        XCTAssertTrue(doc.text.string.contains(#"\left\{ x_1 * x_2 * x_3 \right\}"#))
        XCTAssertTrue(doc.text.string.contains(#"$a*b*c$ and \$5"#))
        XCTAssertTrue(doc.text.string.contains("End $"))
    }

    func testMathBoundariesDoNotHideFollowingLinksOrChangeOtherParagraphs() throws {
        for input in [
            #"$5 and $a*b*c$"#, #"\$literal and $a*b*c$"#,
            "A $a*b*c$.\n\n$$\n# Heading\n$$",
            "A $a*b*c$.\n\n$$\nx\n    \ny\n$$",
            "| Label | Value |\n| --- | --- |\n| a | q\\|x $a*b*c$ |",
            "🐾 $a*b*c$ near 👋", "---\ntitle: Intro\n---\r\n\r\n$a*b*c$",
        ] {
            let doc = try MarkdownDocument(source: input, directory: corpus)
            let original = (input as NSString).range(of: "$a*b*c$")
            let mapped = try XCTUnwrap(doc.displayRange(forSourceRange: original), input)
            XCTAssertEqual(doc.text.mutableString.substring(with: mapped), "$a*b*c$", input)
        }
        let link = try MarkdownDocument(source: "$HOME **or** [link](doc.md)/$USER", directory: corpus)
        XCTAssertTrue(link.text.string.contains("$HOME or link/$USER"))
        XCTAssertNotNil(
            link.text.attribute(.link, at: link.text.mutableString.range(of: "link").location, effectiveRange: nil))
    }
}
