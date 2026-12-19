# Markdown Viewer

**A native macOS home for Markdown documentation and visual Git review.**

Follow a README into a project, compare a proposed change with the original, and leave a comment on the exact sentence. Come back after the edits and check what changed.

[User guide](docs/reader-guide.md) · [Documentation website](https://sebastianwessel.github.io/markdown-viewer/) · [Releases](https://github.com/sebastianwessel/markdown-viewer/releases) · [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) · [Report an issue](https://github.com/sebastianwessel/markdown-viewer/issues/new/choose)

[![Markdown Viewer comparing source and rendered revisions in dark appearance](site/assets/mixed-dark.webp)](https://sebastianwessel.github.io/markdown-viewer/)

## Designed for reading and review

- **Browse documentation naturally.** Open a file or folder, star frequently used pages, and revisit them in Favorites or Recents. Follow relative links, jump through the outline and search the active page with ⌘F.
- **See changes in context.** Compare a working copy with its last commit, or compare the checked-out branch with a local or fetched remote-tracking branch. Side-by-side views connect related additions, removals and replacements; an inline view is also available.
- **Choose how to read.** Switch either side of a comparison between raw Markdown and the rendered page. Choose Auto, Light or Dark from the toolbar and adjust the text size in View.
- **Read developer documentation.** Bash, dotenv and other code blocks have syntax colors and copy controls. Task lists, tables, GitHub alerts, footnotes and YAML front matter are supported.
- **Inspect visuals.** Zoom and pan images and supported Mermaid diagrams inline, in a separate window or full screen. Diagrams render locally.
- **Comment where you read.** Select text on either side of a [Git comparison](docs/reader-guide.md#review-git-changes) or use the comment button between the pages. Notes remember the version and passage you meant. Click a margin bubble to edit or resolve a comment. For a longer review, [choose a commenting mode](docs/reader-guide.md#highlight-and-comment) and start typing each time you select a passage.
- **Prepare a review.** Mark questions, changes and passages to preserve. Link requests across files and preview selected feedback before copying Markdown, exporting it, returning it to a [local agent](docs/agent-review.md) or creating a [pending GitHub review](docs/reader-guide.md#create-a-pending-github-review).
- **Check the result.** Compare working files with local snapshots from a review, resolve requests and flag unexpected edits for follow-up. This also works outside Git.
- **Use macOS features.** Open documents in your preferred editor, share the original, print or save a PDF, and preview Markdown in Finder using Quick Look.

Unsupported Mermaid diagrams display their source. Some styling and interactive directives are limited. You can annotate a read-only comparison without changing either revision. Branch comparison uses the common ancestor and the checked-out commit. Fetch updated branches in your Git client first. See the [user guide](docs/reader-guide.md) for details and shortcuts.

## Preview on main

The [source build](https://sebastianwessel.github.io/markdown-viewer/guide.html#preview) adds an offline change summary, direct pull request lookup and searchable GitHub inline comments. The outline follows scrolling, ⌘E searches selected text and the window remembers checked highlights when you return to an unchanged comparison. These additions follow the [0.3.0 release](https://github.com/sebastianwessel/markdown-viewer/releases/tag/v0.3.0).

**[Ask Assistant](docs/reader-guide.md#ask-an-assistant)** opens a **Chat** tab next to **Outline** in the right sidebar. In compact windows, it opens a separate panel. Ask Claude Code or Codex about a selection, a Git diff or the whole file. Click a numbered citation to check the matching passage in the reader.

The app detects supported command-line installations and remembers your provider choice. Preview what you’ll share before sending. The lock menu in Chat sets [sharing permission](https://sebastianwessel.github.io/markdown-viewer/privacy.html#assistant) across all documents for each provider. Chat keeps saved comments and highlight details private.

## Get started

Markdown Viewer requires **macOS 14 or later**. Download the archive for your Mac from [Releases](https://github.com/sebastianwessel/markdown-viewer/releases), extract it and copy **Markdown Viewer.app** to Applications. Open the app and choose a Markdown file, or choose **File → Open Folder…** to browse a documentation folder.

The current GitHub archive and locally built app use ad-hoc signatures. They lack Apple notarization and macOS may block them. Build from source if needed. For managed deployment, use a Developer ID signed and notarized build.

To try the sample document after building locally:

```sh
open -a "$PWD/build/Markdown Viewer.app" "$PWD/Examples/Field-Notes.md"
```

To try a review, open **Reading** in the toolbar and choose **Request Changes**. Drag across a sentence, type the change you want and press **⌘Return**. Choose **Review → Prepare Review…** to preview your feedback and **Copy Markdown** to copy it. After editing the file, use **Review → Check Changes…** to [compare the result](docs/reader-guide.md#check-changes-after-a-review). Notes and full review snapshots stay in Application Support on your Mac.

## Updates and support

The GitHub build checks for stable GitHub releases daily while in use. Choose **Markdown Viewer → Check for Updates…** for a manual check, or turn off automatic checks in that menu. Updates use a verified download and a Finder installation step. See [the upgrade instructions](docs/reader-guide.md#check-for-updates).

The reader and Finder preview can load remote HTTPS images automatically. See [Privacy](site/privacy.html) for what leaves your Mac and how to clear local history.

Use **Help → Report a Problem…** to review limited diagnostics and open a draft in GitHub Issues. You decide whether to submit it. Never include private data in a public report.

## Build from source

Building requires Git and Xcode with Swift 6.2 or newer. Check [Apple’s Xcode requirements](https://developer.apple.com/xcode/system-requirements/) for the macOS version your toolchain needs. The repository checks also use Node.js, Python 3 and Ruby. Swift Package Manager downloads the pinned MermaidKit release on the first build. CI and packaged builds use the committed lockfile. See [dependency updates](CONTRIBUTING.md#keep-dependencies-current).

```sh
git clone https://github.com/sebastianwessel/markdown-viewer.git
cd markdown-viewer
./scripts/build-app.sh
```

The build script creates an ad-hoc-signed app with the `md-viewer` helper and an architecture-specific ZIP in `build/`. It verifies the archive's embedded app signature. For example, an Apple Silicon build produces `build/MarkdownViewer-macOS-arm64.zip`.

## Develop and verify

```sh
node scripts/check-workflow.mjs
xcrun swift test --force-resolved-versions
./scripts/build-app.sh
```

CI also builds a separate [offline Mac App Store rehearsal](docs/app-store.md) and checks the signed permissions of the app and Finder extension. This build is for testing only.

From a logged-in macOS desktop session, you can also run `xcrun swift scripts/check-launch.swift` to launch a separate instance with a sample document and verify that it presents a window. Some system integrations require manual testing; see [verification evidence](specs/verification.md).

| Directory | Contents |
| --- | --- |
| `Sources/` | AppKit application, shared rendering, review helper and Finder preview |
| `Tests/` | Rendering and application tests |
| `Examples/` | Sample Markdown and media |
| `docs/` | End-user documentation |
| `specs/` | Product requirements, design and verification |
| `scripts/` | Build and verification scripts |

See [CONTRIBUTING.md](CONTRIBUTING.md) for development and pull request guidance, [SECURITY.md](SECURITY.md) for reporting security issues, and [AGENTS.md](AGENTS.md) for project-specific engineering instructions.

## License

Licensed under the [Apache License 2.0](LICENSE). Third-party notices used by the app are included in `Packaging/Licenses/`.
