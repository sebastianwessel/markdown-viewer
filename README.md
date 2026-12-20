# Markdown Viewer

Read, write and review Markdown on your Mac. Open a folder, follow the outline and see what changed between two Git revisions. Leave a question on the exact sentence and check the answer against the document.

Free and open source under [Apache 2.0](LICENSE).

[Download for Apple silicon](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/MarkdownViewer-macOS-arm64.zip) · [Latest release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) · [User guide](docs/reader-guide.md) · [Website](https://sebastianwessel.github.io/markdown-viewer/) · [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) · [Report an issue](https://github.com/sebastianwessel/markdown-viewer/issues/new/choose)

[![Markdown Viewer comparing source and rendered revisions in dark appearance](site/assets/mixed-dark.webp)](https://sebastianwessel.github.io/markdown-viewer/)

## Get started

The download requires **Apple silicon and macOS 14 or later**.

1. Open the [latest GitHub release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) and download `MarkdownViewer-macOS-arm64.zip` under **Assets**. You can [verify the ZIP](docs/reader-guide.md#download-from-github) before opening it.
2. Double-click the ZIP in Finder, drag **Markdown Viewer.app** into **Applications** and open it there.
3. Press **⌘O** to open a file or folder from Finder Favorites, or **⌘N** to start a new document.

The GitHub archive is ad-hoc signed and lacks Apple notarization. If macOS blocks it, [build from source](#build-from-source) or ask your administrator for a notarized build. Already using Homebrew? See [installation and upgrades](docs/reader-guide.md#install-with-homebrew).

## Is it safe to roll out?

A pull request proposes raising the Atlas rollback threshold from **2%** to **5%**. At a steady 3% for five minutes, the team would keep deploying instead of rolling back. [Watch the walkthrough](site/assets/rollout-review.mp4) or [follow the steps](docs/reader-guide.md#review-an-atlas-rollout).

1. **Read the plan.** Open [Examples/Atlas.md](Examples/Atlas.md) and choose **Rollback** in Outline. The rule applies for five minutes. Copy the environment settings from the code block and check the open tasks under **Verification**.
2. **Compare the wording.** In your own GitHub checkout, press **⇧⌘P** in Read and choose a pull request. Open **Summary**, choose **Show** and compare **Previous** with **Current**. Checkmarks track your progress privately.
3. **Ask for clarification.** Select the changed threshold, choose **Comment** and mark it as a **Question**. Use **Review → Prepare Review…** to check the recipients and wording before creating a [pending review](docs/reader-guide.md#create-a-pending-github-review). Submit it on GitHub.
4. **Write a follow-up.** The team agrees to keep the 2% limit. Control-click the project’s `docs` folder, choose **New Document** and draft `Rollback.md`. [Propose the saved file on GitHub](docs/reader-guide.md#propose-a-new-file-on-github) or commit it with your Git client.

## Read, write and review

- **[Read a project](docs/reader-guide.md#reading-a-project-readme).** Follow links, jump to a heading and search with ⌘F. Try the [GitHub checklist](Examples/Rendering/GitHub.md) for nested tasks, tables, alerts, footnotes and collapsible sections. Zoom into images and Mermaid diagrams or open them separately. Press Space in Finder for Quick Look.
- **[Write Markdown](docs/reader-guide.md#write-markdown).** Choose **Edit** (⇧⌘E). In **Live**, type `**`, write in bold and press **Tab** to continue in plain text. Toggle a task with **⌘Return**, inspect **Source** or open **Preview** (⇧⌘P) beside the draft.
- **[Compare revisions](docs/reader-guide.md#review-git-changes).** Review local changes, two branches or a pull request. Use side-by-side or inline comparison, switch either pane to raw Markdown and follow a change back to its source. Fetch new commits in your Git client first.
- **[Keep notes](docs/reader-guide.md#highlight-and-comment).** Save a private highlight, ask a question or request a change. Copy selected feedback as Markdown, export it or return it to a [local agent](docs/agent-review.md). [Check the result](docs/reader-guide.md#check-changes-after-a-review) against a saved snapshot, even outside Git.
- **[Ask about a passage](docs/reader-guide.md#ask-an-assistant).** Follow numbered citations back to the page. On supported Macs running macOS 26 or later, **On This Mac** uses Apple’s local model. Claude Code and Codex use your own accounts and may charge for usage. Review sharing choices in **Settings** (⌘,).

![Codex answering questions beside the rollout plan, with numbered citations and matching highlights](site/assets/assistant.webp)

## Updates and support

The GitHub build checks for stable releases daily while in use. Choose **Markdown Viewer → Check for Updates…** for a manual check. Use **Settings…** (⌘,) to turn off automatic checks. See [how to upgrade](docs/reader-guide.md#check-for-updates) and [all release notes](https://github.com/sebastianwessel/markdown-viewer/releases).

The reader and Finder preview can load remote HTTPS images automatically. See [Privacy](site/privacy.html) for what leaves your Mac and how to clear local history.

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

The build script creates an ad-hoc-signed app with the `md-viewer` helper and an architecture-specific ZIP in `build/`. It verifies the archive's embedded app signature. For example, an Apple Silicon build produces `build/MarkdownViewer-macOS-arm64.zip`.

## Develop and verify

```sh
node scripts/check-workflow.mjs
xcrun swift test --force-resolved-versions
./scripts/build-app.sh
```

CI also verifies the [sandboxed build configuration](docs/app-store.md) and the signed permissions of the app and Finder extension.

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
