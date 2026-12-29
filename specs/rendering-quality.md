# Rendering quality and GitHub compatibility

Use this corpus to compare changes affecting parsing, rendering, source mapping, media, typography or Quick Look packaging. Select the affected surfaces and check their [interactions](native-review.md) against the previous behavior. The [verification record](verification.md) distinguishes evidence from manual checks.

## Read, Live and Source

Use the [GFM specification](https://github.github.com/gfm/) for syntax and [GitHub’s writing guide](https://docs.github.com/en/get-started/writing-on-github/getting-started-with-writing-and-formatting-on-github/basic-writing-and-formatting-syntax) for additions such as alerts and footnotes. The matrix describes the app’s implementation. For observed results and outstanding checks see [verification](verification.md).

Live and Source edit the **same Markdown string**. Live can hide punctuation and reveal it for editing. Source keeps the delimiters visible in a monospaced face. Both use the same commands and undo history. Drafts above 262,144 UTF-16 code units switch to plain Source to avoid parsing on each keystroke.

| Feature | Read | Live | Source and authoring |
|---|---|---|---|
| Headings, paragraphs, emphasis, strike and inline code | Styled text and navigable headings | Heading sizes and inline styles | Heading levels, bold, italic, strike and code commands. Check the draft outline. |
| Ordered, unordered and task lists | Nested markers and task state | Editable prefixes and task markers | List commands and ⌘Return to toggle the task on the current line |
| Quotes and thematic breaks | Quote rails and separators | Rail for quotes and a line for a standalone break | Quote and divider commands. A divider inserts `***` between blank lines. |
| GitHub alerts | Localized label, symbol and colored rail for Note, Tip, Important, Warning and Caution | Same five labels on recognized top-level quotes. Focus the heading to edit the marker. | Create or change a kind, convert to a quote or remove quote markup. Fenced examples stay literal. |
| Links and automatic links | Follow a target or heading | Hover to inspect a target, click to edit | Insert or edit a link. Check escaped punctuation and relative paths. |
| Tables | Formatted rows and cells | Aligned top-level cells where space permits, editable pipes otherwise | Table sheet, cell navigation and literal alignment row |
| Fenced and indented code | Code blocks with highlighting for recognized hints such as TypeScript and TSX | Editable code with the same highlighter | Code block command. Unknown hints retain the original text. |
| Footnotes | Numbered references, definitions and return links | Raised resolved references with definition tooltips | Insert a fresh numeric reference and its definition together. Edit either in place. |
| Inline HTML | Supported text styles including keyboard, insertion, superscript and subscript | Matching simple pairs styled in place | Commands for `kbd`, `ins`, `sup` and `sub`. Keep arbitrary HTML inert. |
| Details and summary | Expand or collapse the disclosure | Inserted structure shows a styled summary and an editable body | Wrap selected Markdown with Collapsible Section and replace the selected summary |
| Images, pictures and SVG | Local media, allowed remote images and fallback labels under the media policy | Edit the image description and inspect the target | Insert an image. Check the actual artwork and light or dark picture choice in Read. |
| Mermaid | Supported diagrams, diagnostics and source fallback | Editable fenced source | Insert a diagram or edit the fence. Check layout in Read. |
| Math | Selectable TeX for recognized expressions | Edit the expression as text | Inline Math command. Check display delimiters and literal prices against the math fixture. |
| Front matter, comments and emoji | Recognized properties, hidden comments and supported emoji aliases | Preserve editable metadata, comments and alias spelling | Edit the original syntax directly |

Use `MarkdownDocument`, `GitHubMarkdown` and `ReaderHTML` to trace reading behavior. `MarkdownWritingStyle` and `MarkdownWritingBlocks` own editor presentation. `MarkdownWritingInput` and its extensions own text changes. GitHub-hosted features such as issue lookups and specialized [map and 3D rendering](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/creating-diagrams) are outside this comparison.

## Corpus

The following files are local. Keep each document beside its assets. The three Markdown fixtures share “Review the rollout plan.” so the same selection can travel through the reader, an unsaved draft, both sides of a comparison and Quick Look.

| Input | What to check |
|---|---|
| `README.md` and `Examples/Field-Notes.md` | Actual project documentation, links, screenshots, repeated heading names, SVG profile, branching routes, table, list and Swift example. Locate “Build from source” and “Pack water.” after earlier media. |
| `Examples/Rendering/GitHub.md` | Release checklist based on [GFM table escapes](https://github.github.com/gfm/#example-200) and [nested tasks](https://github.github.com/gfm/#example-280). Includes all five [GitHub alerts](https://docs.github.com/en/get-started/writing-on-github/getting-started-with-writing-and-formatting-on-github/basic-writing-and-formatting-syntax), repeated footnote references, HTML disclosures, a local picture and a fenced counterexample. |
| `Examples/Rendering/Showcase.md` | Production handoff with an authored diagram description, static and rejected images, unsupported diagram source, a formula and nested recovery checks. “Keep the database snapshot” must survive export. |
| `Examples/Rendering/Math.md` | Canary rates and prices using [GitHub’s math delimiters](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/writing-mathematical-expressions). Check the braces, asterisks, escaped dollars, code, matrix, incomplete fraction, unmatched dollar and final paragraph. |
| `Examples/Rendering/Mermaid/*.mmd` | Six independent [diagram](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/creating-diagrams) inputs for deployment, long labels, dense routing, review, styles and invalid statements. Paste a single file into Insert → Mermaid Diagram or a Mermaid fence. |
| `Examples/Rendering/SVG/*.svg` | Transparent and cream backgrounds, local gradient, separate day and night artwork and a reference outside the document folder. Keep the last example blocked. |

## Repeat the checks

The dimensions and text sizes below reproduce earlier tests. Check that the same content remains readable, selectable and correctly mapped at nearby sizes, especially when wrapping changes.

From the repository root, use the locked dependency versions.

```sh
xcrun swift test --force-resolved-versions --filter 'RenderingCorpusTests|RenderingSurfaceTests|GitHubMarkdownTests|ReaderHTMLTests|SVGRenderingTests|WritingWindowTests|WritingExtensionTests|WritingNoteTrackerTests|MarkdownInsertTests|MarkdownWriting.*Tests|MarkdownLiveTests|RawCodeHighlightTests|MermaidGeometryTests|FlowchartLayoutTests'
```

- **Read and print.** Use 320 pt width and 24 pt body text in Aqua and Dark Aqua. Check selection, note anchors and assistant highlights, then save an A4 PDF. Check searchable text, the light picture variant, blocked image labels and the source of invalid diagrams. Inspect page breaks and clipping visually too.
- **Edit.** Add a bold word and emoji before the shared sentence. Switch between Live and Source at 560 pt total window width. Check draft coordinates and that disk contents are unchanged. In a disposable copy, toggle a nested task in Live and Source with ⌘Return. Undo, redo, save and reopen. A fenced example must remain literal.
- **Author GitHub Markdown.** Convert a paragraph to a warning, then change it to a tip and restore plain text. Add a footnote after an emoji, wrap a selection with Collapsible Section and insert a divider. Check each single-step undo, slash command replacement and preservation of CRLF endings. Reopen in Read to verify the footnote jump and disclosure boundary. Check that the same commands cannot rewrite literal examples in code or front matter.
- **Compare.** At 640 pt total width, prepend a different phrase and emoji to the older revision. Capture the same sentence independently on both sides. Resolve each annotation to its original revision. Check the citation after media as well as the first one.
- **Quick Look.** The automated run mounts the preview controller in a 320 pt AppKit window. To verify Finder integration, repeat with Space on a clean Mac. Check the selected extension, granted sibling access, disclosure contents, offline behavior and keyboard navigation. The controller test sets the reading size directly.
- **Accessibility.** Try VoiceOver on task state, alert type, description, missing-image text, code and diagnostic. Check increased contrast, zoom and keyboard traversal. A string on an image does not establish spoken output, flow order or equation semantics.

## Decisions and open limits

- Keep the current native renderer. The [Mermaid benchmark](mermaid-baseline.md) records the pre-change baseline, remaining crossings, ignored syntax, label checks, and browser references. The parser can miss unsupported syntax outside the probes. Structural failures show the original code. Styling and interaction warnings retain source alongside the image. Some library diagnostics remain in English.
- Keep recognized math as selectable TeX. The [math evaluation](math-evaluation.md) records native and browser trials, licensing and release requirements. The recognizer handles paired inline delimiters in prose and display pairs within a Markdown block. Links, HTML, code, ambiguous delimiters and cross-block input are outside that guarantee. There is no general TeX parser or equation navigation.
- Preserve SVG color and transparency. A document can supply two local variants. When a transparent drawing has poor contrast, first test an optional light or dark backing in the media inspector only. Do not recolor the file or change its print output. A separate canvas control is deferred pending contrast testing. The static subset rejects some otherwise valid SVGs, including styles with CSS comments or escapes. Automated checks reject references in the parser before handing the artwork to AppKit. They do not measure system network traffic.
- The examples cover selected GFM and GitHub features. They do not establish exhaustive conformance, pixel parity with github.com, or layout quality for every font, language and window width.
