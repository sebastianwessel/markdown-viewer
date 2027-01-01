# Markdown Viewer

### Read, edit and maintain a Markdown knowledge base on your Mac

Preview a file in Finder, edit it in place or open a folder to check related instructions. Follow a question from the sentence that raised it to a reviewed change on GitHub. Reading, editing and folder checks work without an account.

**Free and open source** · Apple silicon · macOS 26 or later

[Download for Mac](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/MarkdownViewer-macOS-arm64.zip) · [Watch the Atlas tour](https://sebastianwessel.github.io/markdown-viewer/guide.html#atlas) · [Reader guide](docs/reader-guide.md) · [Website](https://sebastianwessel.github.io/markdown-viewer/)

**Unsigned — Apple has not verified this app.** macOS may block the first launch, even with Homebrew. Read the [installation warning](docs/reader-guide.md#install-markdown-viewer) and [Apple’s advice](https://support.apple.com/en-us/102445) before opening it.

[![Markdown Viewer shows the Atlas project map, linked pages and an outline](site/assets/reader.webp)](https://sebastianwessel.github.io/markdown-viewer/)

## Contents

[Install](#get-started) · [Features and video](#read-write-and-review) · [Updates and support](#updates-and-support) · [Build](#build-from-source) · [Development](#develop-and-verify) · [Release guide](docs/releasing.md) · [License](#license)

## Get started

This guide covers the code in this branch. Check [the latest release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) for features available in the download and Homebrew package.

[What’s new in 0.5.2](docs/releases/v0.5.2.md) · Control remote images and see when Explore has only part of the answer.

**Upgrading from before 0.5.0?** Private comments and topics now last until you quit. [Import earlier notes](docs/reader-guide.md#what-lasts-when-you-quit) when you need them. Save decisions in Markdown or send feedback to GitHub to keep a shared record.

Install with [Homebrew](docs/reader-guide.md#install-with-homebrew) from the [official project tap](https://github.com/sebastianwessel/homebrew-tap).

```sh
brew install --cask sebastianwessel/tap/markdown-viewer
```

You can also install the same build manually.

1. Open the [latest GitHub release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) and download `MarkdownViewer-macOS-arm64.zip` under **Assets**. You can [verify the ZIP](docs/reader-guide.md#download-from-github) before opening it.
2. Double-click the ZIP in Finder, drag **Markdown Viewer.app** into **Applications** and open it there.
3. Press **⌘O** to open a file or folder, or **⌘N** to start a document. [Choose your app language](docs/reader-guide.md#get-started-without-an-account) in macOS settings.

To make Markdown Viewer your default for `.md` files, select one in Finder, press **⌘I**, choose **Markdown Viewer** under **Open with**, then click **Change All…**. See [opening files](docs/reader-guide.md#open-a-file).

For Homebrew updates, follow the [upgrade instructions](docs/reader-guide.md#homebrew-installations).

## Read, write and review

### Read a page or browse a folder

Press **Space** in Finder for a Quick Look preview. In the app, follow links, search, jump to headings and zoom into diagrams. Open a folder to browse related pages in tabs. Close the last tab with **⌘W** to return to the start screen in the same window.

![Markdown Viewer showing the Atlas documentation and a Mermaid diagram](site/assets/diagram.webp)

[Explore reading](docs/reader-guide.md#reading-a-project-readme) · [Try the Markdown examples](Examples/Rendering/GitHub.md)

### Write without losing your place

Select a passage and choose **Edit** below the tabs. In **Live**, format a selection, tick a checklist item or edit a Mermaid diagram beside its preview. Switch to **Source** for the raw Markdown. **Compare** shows your draft beside the saved file before you press **⌘S**.

[Explore editing](docs/reader-guide.md#write-markdown) · [Write GitHub alerts](docs/reader-guide.md#write-github-alerts)

### Keep a knowledge base consistent

“Set the request timeout to 30.” Seconds or milliseconds? Open the [Atlas folder](Examples/Atlas/README.md) and choose **Review documents** in the sidebar. Compare the instruction with the linked definition, then accept, adjust or decline the suggested wording. Accepted changes open in drafts. Save and check the result against the other pages.

![A proposed correction beside the two Atlas passages that explain it](site/assets/folder-decision.webp)

[Check a folder](docs/reader-guide.md#check-a-folder) · [See what a save affects](docs/reader-guide.md#check-what-a-save-affects)

### Investigate a passage or a whole document

- **For one passage**, select the words and choose **Explore** beside them to ask for an explanation. With a folder open, choose **More (…) → Explore** to [inspect matching passages](docs/reader-guide.md#explore-a-passage) locally before asking.
- **For a whole page**, choose **Analyze Document** in Read. Switch between the file and its [Overview](docs/reader-guide.md#check-a-finding-and-act-on-it). Check citations, clarify a question in chat or turn a finding into a comment or draft.

**On This Mac** is the first choice for new chats when Apple Intelligence is ready. Markdown Viewer remembers your choice. You can also use [Codex, Claude Code and OpenCode Console](docs/reader-guide.md#manage-providers-and-sharing). External requests share text and may cost money.

[Explore Assistant](docs/reader-guide.md#ask-an-assistant) · [Choose a model](docs/reader-guide.md#choose-a-model) · [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html)

### Review changes with your team

Trace a paragraph through Git history, compare branches or [check two changes together](docs/reader-guide.md#check-two-changes-together). In **Comments**, choose **This session** for private questions or a PR number for team discussions. Preview a reply before posting it. When a decision changes several pages, [review the edits by topic](docs/reader-guide.md#review-saved-changes-by-topic) before you commit and push.

![A rendered Markdown comparison showing changes alongside the source](site/assets/mixed-dark.webp)

[Explore comparisons](docs/reader-guide.md#review-git-changes) · [Review a pull request](docs/reader-guide.md#review-a-specific-pull-request) · [Resolve competing edits](docs/reader-guide.md#resolve-a-conflict-in-a-pull-request)

### Try it with Atlas

[Follow the walkthrough](docs/reader-guide.md#try-atlas) in a writable copy of `Examples/Atlas`. Try correcting a missing unit, then decide what to do when two pages disagree. [Read the tour transcript](https://sebastianwessel.github.io/markdown-viewer/guide.html#tour-transcript) or [download the video](https://sebastianwessel.github.io/markdown-viewer/assets/rollout-review.mp4).

## Updates and support

Markdown Viewer checks for stable releases daily while in use. Choose **Markdown Viewer → Check for Updates…** for a manual check. Turn off automatic checks in **Settings… → Updates** (⌘,). See [how to upgrade](docs/reader-guide.md#check-for-updates) and [all release notes](https://github.com/sebastianwessel/markdown-viewer/releases).

In 0.5.2, use **More → Load Remote Images** to request linked HTTPS images. Quick Look stays offline. Version 0.5.1 can request images automatically, including in Finder. See [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) for what leaves your Mac and how to clear local history.

Use **Help → Report a Problem…** to review limited diagnostics and open a draft in GitHub Issues. You decide whether to submit it. Never include private data in a public report.

## Build from source

Building requires Git and Xcode with Swift 6.2 or newer. Check [Apple’s Xcode requirements](https://developer.apple.com/xcode/system-requirements/) for the macOS version your toolchain needs. The repository checks also use Node.js, Python 3 and Ruby. Swift Package Manager downloads the pinned MermaidKit release on the first build. CI and packaged builds use the committed lockfile. See [dependency updates](CONTRIBUTING.md#keep-dependencies-current).

```sh
git clone https://github.com/sebastianwessel/markdown-viewer.git
cd markdown-viewer
```

From the project folder, build and open a sample document.

```sh
./scripts/build-app.sh
open -a "$PWD/build/Markdown Viewer.app" "$PWD/Examples/Field-Notes.md"
```

The build script creates the app, its `md-viewer` helper and an architecture-specific ZIP in `build/`. It signs the app locally without an Apple Developer ID. It verifies the archive's embedded app signature. For example, an Apple Silicon build produces `build/MarkdownViewer-macOS-arm64.zip`.

## Develop and verify

```sh
node scripts/check-workflow.mjs
xcrun swift test --force-resolved-versions --enable-code-coverage
./scripts/build-app.sh
./scripts/prepare-release.sh
```

CI verifies one app, its CLI and the sandboxed Quick Look extension. The [release workflow](docs/releasing.md) defaults to **Unsigned** with a first-launch warning. **Signed** requires Developer ID signing, notarization and Gatekeeper checks. GitHub and Homebrew distribute the same ZIP.

From a logged-in macOS desktop session, you can also run `xcrun swift scripts/check-launch.swift` to launch a separate instance with a sample document and verify that it presents a window. Some system integrations require manual testing. See [verification evidence](specs/verification.md).

| Directory | Contents |
| --- | --- |
| `Sources/` | AppKit application, shared rendering, review helper and Finder preview |
| `Tests/` | Rendering and application tests |
| `Examples/` | Sample Markdown and media |
| `docs/` | User guide, distribution and release instructions |
| `Packaging/` | App and extension metadata, permissions, notices and Homebrew template |
| `site/` | Website, social previews and captioned film |
| `specs/` | Product requirements, design and verification |
| `scripts/` | Build and verification scripts |

See [CONTRIBUTING.md](CONTRIBUTING.md) for development and pull request guidance, [the release guide](docs/releasing.md) for publishing a version, [SECURITY.md](SECURITY.md) for reporting security issues and [AGENTS.md](AGENTS.md) for project-specific engineering instructions.

## License

Licensed under the [Apache License 2.0](LICENSE). Third-party notices used by the app are included in `Packaging/Licenses/`.
