# Markdown Viewer

**A free, open-source Markdown reader for Mac, licensed under [Apache 2.0](LICENSE).**

Browse project docs, compare Git revisions side by side and leave a comment on the exact sentence. In [version 1.0](#whats-in-version-10), ask about a change on your Mac and follow the answer’s citations back to the page.

[Download for Apple silicon](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/MarkdownViewer-macOS-arm64.zip) · [Latest release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) · [User guide](docs/reader-guide.md) · [Website](https://sebastianwessel.github.io/markdown-viewer/) · [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) · [Report an issue](https://github.com/sebastianwessel/markdown-viewer/issues/new/choose)

[![Markdown Viewer comparing source and rendered revisions in dark appearance](site/assets/mixed-dark.webp)](https://sebastianwessel.github.io/markdown-viewer/)

## Get started

On an Apple silicon Mac running **macOS 14 or later**, download the ZIP from the [latest GitHub release](https://github.com/sebastianwessel/markdown-viewer/releases/latest), unzip it and drag **Markdown Viewer.app** into Applications. Open a file or choose **File → Open Folder…** to explore a project.

The GitHub archive is ad-hoc signed and lacks Apple notarization. If macOS blocks it, [build from source](#build-from-source) or ask your administrator for a signed, notarized build. You can [verify the ZIP](docs/reader-guide.md#download-from-github) before opening it.

**Prefer Homebrew?** [Install and upgrade from the project tap](docs/reader-guide.md#install-with-homebrew) once the cask reaches the default branch. The tap uses the same GitHub archive.

## Designed for reading and review

Start without picking a file. The app reopens your last accessible workspace. Browse files, branches and pull requests on the left. Keep **Notes** open on the right as you move between documents. Switch between **Read** and **Compare** with ⇧⌘D. Press ⇧⌘P to compare a GitHub pull request without switching branches. You can paste its link or type `pull/42`.

- **Browse documentation naturally.** Start with a folder, a Markdown file or a pull request. Use the folder menu to move up a directory and the file filter to revisit Favorites or Recents. Follow relative links, jump through the outline and search the active page with ⌘F.
- **See changes in context.** Compare a working copy with its last commit, or choose any two local or fetched remote branches. Follow the bands between related edits side by side or switch to an inline view.
- **Choose how to read.** Switch either side of a comparison between raw Markdown and the rendered page. Choose Auto, Light or Dark under **More (…) → Appearance** and adjust the text size in **View**.
- **Read developer documentation.** Bash, dotenv and other code blocks have syntax colors and copy controls. Task lists, tables, GitHub alerts, footnotes and YAML front matter are supported.
- **Inspect visuals.** Zoom and pan images and supported Mermaid diagrams inline, in a separate window or full screen. Diagrams render locally.
- **Comment where you read.** Select text on either side of a [Git comparison](docs/reader-guide.md#review-git-changes) or use the comment button between the pages. Notes remember the version and passage you meant. Click a margin bubble to edit or resolve a comment. For a longer review, [choose a commenting mode](docs/reader-guide.md#highlight-and-comment) and start typing each time you select a passage.
- **Prepare a review.** Mark questions, changes and passages to preserve. Link requests across files and preview selected feedback before copying Markdown, exporting it, returning it to a [local agent](docs/agent-review.md) or creating a [pending GitHub review](docs/reader-guide.md#create-a-pending-github-review).
- **Check the result.** Compare working files with local snapshots from a review, resolve requests and flag unexpected edits for follow-up. This also works outside Git.
- **Use macOS features.** Open documents in your preferred editor, share the original, print or save a PDF, and preview Markdown in Finder using Quick Look.

Unsupported Mermaid diagrams display their source. Some styling and interactive directives are limited. You can annotate a read-only comparison without changing either revision. Branch comparison uses the common ancestor and the selected source commit. Fetch updated branches in your Git client first. See the [user guide](docs/reader-guide.md) for details and shortcuts.

## What’s in version 1.0

In the [49-second film](site/assets/rollout-review.mp4), a rollback threshold changes from 2% to 5%. See how to ask Apple Intelligence about the new rule and check it against the previous version in Git.

Check the tag on the [latest release](https://github.com/sebastianwessel/markdown-viewer/releases/latest). If it still reads **v0.3.0**, the features below are available only in the [1.0 source build](#build-from-source).

- **[Review changes offline](docs/reader-guide.md#review-the-important-changes-first).** Spot a changed timeout or rollback rule. Ask for a structured summary of one file, or use Apple Intelligence to scan changed Markdown files across a branch. Follow the evidence and check off highlights privately.
- **[Follow a pull request](docs/reader-guide.md#review-a-specific-pull-request).** Look up a GitHub pull request by URL or number and search its inline comments. Jump to the matching Markdown line or open the discussion on GitHub.
- **Find your place.** The outline follows scrolling. Press **⌘E** to search for selected text, then **⌘G** to jump to the next match.
- **[Ask Assistant](docs/reader-guide.md#ask-an-assistant).** Ask about a selection, page or Git diff without copying text into another app. Click a citation to check the highlighted words. On eligible Macs running macOS 26 or later, **On This Mac** uses Apple’s on-device model without a separate account.
- **[Start with Siri](docs/reader-guide.md#siri-and-writing-tools).** Save a shortcut to draft a summary, prepare a question or show the outline. Use Writing Tools where available to polish a comment before you save it.

![Codex answering questions beside the rollout plan, with numbered citations and matching highlights](site/assets/assistant.webp)

Chat starts with **On This Mac** when available and remembers any provider you choose. Prefer Claude Code or Codex? The GitHub build detects supported installations. Preview the prompt and choose what to share before sending. External providers use your own account and may charge for usage.

## Try a review

Choose **Review → Auto-open Comments → Request Changes**. Drag across a sentence, type the change you want and press **⌘Return**. Choose **Review → Prepare Review…** to preview your feedback and **Copy Markdown** to copy it. After editing the file, use **Review → Check Changes…** to [compare the result](docs/reader-guide.md#check-changes-after-a-review). Notes and full review snapshots stay in Application Support on your Mac.

## Updates and support

The GitHub build checks for stable releases daily while in use. Choose **Markdown Viewer → Check for Updates…** for a manual check, or turn off automatic checks in that menu. See [how to upgrade](docs/reader-guide.md#check-for-updates) and [all release notes](https://github.com/sebastianwessel/markdown-viewer/releases).

The reader and Finder preview can load remote HTTPS images automatically. See [Privacy](site/privacy.html) for what leaves your Mac and how to clear local history.

Use **Help → Report a Problem…** to review limited diagnostics and open a draft in GitHub Issues. You decide whether to submit it. Never include private data in a public report.

## Build from source

Building requires Git and Xcode with Swift 6.2 or newer. Check [Apple’s Xcode requirements](https://developer.apple.com/xcode/system-requirements/) for the macOS version your toolchain needs. The repository checks also use Node.js, Python 3 and Ruby. Swift Package Manager downloads the pinned MermaidKit release on the first build. CI and packaged builds use the committed lockfile. See [dependency updates](CONTRIBUTING.md#keep-dependencies-current).

```sh
git clone https://github.com/sebastianwessel/markdown-viewer.git
cd markdown-viewer
```

If you're previewing a pull request, switch to its branch before building. For the [1.0 preview](https://github.com/sebastianwessel/markdown-viewer/pull/5), run `git fetch origin pull/5/head` followed by `git switch --detach FETCH_HEAD` while that pull request is open. From the project folder, build and open a sample document.

```sh
./scripts/build-app.sh
open -a "$PWD/build/Markdown Viewer.app" "$PWD/Examples/Field-Notes.md"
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

See [CONTRIBUTING.md](CONTRIBUTING.md) for development and pull request guidance, [the release guide](docs/releasing.md) for publishing a version, [SECURITY.md](SECURITY.md) for reporting security issues and [AGENTS.md](AGENTS.md) for project-specific engineering instructions.

## License

Licensed under the [Apache License 2.0](LICENSE). Third-party notices used by the app are included in `Packaging/Licenses/`.
