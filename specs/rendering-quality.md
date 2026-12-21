# Rendering quality and GitHub compatibility

Treat this as a high-priority release check alongside the [interaction review](native-review.md) and [existing work](worklist.md). Run it before changing the parser, renderer, source mapping, media policy, typography or Quick Look packaging. The [verification record](verification.md) distinguishes evidence from manual checks.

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

From the repository root, use the locked dependency versions.

```sh
xcrun swift test --force-resolved-versions --filter 'RenderingCorpusTests|RenderingSurfaceTests|GitHubMarkdownTests|ReaderHTMLTests|SVGRenderingTests|WritingWindowTests|MarkdownInsertTests|MermaidGeometryTests|FlowchartLayoutTests'
```

- **Read and print.** Use 320 pt width and 24 pt body text in Aqua and Dark Aqua. Check selection, note anchors and assistant highlights, then save an A4 PDF. Check searchable text, the light picture variant, blocked image labels and the source of invalid diagrams. Inspect page breaks and clipping visually too.
- **Edit.** Add a bold word and emoji before the shared sentence. Switch between Live and Source at 560 pt total window width. Check draft coordinates and that disk contents are unchanged. In a disposable copy, toggle a nested task in Live and Source with ⌘Return. Undo, redo, save and reopen. A fenced example must remain literal.
- **Compare.** At 640 pt total width, prepend a different phrase and emoji to the older revision. Capture the same sentence independently on both sides. Resolve each annotation to its original revision. Check the citation after media as well as the first one.
- **Quick Look.** The automated run mounts the preview controller in a 320 pt AppKit window. For release sign-off repeat through Finder with Space on a clean Mac. Check the selected extension, granted sibling access, disclosure contents, offline behavior and keyboard navigation. The controller test sets the reading size directly.
- **Accessibility.** Try VoiceOver on task state, alert type, description, missing-image text, code and diagnostic. Check increased contrast, zoom and keyboard traversal. A string on an image does not establish spoken output, flow order or equation semantics.

## Decisions and open limits

- Keep the current native renderer. The [Mermaid benchmark](mermaid-baseline.md) records the pre-change baseline, remaining crossings, ignored syntax, label checks, and browser references. The parser can miss unsupported syntax outside the probes. Structural failures show the original code. Styling and interaction warnings retain source alongside the image. Some library diagnostics remain in English.
- Keep recognized math as selectable TeX. The [math evaluation](math-evaluation.md) records native and browser trials, licensing and release requirements. The recognizer handles paired inline delimiters in prose and display pairs within a Markdown block. Links, HTML, code, ambiguous delimiters and cross-block input are outside that guarantee. There is no general TeX parser or equation navigation.
- Preserve SVG color and transparency. A document can supply two local variants. When a transparent drawing has poor contrast, first test an optional light or dark backing in the media inspector only. Do not recolor the file or change its print output. A separate canvas control is deferred pending contrast testing. The static subset rejects some otherwise valid SVGs, including styles with CSS comments or escapes. Automated checks reject references in the parser before handing the artwork to AppKit. They do not measure system network traffic.
- The examples cover selected GFM and GitHub features. They do not establish exhaustive conformance, pixel parity with github.com, or layout quality for every font, language and window width.
