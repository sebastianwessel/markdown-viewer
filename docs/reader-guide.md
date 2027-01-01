# Reading and writing Markdown on macOS

Press **Space** in Finder to preview a Markdown file. In Markdown Viewer, press **⌘O** to open one page or its folder. Choose the folder if you want to search across files, check related instructions or collect comments across pages.

This guide describes [0.5.2](releases/v0.5.2.md). Check **Markdown Viewer → About Markdown Viewer** for your installed version and [GitHub Releases](https://github.com/sebastianwessel/markdown-viewer/releases) for the latest download. If you’re upgrading, [check what lasts when you quit](#what-lasts-when-you-quit).

## Contents

- **Start here** · [Install](#install-markdown-viewer) · [First steps](#get-started-without-an-account) · [Optional tools](#optional-tools) · [Try Atlas](#try-atlas)
- **Read** · [Open a file](#open-a-file) · [Tabs and windows](#tabs-and-windows) · [Browse a project](#browse-repository-documentation) · [Find text](#find-text) · [Reading appearance](#reading-appearance) · [Images and diagrams](#inspect-images-and-diagrams)
- **Edit** · [Write Markdown](#write-markdown) · [Format and insert](#format-text-and-insert-content) · [Save](#save-your-work) · [Open in an editor](#open-in-an-editor)
- **Maintain a knowledge base** · [Check a folder](#check-a-folder) · [Explore a passage](#explore-a-passage) · [Analyze a page](#review-a-document-with-your-team) · [Act on a finding](#check-a-finding-and-act-on-it) · [Check a saved change](#check-what-a-save-affects)
- **Review** · [Comments](#work-through-comments) · [Prepare a review](#prepare-a-review) · [Check changes after a review](#check-changes-after-a-review) · [Git history](#review-git-changes) · [Pull requests](#review-a-specific-pull-request) · [Changes by topic](#review-saved-changes-by-topic)
- **Assistant** · [Ask a question](#ask-an-assistant) · [Providers and sharing](#manage-providers-and-sharing) · [Siri and Writing Tools](#siri-and-writing-tools)
- **More** · [Print and share](#print-and-share) · [Preview in Finder](#preview-in-finder) · [Updates](#check-for-updates) · [Report a problem](#report-a-problem)

## Install Markdown Viewer

Markdown Viewer 0.5.2 requires an Apple silicon Mac running macOS 26 or later.

**Unsigned — Apple has not verified this app.** On first launch, macOS may block Markdown Viewer and say it can’t verify the developer or check the app for malicious software. GitHub and Homebrew install the same locally signed app. It has no Apple Developer ID signature or Apple notarization. A matching checksum confirms the transfer but can’t verify the publisher.

**If macOS reports damage or malware, do not open the app.** For an unverified developer warning, read [Apple’s instructions](https://support.apple.com/en-us/102445). Opening an unverified app carries a security risk. Only if you trust the source and are sure the app hasn’t been altered, look for **Open Anyway** under **System Settings → Privacy & Security** after the blocked attempt. This option may be unavailable on managed Macs. You can also [build from source](../README.md#build-from-source).

Choose either the ZIP or [Homebrew](#install-with-homebrew). Keep using the same method for upgrades.

### Download from GitHub

1. Under **Assets**, download [MarkdownViewer-macOS-arm64.zip](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/MarkdownViewer-macOS-arm64.zip).
2. To verify the ZIP, follow the checksum instructions below before unzipping. Double-click the ZIP in Finder and drag **Markdown Viewer.app** into **Applications**.
3. Open **Markdown Viewer** from Applications. Press **⌘O** to browse or **⌘N** to start a document.

To check the download yourself, save [SHA256SUMS.txt](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/SHA256SUMS.txt) beside the unopened ZIP. In Terminal, open that folder and run `shasum -a 256 -c SHA256SUMS.txt`. Continue only if it prints `MarkdownViewer-macOS-arm64.zip: OK`. If it fails, download both files again from the same [release](https://github.com/sebastianwessel/markdown-viewer/releases).

### Install with Homebrew

If you use [Homebrew](https://brew.sh/), run this command in Terminal. It adds the [dedicated tap](https://github.com/sebastianwessel/homebrew-tap) and installs the published GitHub build. If Homebrew asks for confirmation, check that the cask name is `sebastianwessel/tap/markdown-viewer` before trusting it.

```sh
brew install --cask sebastianwessel/tap/markdown-viewer
```

Open the app from Applications and [use Homebrew for upgrades](#homebrew-installations). The tap can lag behind a GitHub release. If Homebrew can’t find the cask, use the [release ZIP](#download-from-github).

## Get started without an account

1. **Open a page.** Press **⌘O** and select a file or folder. Choose a heading in **Outline** to jump there. To practice on sample documents, [try Atlas](#try-atlas).
2. **Make an edit.** Select a sentence, choose the pencil below the tabs and edit the text in **Live**. Switch to **Source** to see the Markdown. Choose **Compare** to check an unsaved change against the file on disk. Press **⌘S** to save.
3. **Check the folder.** If you opened a folder, choose **Review documents** in the sidebar. This runs locally without an account. [Compare the highlighted passages](#review-all-saved-pages) before accepting a fix.
4. **Leave a question.** In Read, select a passage and choose **Comment**. Return to your questions in **Comments → This session**. [Choose what to keep](#what-lasts-when-you-quit) before you quit.

Press Escape to dismiss the introductory tips. **Help → Getting Started** brings them back. When you return to a folder, **Continue with** reopens the last available document.

**Language.** Markdown Viewer follows your Mac’s language preferences. It supports Arabic, English, French, German, Greek, Italian, Japanese, Simplified Chinese and Spanish. To switch, open **System Settings → General → Language & Region → Applications**, add Markdown Viewer and reopen it. The document stays in its original language.

### What lasts when you quit

| Work | How to keep it |
| --- | --- |
| A change to a page | **⌘S** writes the file locally. Commit the change in Git to keep its history. Push separately to share it. |
| A private comment, question or topic | These last until you quit. Keep a decision in the document or [prepare a PR comment](#send-a-question-without-changing-the-document) and review it before posting. |
| A conversation on GitHub | Reopen the pull request to read the latest comments, replies and resolution status. A comment saved only in **This session** never reaches GitHub. |
| An analysis, chat or review | Return to the open tab while you work. Copy anything you need before closing it. After quitting, run a new check against the current files. |

**Coming from an earlier version?** Open the original document and choose **Review → Import Earlier Private Notes**. For a companion file such as `Guide.md.review.json`, choose **Review → Import Companion Notes**. Import brings a copy into this session and leaves the original untouched. Check companion files before sharing a folder.

Settings, recent locations and folder permissions can survive a restart. The app also keeps information needed to check an interrupted publication. See [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) for local storage, provider requests and deletion.

### Optional tools

Choose **Optional Setup…** in Getting Started or **Markdown Viewer → Settings… → Tools** (⌘,). Reading, writing and private notes need none of these tools.

- **Git** enables the history of a local checkout. If missing, use the [Apple Command Line Tools instructions](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/). Choose **Check Git** to verify the version.
- **GitHub CLI** lets you review pull requests and publish changes with Git. [Sign in to GitHub.com](https://cli.github.com/manual/gh_auth_login) with the account you use for the project. Each repository still has its own permissions.
- **Codex CLI** and **Claude Code CLI** let you ask an external assistant. Follow the [Codex](https://developers.openai.com/codex/cli/) or [Claude Code](https://code.claude.com/docs/en/setup) setup guide. Use **Settings → Assistant** to choose what you share.

If no model is available in Assistant, choose **Copy Question and Context** to inspect the text. Choose **Copy** to put it on the clipboard, or cancel to keep working on the question. If your preferred provider is missing, choose an available one to continue. Markdown Viewer never sends the question to a different provider automatically.

**On This Mac** uses Apple Intelligence without a separate account. You can also use [OpenCode Console](#use-opencode-console), a paid service you can use without installing a command-line tool.

**Starting with a pull request?** On the welcome screen choose **Open Pull Request…** (⇧⌘P). You can start without opening a document. If prompted, select a [local clone](https://docs.github.com/en/repositories/creating-and-managing-repositories/cloning-a-repository) of the GitHub project or a folder inside it and click **Choose Repository**. A ZIP download has no Git history. Select the request, paste its GitHub.com URL or enter the number.

If a setup step is missing, follow the instructions in the window. You can select and copy a command from the steps. **Tools…** opens the checks for Git, GitHub CLI and sign-in. Return and choose **Try Again** when ready. If GitHub is offline, cancel and keep reading locally.

A package icon means the tool is installed. A checkmark means the app verified readiness or found a sign-in. Read the status beside it to see which check ran. If the Pull Requests list says a tool or sign-in is missing, choose **Open Tools…** there.

**Rescan** looks on your Mac. In **Assistant** or **Tools**, press **Escape** to stop a scan. The last results stay visible. Switching windows leaves a cancelled check stopped. Choose **Rescan** to start again before connecting a new assistant. The date under a sign-in check tells you when it ran. If you remove or replace a tool, rescan to clear the old sign-in result. Model choices appear for installed assistants. You can still revoke access if an assistant is missing. If a tool is missing, unsupported or cannot be verified, install or update the native version from its official source and rescan. A shell shortcut alone won’t work. **Installed** only means a tool was found. **Check Sign-In** runs that tool and may contact its service without sending your document. You can cancel. If the check fails, reconnect, sign in again if needed, and retry. A sign-in doesn’t establish an active subscription or remaining usage. API access can have separate charges.

A sign-in check shows what worked at the time shown. Access can change. If you opened setup from a conversation, use **Back to Assistant**. Check the selection and send when ready.

## Open a file

Press **⌘O** or click **Open File or Folder…**. Choose a Markdown file to read it, or a folder to browse the documents inside. Press **⌘N** to [start writing](#write-markdown). On a fresh start, you can also choose **Open Folder…** in the sidebar. The sidebar includes shortcuts to **Home**, **Desktop**, **Documents** and **Downloads** under **Locations**. Choose a location to browse it.

If you open a file or folder while editing, the chooser appears over your document. Press **Escape** to return to the same selection and unsaved draft.

Choose **Finder Favorites…** in the welcome sidebar or press **⌘O** at any time. Pick a location from **Favorites** in the macOS Open dialog, then choose a file or folder. [Manage these locations in Finder](https://support.apple.com/en-gb/guide/mac-help/mchlp2803/27/mac/27). When a project document is open, its star in **Files** saves it to this project’s favorites.

To [review a pull request](#review-a-specific-pull-request) from an open project, press **⇧⌘P**.

Next time, the reader shows the last available local folder. Click the folder name at the top of the sidebar to open another file or folder, or choose a parent folder to browse up a level. **File → Open Recent** lists documents from across your projects.

In Finder, Control-click a document and choose **Open With → Markdown Viewer**. Opening the same document again brings its window forward. **File → Show in Finder** (⌘R) selects the active document in its folder.

To make it your default reader, select a Markdown file in Finder, press **⌘I**, expand **Open with**, select **Markdown Viewer**, and click **Change All…**. Finder applies the choice to the file type shown in Get Info.

The toolbar’s **More (…)** menu groups external editors, sharing, appearance and document properties. If the window is narrow, use the **File** and **View** menus.

### Move between your work and a discussion

The center of the toolbar changes what you’re working on. Use the same choices in **Go**. In smaller windows look for the document, speech bubbles and pull request symbols or open the menu under the current choice.

- **Work** (⌃⌘1) brings back the file, including an unsaved draft. On the file bar below the tabs, choose the book to **Read**, pencil to **Edit** or split rectangle to **Compare** when available. These choices apply to this file.
- **Comments** (⌃⌘2) brings together [questions from the folder](#work-through-comments). You can leave a draft open while you read someone’s answer.
- **Pull Requests** (⌃⌘3) appears for a connected GitHub project. Review an open request, [start one from saved changes](#create-a-pull-request-from-saved-files) or [update your own](#update-an-open-pull-request) when available. To choose another repository, use **Review → Open Pull Request…**.

## Tabs and windows

Choose a document in **Files** to open its tab. Choose another to keep both open. Returning to an open file brings its tab forward, with your reading position or draft where you left it. A link to a heading within the same document stays in the same tab. Files you add, rename or remove in Finder or another app appear in the folders you already opened when you return to Markdown Viewer. The list keeps its selection and open folders.

If two files have the same name, look for the folder in each tab. **Edited** means you still have unsaved changes. If you open a pull request beside the local copy of the same file, look for the request number on the comparison tab.

- Click **×** on the tab or press **⌘W**. Closing the last file returns to the start screen with your folder still available. For unsaved edits, choose Save, Discard or Cancel. Use the red window button to close the window.
- Choose **Open File or Folder…** on the start screen to use the same window. If a document is already open, a new folder opens beside it in another tab.
- Press **⌘T** to start with an empty tab at the current folder.
- Press **Control-Tab** or **Control-Shift-Tab** to switch tabs. Drag a tab out to work in a separate window.
- Control-click a Markdown file and choose **Open in New Tab** or **Open in New Window** for a separate view of the local copy. This also works when you’re comparing a different branch, provided the file exists on your Mac.

When you return to a reading tab, the app checks for external file changes. An active edit or comparison keeps its own content.

### Manage files in a project

Opening a file deep in a folder keeps the project tree in place. If you follow a link to another project, **Back** and **Forward** restore each project’s folder. A nested Git checkout uses its own history and remotes.

Control-click a local file or folder in **Files**. Choose **Show in Finder** to reveal it or **Copy Pathname** (⌥⌘C) to copy its full path. **New Document** starts a draft in that folder. On a file, look below **New Document** for the folder where the draft will go.

To open another copy of a document, choose **Open in New Tab** or **Open in New Window** where available. Use the row menu to rename or trash the clicked Markdown file. The **File** menu acts on the open document.

- **Rename…** (Return in Files) selects the name before the extension. Type a new name and press Return. If you omit the extension, the app keeps it. Check the folder shown above the name. If the name is invalid, correct it in place or press Escape. Avoid names already used by another file or private notes. Working-copy notes and entries in Favorites and Recents follow the rename. Git revision notes and open reviews keep their original paths.
  If Markdown files in the open folder link to the old name, check the proposed destinations by file and line. Leave any edits you don’t want unchecked. Opening drafts lets you undo a change or save each file. Cancelling leaves the renamed file in place. If a link changes during review, check the refreshed list before opening drafts. If no updates remain, choose **Done**. Check ambiguous links, images and moves made in Finder yourself.
- **Move to Trash** (⌘Delete in Files) asks for confirmation. To restore the file, open Trash in Finder and choose **Put Back**. Until you quit, notes stay at the original path. Restoring a different document there can bring those notes back into view.

Before a move, check the incoming links the app found in the open folder. Moving a page to the Trash can break those links. If another tab is editing the page, choose **Go to draft**.

To rename or trash a file, open its folder with write access. Save or discard edits to that file and switch to **Read** in all tabs. Finish any waiting review and save or cancel open comments. If Assistant has an unfinished question, keep a copy before closing it. If the file changed during confirmation, reopen its folder and try again.

## Write Markdown

Point to an icon on the file bar below the tabs or focus it with the keyboard to see its name and shortcut. Choose the pencil for **Edit** (⇧⌘E) beside **Read** to write in the same tab. Select a passage first to start there. If you’re already editing the file in another tab or window, the app brings that draft forward.

To start a draft, choose **File → New** (⌘N) or click **New Document** on the welcome screen. An empty reader becomes your editor. If a project file is open, the draft starts in another tab.

In **Files**, click **New Document** beside the file filter. To suggest a save location, Control-click a folder or a Markdown file inside it and choose **New Document**. When you first save, the app suggests a name from the first top-level heading. You can change the name and folder.

Choose **Edit** directly from a working-copy comparison or the latest local change, even if the file is clean. For an older version, go to **Last change** first. Branch and pull request snapshots stay read-only.

**Preview without saving.** Choose **Read** to see how your draft looks, even before you’ve named the file. Where **Compare** is available, choose it to see **Last saved** beside **Draft**. An untitled draft starts from **Empty document**. You can try this outside a Git project. Switching views leaves the file on disk unchanged.

Choose **Edit** to keep writing with the same undo history. The app follows your selection and reading position separately when it can match the passage. Select words on the **Draft** side to follow your new wording. You can also visit **Comments** and return to **Work** without closing the draft.

In **Edit**, choose **Live** for formatted text or **Source** for every Markdown character. Press **⇧⌘R** or use **View → Show Markdown Source** or **Show Live Formatting**. Both share the same selection and undo history.

Choose **Document properties · YAML** above the text to inspect a YAML header in **Read**. Switch to **Edit → Live** to change it. The header stays open when you switch back to **Read**, where you can check unsaved changes. Click the same control to collapse it. **Source** always shows the header. If the file contains only a header, it stays open.

In a narrow window, the book, pencil and split rectangle stand for Read, Edit and Compare. The page icon opens the Work menu, where you can switch to Comments. In Edit, use the page symbol for **Live** and the code symbol for **Source**. Choose **Aa** for formatting or **…** for the combined editing menu when space is tight. Use **Save** or ⌘S to keep your changes. **Save As…** is in the File menu.

### Follow comments while writing

If the file has open notes, select **Notes** in Edit. Click anywhere on a card with an arrow to select its passage. **Passage changed** shows **Original** and **Draft** together, with the difference in bold when the wording is similar. Undo brings back the earlier wording. If a passage disappears or becomes ambiguous, its comment stays in the list without an arrow. Whole-document comments stay here too.

Turn off **Show highlights** for a clear page. Comments still follow the text as you type. Resolve the last open comment in **Comments** and return to **Work** to keep editing the same draft.

These indicators describe the current editing session. Saving keeps the original private comments. Return to **Read** to resolve them or attach a note again if the passage can no longer be found.

Drag over words in **Edit** for **Bold**, **Italic**, **Strikethrough** and **Inline Code**. Choose the same style again to remove it. You can combine styles or use the **Format** menu. **Explore** stays beside the shortcuts when available.

### Try a checklist

1. In **Live**, type `# Release checklist` and press **Return**. The heading stays formatted. Move the caret back to the heading marker to edit its syntax.
2. On a new line, type `/task` and press **Return**. Type a task, then press **Return** for the next checkbox. Press **Return** on an empty item to end the list.
3. Click a checkbox in **Live** to finish or reopen a task. Checking a box leaves the wording and formatting intact.
4. Drag across several consecutive tasks. Choose the checkbox in the floating bar or press **⌘Return** to complete them together. If all are checked, the same action reopens them. The text styles apply to the selected words on each row. Undo with **⌘Z**.
5. Choose **Read** to see the full draft, including tables, images and diagrams. Select a passage to explore it or leave a private comment on a named document. Choose **Edit** to continue at that passage. Save with **⌘S** when ready.

**Outline** follows the headings in your unsaved draft in both **Live** and **Source**. Click a heading to put the caret there. Use **View → Show Inspector** if the outline is hidden.

### Write GitHub alerts

Type `/note` on a blank line and press **Return**. Write your note. Press **Return** for another line in the same alert. Press **Return** on an empty quote line to finish. You can also use `/tip`, `/important`, `/warning` or `/caution`.

To highlight existing instructions, select the lines and choose **Format → GitHub Alert → Warning**. Put the cursor in the alert to change its kind or convert it back to a block quote or plain text. Undo with **⌘Z**. **Live** shows the symbol, title and colored line. Move into the title to edit the marker or use **Source** to see every character.

```markdown
> [!WARNING]
> Keep the old index until the next handover.
```

A GitHub alert is part of the shared document. For a private reminder, use [Notes](#follow-comments-while-writing).

### Format text and insert content

On a blank line, type `**` and start writing. **Live** shows the words in bold as you type. Press **Tab** or type the closing marks to continue in regular text. Check **Source** (⇧⌘R) to see both pairs of marks. To reveal syntax in **Live**, move the caret inside a marker or select the words it surrounds.

Both views complete `**`, `__`, `~~`, backticks, brackets, parentheses and braces in prose. **Delete** removes an empty pair. A single `*` stays available for lists. Inside code, type the characters literally. Pasting or dropping text leaves `/` and brackets as written.

Select text and press **⌘B** for bold or **⌘I** for italic. Extra spaces around the selection stay outside the marks. Choose **Format → Heading** or press **⌥⌘1** through **⌥⌘6** to set a heading level. **Format** also offers lists, quotes and code blocks.

Type `/` at the start of a line or after a space to browse commands. If a typo hides the menu, delete the extra letters to see matches again. Type a few letters to filter, use the arrow keys to choose, then press **Return** or **Tab**. **Escape** closes the list and keeps what you typed.

Use **Format** to underline text, set superscripts or subscripts and label a keyboard key. Select the same text and choose the command again to remove the formatting.

Use the **Insert** button (+) for these additions. You can also find them in **Format** or type their slash command.

- **Footnote** (`/footnote`) adds a reference after the selected words or at the caret. Replace the selected note text at the end of the document. Hover over the number in Live to read the note. Edit the definition where it appears in the document. One Undo removes both additions.
- **Collapsible Section** (`/details`) wraps selected text and selects the summary for you to rename. Keep writing in the open section. Save and switch to **Read** to expand or collapse it.
- **Divider** (`/divider`) separates sections with a horizontal line. **Inline Math** (`/formula`) wraps a TeX expression in dollar signs. The expression stays selectable as TeX.

- **Link** (⌘K) adds a destination to selected words. Try a web address, `#heading` or `guide.md`. Hover over a link to check its destination. Select part of its label and press **⌘K** to edit the text, address or optional title. You can also edit an image title with **Image**.
- **Table** lets you fill in headers and cells and align each column. Adding a row or column brings the new cells into view. Reducing the rows or columns hides cells until you apply the change. If a hidden cell contains text, a warning appears. Restore the previous size before applying to bring the text back. A blank table opens in its first header in **Live**. Use **Tab** and **Shift-Tab** to select the next or previous cell. Type to replace its contents. **Source** shows the pipes and column alignment markers. You can also start by selecting tab-separated text.
- **Image** adds a reference and alternative text. Save the document first to choose a local image in the same folder or a subfolder. In **Live**, click an image to change its alternative text, file or title. Choose **Apply** to update the draft, then **⌘Z** to undo if needed. For a reference or HTML picture, clicking reveals the markup. Edit the reference destination at its definition. Live uses local images and any remote artwork already loaded in Read. It makes no new download requests.
- **Mermaid Diagram** offers flowchart, sequence and state templates. Enter the diagram code without backticks and check the preview. You can still insert the source if the diagram can’t render.
- **Code Block** opens a single editor in **Live**. Enter a language such as `swift` or `python` for syntax highlighting. The app never runs the example.

In **Live**, click a diagram or the pencil beside a code block’s language to edit it. For a diagram, edit the source on the left and watch the preview on the right. **Apply** (⌘↩) updates your draft. **Cancel** leaves it alone. One Undo reverses the change. To see the Markdown itself, move the caret into the block with the arrow keys or switch to **Source**. Move outside the block to see the diagram again. An unfinished or unsupported diagram stays visible as code.

To revise a link, image or table, click inside it and choose the same **Insert** command again. For example, click a table cell and choose **Table** to reopen the grid. Check the fields and click **Apply**. If the editor can’t identify an item, switch to **Source** and select it with its Markdown markers. For a diagram, include both lines of backticks.

### Save your work

While you type, **Edited** beside the filename marks unsaved work. In narrow windows a colored dot beside the filename marks the same state. Use the arrows on the file bar or **Edit → Undo** (⌘Z) and **Redo** (⇧⌘Z). The folder path stays available when you switch modes.

Choose **File → Save** (⌘S) or click **Save** on the file bar. Save is highlighted while you have changes. After saving, the same control offers **Save As…**. If the Save dialog already shows `.md`, type just the name in the selected part. Cancel the dialog to keep working on the draft.

Use **File → Save As…** (⇧⌘S) to continue editing a separate copy. If the original changed, is in use or can’t be reopened, choose **Save As…**. The app suggests a separate name. Check the folder and name before saving. Press **Escape** to keep editing without saving. Once back in **Read**, use **Back** to return to the original.

To start over without leaving Edit, open the Save menu or **File**. Choose **Revert to Saved…** to reload the file from disk, or **Discard Changes…** to clear an untitled draft. Confirm the choice. Use **Undo** to recover the draft if needed.

When closing a tab with unsaved edits, choose **Save**, **Don’t Save** or **Cancel**. To [review the draft in Assistant](#ask-an-assistant), check that the scope says **Draft**. To [review Git changes](#review-git-changes), save first so Git can compare the saved file with its history.

Use UTF-8 Markdown files up to 32 MiB with the extension `.md`, `.markdown`, `.mdown` or `.mkd`. If a file mixes line endings, saving edits uses the first line’s ending throughout. For large documents (over 262,144 UTF-16 units), the editor switches to plain source. Choose **Read** for a formatted preview.

## Reading appearance

Open **Markdown Viewer → Settings…** (⌘,) and select **Reading**. Click a light or dark appearance or choose **Auto**. Click a text size to preview it in the paragraph below. Changes apply to all windows. Use **⌘[** and **⌘]** to revisit earlier Settings pages. You can also manage [assistant sharing](#ask-an-assistant) and [update checks](#check-for-updates) without opening a file.

**Auto** follows your Mac. Choose **Light** or **Dark** under **View → Appearance** or **More → Appearance** to keep one appearance. Use **View → Text Size** to increase (⌘+), decrease (⌘−) or reset (⌘0) the reading size. These choices persist across launches.

The reading column stays centered in wide windows. In a narrow window, a table can switch to labeled rows so a long cell can wrap beneath its own header. Quotes and alerts have a leading rule. Headings, paragraphs, lists and code use different spacing to keep related material together.

Task lists show checked and unchecked boxes. Click a box in **Live** or press **⌘Return** on a task in either editor. If the command is unavailable, edit the `[x]` or `[ ]` marker directly. Give a fenced code block a language such as `swift` to see syntax colors. Choose **Copy** in the block header to copy the entire example, including indentation and line endings. A checkmark confirms the copy. You can also Control-click the code or place the selection inside it and press **⇧⌘C**. Use **⌘C** for a selected excerpt.

### Code colors

In **Live**, **Source** and **Read**, put the language immediately after the opening backticks. Use `ts` or `typescript` for TypeScript and `tsx` for TypeScript with JSX. Syntax colors are based on common patterns in each language.

The reader recognizes Swift, JavaScript and JSX, TypeScript and TSX, Python, Bash and other shells, PowerShell, dotenv, JSON and JSONL, JSON5 and JSONC, YAML, SQL, C, C++, C#, Objective-C, Kotlin, Scala, Dart, PHP, Ruby, Lua and Luau, R, GraphQL, Terraform and HCL, Java, Rust, Go, HTML, XML, SVG, unified diffs, CSS, SCSS, TOML, INI and Dockerfiles. Unrecognized languages use plain monospace.

### Highlight Bash commands and environment settings

Use `bash` after the opening triple backticks for a script. Use `env`, `dotenv` or `.env` for environment settings. The reader distinguishes names, commands, flags, strings, substitutions and comments. The examples below use sample values only.

```bash
export REGION="eu-west"
printf 'Region is %s\n' "$REGION"
```

```env
# Local development
HOST=localhost
API_URL="http://${HOST}:8080"
DEBUG=true
```

Highlighting works in the reader and in the raw and rendered comparison views. Viewing a code block never runs a command or expands a variable on your Mac.

## Reading a project README

Open [the release checklist](../Examples/Rendering/GitHub.md) from the project’s `Examples/Rendering` folder. Keep the adjacent `SVG` folder with it. Follow **rollout plan** to the table and narrow the window to see the cells reflow. Jump to the support footnote and use the return arrow. Under **Release details**, expand **Route marker & keyboard checks** and switch between light and dark appearance to see the matching artwork.

The reader keeps math as selectable TeX source, including inline expressions like `$a*b*c$`. For long expressions, use a fenced `math` block. Use a backslash before a literal dollar sign or put a shell variable in a code span.

The reader supports reference links, bare web and email addresses, strikethrough, tables, GitHub alerts, footnotes and emoji shortcodes. Select a footnote number to jump to the note, then use its return link to go back. The five alert types include a text label so their meaning is readable in either appearance.

Select a disclosure summary to expand or collapse its contents. README markup can also display keyboard keys, superscripts, subscripts, explicit line breaks, linked image badges and local light/dark picture variants. Choose **Document properties · YAML** above the text to read or copy the original YAML. To browse individual fields in a saved file, choose **More → Document properties** or **View → Document properties**. Expand nested mappings and lists in the popover. Scroll to reach additional properties and select individual values to copy them. Multiline values wrap in the popover. Site templates, author styles and scripts have no execution environment in the reader.

## Browse repository documentation

Open a repository or docs folder with **File → Open Folder…** (⇧⌘O). The reader opens a README or index at the top level when one exists. If you open a Markdown file inside a Git checkout, the nearest repository is the starting folder. For a standalone file, the starting folder is the one containing it.

Open the file filter beside **New Document** to choose what to browse.

- **All files** shows the folder tree. Expand folders under **Files** and click a Markdown file to read it. In **Read** and **Compare**, click a folder under the filename in the toolbar to reveal it in the tree. Choose **…** in the path for earlier folders. If the toolbar runs out of space, open its overflow menu.
- **Changed files** in a Git checkout shows only the Markdown files affected by the current comparison, including deleted files. Choose **All files** to see the full tree again.
- **Recents** lists the last 20 documents you opened in this project. The order stays steady as you browse. Leave Recents and return to see the newest first.
- **Favorites** lists starred documents alphabetically. Click the star to add or remove the open document. Control-click another Markdown file to add or remove it from Favorites.

When two files in Recents or Favorites share a name, look below it for the folders that distinguish them. Hold the pointer over either file to see its full path. If none are available, switch to **All files**.

Drag a local file from **Files** to Finder to copy it. To open another document beside your work, drop one Markdown file on the page in **Read** or **Compare**. Release it when **Open in New Tab** appears.

Look for filled folder icons to find Markdown or Mermaid files, even several levels down. Other file types have quieter icons and names. Click a local `.mmd` or `.mermaid` file, or select it and press **Return**, to preview its diagram without leaving your draft.

Follow the orange dots through folders to find changes, even when the folders are collapsed. On a file, an orange pencil means modified, a green plus means added (outlined for untracked), a red minus means deleted and a purple arrow means renamed. Hold the pointer over a row for the full path and status. **All files** includes changes to other file types. **Changed files** and pull request review focus on Markdown.

In a Git checkout, **Branches**, **Pull Requests** and **Files** share one scrolling list. Expand or collapse each group using its disclosure arrow. Expand **Branches** to compare your checkout with another local or fetched remote branch. The current branch is already one side of the comparison. If a branch is missing, fetch it in your Git client, then collapse and reopen **Branches**. Expand **Pull Requests** to ask GitHub for open requests, then click a title. The lists load on demand. An open PR list refreshes after you commit in the app. After an external push, collapse and reopen **Pull Requests**. A checkmark identifies the active comparison and the selection marks your open file. Your checkout stays on its current branch.

If there are more than 12 alternatives, type part of a name in **Filter branches**. Filtering keeps your current file selected. Use **↑** or **↓** and **Return** to compare. Press **Escape** in the field to clear the filter. To return to your last open review, expand **Pull Requests** and choose **Resume #…**. The app checks the revisions again. **File → Open Recent → Clear Menu** removes the remembered numbers.

Use **Outline** on the right to jump to a heading, or open **Notes** there to read comments and highlights for the selected file. Move between files without closing Notes. Drag either divider to resize. This window remembers a separate width for **Assistant**. Use the toolbar or the View menu to show or hide each pane independently.

Recents and Favorites are saved in the app’s settings on this Mac, separately for each folder you open as a project. No extra files are added to the project. If you open a subfolder as its own project, it has its own lists.

Relative links to other Markdown files open their tabs at the linked heading. A relative directory link opens a README or index in that folder when one exists. Use the leading toolbar arrows or **Go → Back / Forward** to revisit your reading position and comparison context.

Type the first letters of a filename or heading in the focused list to select it. Press **Return** on a folder to expand or collapse it. **File → Open Recent → Clear Menu** clears system and sidebar recents and forgets the startup folder. Favorites and notes remain.

## Follow a decision across files

| Your question | Where to start | What happens |
| --- | --- | --- |
| Which saved pages need attention? | [Review documents](#review-all-saved-pages) in the sidebar | Your Mac checks the folder for issues, including conflicting values, missing details and open tasks. |
| Where else does this instruction appear? | [More (…) → Explore](#explore-a-passage) with text selected | You can inspect related passages locally before asking an assistant. |
| What does this passage mean? | **Explore** beside the selected words | Your chosen assistant receives a request for an explanation using the checked sources, subject to your [sharing settings](#control-sharing-across-documents). |
| What could be clearer on this page? | [Analyze Document](#review-a-document-with-your-team) in Read | Your chosen assistant reviews the saved page. Open the **Overview** tab to work through findings. |

### Check a folder

#### Review all saved pages

Open a folder with **⇧⌘O**. Click **Review documents** under the folder name in the left sidebar, or choose **Review → Review documents**. A review tab opens beside your document. If no file is open, the report uses the main window. Start with **Suggested fixes** for changes you can verify or **Decisions to make** for instructions that differ. The check reads saved files on your Mac and works offline without Git, an account or a model.

Watch the file count while the check runs. Choose **Stop** to interrupt the check. Use **Check again** to start a fresh check. Check the coverage before relying on the report. Expand it to see which pages were skipped or checked only in part, when names are available. Choose **Continue checking** for the next group. A quiet result can still miss a rule that uses different words.

Use the filter or a group count to narrow the report. Open a finding to see the issue, choices and marked text together. In a narrow window, expand a group with the arrow beside its name and scroll down for sources. Under **Suggested fixes**, compare **Original** with **Suggested wording**. Under **Decisions to make**, a **Conflict** identifies incompatible values for the same instruction. Each passage names its source. Use **Explore** to find related topics while reading. They don’t count as work to finish.

Search for a phrase or part of a path. Press **Return** to open the first match. Use the up and down buttons to move between results. With one page in view, choose **Expand preview** for a larger view of the highlighted text. Choose **Overview** or press **Escape** to return to the same filtered group. Press **Escape** again to clear a search. The filter menu includes **Links to check** and **Open tasks**. When Git changes are available, you can also filter by **Changed files and dependencies**.

Try these examples in a writable copy of the fictional [Atlas folder](../Examples/Atlas/README.md).

1. **Check a missing unit.** Under **Suggested fixes**, open the request timeout finding and choose **Compare passages**. In the enlarged view, follow the arrow from the definition in [settings.md](../Examples/Atlas/product/settings.md) to the instruction in [clarity.md](../Examples/Atlas/product/clarity.md). The definition establishes seconds. Confirm the value **30** separately. Compare the original and suggested wording. Choose **Accept** to see the change in an unsaved editor tab. **Adjust** starts with the proposed wording. **Decline** leaves the file alone. In this review, the overview labels the declined suggestion. Open it again to restore it. If you accept a correction, use **⌘Z** to undo the draft edit or **⌘S** to save. Return to the folder review to check the saved result.
2. **Decide which instruction applies.** Search **Decisions to make** for “export timeout”. Open the conflict. The pilot says **10 seconds** and the console settings say **20 seconds**. Check the context before changing either file. Choosing a value shows which file would change. You can revise the wording or leave the decision open. Choose **Draft a question**, check the suggested question and ask whether the pilot has an exception. Choose **Save privately** to keep the question until you quit. To ask your team, prepare a PR comment in **Comments**.
3. **Follow an existing task.** Under **Open tasks**, search for “evening shift” and select the task in [tasks.md](../Examples/Atlas/tasks.md). Choose **Mark as done** to check it in a draft. **Add details** lets you add a note below the task and optionally mark it done at the same time. To read the surrounding text without changing anything, choose **Open task**.
4. **Fill in missing details.** Open “Prerequisites: TBD”. Type the missing information under **Your answer**. If you go back to the overview, look for **Draft** to resume your answer. Check the resulting sentence, then choose **Apply to draft**. In a table, select the field and keep each answer on one line without vertical bars.

Use **Live** to write with formatting or **Source** to see the Markdown. Use the same editor for comments, GitHub replies, pull request descriptions and custom resolutions. Switching views keeps your text. Check the draft, then save or send it when ready. An accepted correction also records your choice privately in Comments.

**Compare passages** opens in the current tab. Use the named back button to return to your finding or chat. Drag to pan or click a page to focus it. Use **+** and **−** to zoom. **Zoom to Fit** (⌘0) brings all the pages back into view. A single arrow points from a definition to the passage it explains. A two-way arrow connects related passages and leaves the decision to you. If a fix is available, check the removed (−) and proposed (+) wording beside its action. Choose a filename to read the original and **Back** to return. **Explore** lets you investigate further. Looking at the pages sends nothing to a provider.

**Keep a question while you work.** Choose **Draft a question**, check the suggested wording and choose **Save privately**. Find it in **Comments → This session** until you quit. The question stays attached to the first passage. No file is created and nobody is notified.

In a finding’s **…** menu, **Hide this finding** puts just that result aside. Use **Show hidden results** above the list to restore it. Close the review tab with **⌘W**.

#### Check what a save affects

When you save a Markdown file in a project folder you opened, Markdown Viewer checks related saved pages on this Mac. You can keep typing. If you have a finding open, the check keeps your place unless the evidence changes. The check needs no AI account. Opening one loose file gives the app no permission to search its neighbors.

Suppose the welcome card now says to keep parking receipts for 30 days, but the policy still says 60 days.

1. In **Work**, choose **Review changes** beside the count in the sidebar or the **Review** menu. **After saving** focuses on new concerns in this session. Choose **All results** to see the rest of the folder.
2. Open the finding. Compare the two marked passages and choose the instruction to keep, or select **Write my own wording**. Check the proposed wording and leave out any page that has a different rule. You can refine the wording before approval. For a moved page, choose the destination by folder and heading. If two choices lead to the same page, check the section name after `#`. Preview the updated link to check that the words readers see stay the same. A lost instruction can have its earlier text ready to restore.
3. Choose **Open draft** or **Open drafts**. The number counts files. If a file is already being edited, finish that draft and check the folder again. Check the result in each editor or use **Undo**. **Save and check** writes the approved drafts and checks the saved text again. If a later file changes during saving, earlier saves stay in place. Review the remaining drafts before continuing.

**Different rules for different places?** A rule for one region may look like a rule for another. Check the audience, version and location. When the pages specify different scopes or the instructions have different section headings, the app withholds the option to copy a value across them. Archived pages remain searchable.

**Unsure which rule applies?** Choose **Draft a question** to capture the difference as a private comment. If there is no reliable replacement, the app offers a question instead of inventing an answer.

**Check incomplete** means some pages or edits could not be verified. Inspect the coverage, then use **Continue checking** when offered. A quiet result cannot guarantee that every fact agrees, especially across differently worded pages.

### Explore a passage

**Where is this defined?** Open the Atlas folder and select just “timeout to 30” in [clarity.md](../Examples/Atlas/product/clarity.md). Choose **Explore** beside the selection. This asks your selected assistant for an explanation. If no model is available in Assistant, choose **Copy Question and Context** to inspect the text. Choose **Copy** to put it on the clipboard, or cancel to keep working on the question. If your preferred provider is missing, choose an available one to continue. Markdown Viewer never sends the question to a different provider automatically.

**On This Mac** uses Apple Intelligence locally. If you chose an external assistant and see a sharing prompt, check the passages before choosing **Send Once**. Without an assistant you can still read the matches locally. Click **Compare passages** below the latest cited answer or open **Sources** to see the marked pages. For a single passage, look for **Show context**. The chat preview uses the checked sources or the definition behind a fix. Opening the pages from **Sources** lets you browse other matches locally without sending them.

**When a number needs context.** In an open folder, selecting a few words in a plain checklist instruction includes the surrounding sentence. For a table value in a saved file, open **Sources** and check the row label or column heading you need. A number on its own under a heading can also offer that heading. These extra passages stay unchecked until you choose them.

**When looking up a setting**, keep its exact spelling and capitalization. Explore can pick up a definition such as `cacheId: 42` in another file. Open **Sources** to check which passages the assistant will use. A similar name can refer to a different setting.

**When an answer is incomplete.** Explore can give you the part it could verify and flag the gap. If none of the passages answers the question, you may see a message without citations. Open **Sources**, check the missing rule or definition and ask again. A similar fact about another item can still mislead the assistant. Check the linked passage before acting.

**When sources disagree.** If Explore shows **Possible conflict · Compare passages**, choose it to see both saved passages side by side. If there are several pairs, choose one from the menu. Use **Back** to return to your question. Check the audience, dates and units before deciding which rule applies. A citation confirms where the text was found, even when the answer draws the wrong conclusion.

Explore checks the pinned text and checked sources on your Mac without calling an assistant. Changing the checks updates the warning. It can spot different values, opposite permissions and differences in capitalization between assigned identifiers such as `cacheID` and `cacheId`. It can miss paraphrases and exceptions.

If an answer relies only on **Historical sources**, Explore warns you above the answer. You can still read the old rule. Open **Sources** to check for a newer one. When the answer also cites other pages, the warning lists the historical citation numbers. If the answer cites only some of the passages, look for **Passages cited** and open **Sources** to review the rest.

If your typed question repeats the only selected passage, add another source under **Sources**. Explore keeps the question in place and skips sending it to an external provider until there’s evidence to cite.

**Compare the marked words.** The blue stripe identifies the selected passage. Use the arrows beside the count or press ⌥⌘↑ or ⌥⌘↓ to step through all the marks, including the original selection. Several marks from the same version share one page.

- Click a passage to bring it closer. Drag anywhere on the canvas to pan. With the canvas focused, use the arrow keys to move around, **+** and **−** to zoom, and **0** to fit all the pages.
- Press **Return** or choose **Read document** to see the surrounding text. The passage arrows now move within that file. **Escape** returns to the same position and zoom.
- Click a filename to open the original. **Done** returns to the reader. In a compact popover or while editing, the pages open in a sheet.

**Choose what happens next.** You can inspect a source or ask a follow-up without accepting a change.

- **Working on the text?** Under **Suggested improvement**, compare the original wording with the proposed change. Choose **Accept as draft** to try it or **Adjust…** to edit it first. In **Adjust…**, check the filename at the top and the supporting passage beside the book. Edit the proposed wording and, if needed, rename the topic. Confirm with **⌘Return** or cancel with **Esc**. After you accept, the editor selects the change. Undo with ⌘Z or save with ⌘S. Your choice is recorded privately in [Comments](#follow-up-on-one-question-or-several). The record stays there even if you undo. Check the saved wording against the linked definition.
- **Deciding later?** Choose **Add to Comments…** and name the topic. This keeps the suggestion until you quit without editing the document. **Decline** sets the suggestion aside in chat and on the open canvas. Choose **Restore suggestion** in chat to review it again.
- **Reviewing a proposed change?** Choose **Draft suggestion** to prepare a comment with the replacement. Check the entire line, including any Markdown. Use **Draft a question** if you need clarification. You can revise or cancel in the comment editor. Private comments disappear when you quit. Share them separately when ready.
- **Responding to feedback on your pull request?** Open the proposal with your branch checked out. The app checks the author and version before opening a draft. If it cannot confirm the match, stay in review or refresh the pull request. After saving, choose **Review Changes…** to inspect what you want to send. Updating the pull request is a separate choice.

Follow the citation for **product/settings.md** to check why the unit is seconds. Choose **Back** (⌘[) to return to the marked words. You can start typing a follow-up, switch modes and return with **More (…) → Resume Explore**. If the evidence changed, inspect the fresh excerpts and choose **Check again**.

**Explain a selection in one file.** Open a Markdown file on its own and select a complete instruction. Choose **Explore** beside it or **Review → Explore Selection**. Only the marked Markdown goes into the question. When the visible selection differs from the Markdown, Explore shows the source before sharing externally. Check any link destinations, then choose **Explain selection** or **Explain passages**.

If you scroll or resize the editor, the floating actions move out of the way. With the passage still selected, use **Review → Explore Selection**.

**Missing the unit or a definition?** If you see **Current selection** and you opened the saved file on its own, choose **Include folder…**. Select the folder containing the file and its references. Choose **Explain with folder** to start a new tab with the same selection. Explore looks for related passages and asks your assistant using the checked sources. The original conversation stays in its tab.

**Explore several files.** Open their folder with **File → Open…**. Choose **More (…) → Explore** to open your question in the Assistant tab. The same menu lets you hide or resume Explore. You stay in Read, Edit or Compare. The first time, you can start with the whole document. Ask a question in **Assistant** or choose **Sources** to see related pages. For a new selection, **Review → Explore Selection** asks for the same explanation as the button beside the text. Use ⌥⌘E to resume a hidden investigation. If you inspected the selection through **More** first, choose **Explore** beside the same text to ask about your checked sources. Once you have an answer, choosing it again resumes the chat.

**Keep a review open.** Look for the review name and filename in the tab bar. From a review or Explore, click a source filename, follow a local link or choose a Markdown file in **Files**. The reader opens it in a neighboring tab or returns to a matching tab. Choosing a changed file in a pull request opens its comparison beside the review. Open more sources from the original **Explore** tab. Switch tabs to compare them or use **Back** (⌘[) to return to the passage. Your checked passages and unsent reply stay in the original tab. If you follow another link, step back to the source first. From there, **Back** takes you to Explore even after you switch to Compare or Edit. An unsaved edit stays in the source tab. Return to that tab to finish it.

If a source has changed or is now excluded from the folder, Explore keeps your answer open. Check the folder and start a fresh search to see current sources.

**Pause before sharing.** During a local search or while Explore looks for an assistant, choose **Stop** beside the progress message. Your selection stays available and any pending explanation stops. Use **Check again** to refresh the sources. Check the passages before requesting an explanation again.

**Keep a question open.** Switch between **Outline**, **Notes** and **Assistant** without leaving Explore. Return to **Assistant** to continue typing. Choosing a different passage while reading leaves your question alone. To start over, select the new text and choose **Explore** beside it. If that would replace a conversation or an unsent question, the app asks first. In a Git comparison, select text on either side. Related passages come from the current folder even when you start with an earlier revision. When comparing an unsaved draft, select text on the **Draft** side. Selections in a draft preview can include unsaved wording just as they can in Edit.

**Pick up where you left off.** Choose **Sources** to inspect the passages, then **Back to chat** to continue. Expand Explore to see both when space allows. If the expand button is missing, hide Files or widen the window. Showing Files again can return you to a single column. Your conversation and checked passages stay together. Press **Escape** to collapse an expanded view, then again to hide Explore. Return with **Review → Resume Explore** (⌥⌘E). Each tab has one investigation. Closing the tab or removing folder access clears it. To keep a question until you quit, [leave a comment](#leave-a-comment).

**What does this change for me?** With a folder open, select a phrase and choose **Explore**. In ordinary prose, Explore uses the sentence around the words you marked. In tables, headings or selections across lines it keeps just your selection. Your Mac checks for related passages in other files. Explore highlights shared wording. Check what each author means by it. **Other matches** keeps weaker leads available. Follow a filename to read the original. Finding matches works offline. When you select a sentence near the end of a long paragraph, the search gives that sentence priority over the opening words.

**Choose what to share.** When a question depends on several pages, Explore checks matching passages alongside your selection. One page might say who approves a request and another where to send it. Open **Sources** to check that both are included and apply to the same situation. Similar product codes, dates or audiences can change the answer. If a rule is missing, try the wording used in the original document. Your selected assistant uses those passages to answer. The number in **Sources** includes your selection. With one related passage you’ll see its filename instead.

**Review sources first.** For a new investigation, select text and choose **More (…) → Explore**. This sends nothing. If it resumes an earlier conversation, open the document in a fresh tab first. In **Sources**, uncheck unrelated passages or check another under **Other matches**. Choose **This passage only** to leave out all related passages. **Restore sources** brings back the checks you just cleared. Check the version, date and audience before asking. To find files that a proposed change might affect, use **Find Related Files…** in Assistant.

1. Check **Sources** before sending. The provider receives your marked words, the sentence shown there when available and the checked passages. In chat choose **Explain passages** or type your question. If prompted, review what will be shared and choose **Send Once**. A [provider allowed in all chats](#control-sharing-across-documents) can answer about these saved passages immediately. Choosing **Explore** beside a new selection requests the explanation using the suggested passages. Opening Explore from **More**, checking passages and returning to a conversation send nothing. If you stop while Explore is looking for an assistant, the selection stays available. Review the sources before choosing **Explain passages**.
2. Read the short explanation, then follow a numbered citation to check the rule and any exceptions. Check who the rule applies to and when. A citation can lead to the right sentence even when the answer misreads it. If the reply is partial or missing, open **Sources**, include the relevant passage and ask about one detail at a time. Use **Back** (⌘[) to return.
3. Reply in the same chat to clarify a decision. In the composer you can change assistants and [choose a model](#choose-a-model) where available. Each provider has its own conversation.

**Adjust the evidence if needed.** Click a checkbox or press **Space** on a result. Clear all checks to ask about the selection alone. The saved files can total up to 512 KiB. Each file counts once. You can include several passages from one file. If you change the evidence after a reply, review the new scope before starting over. After installing a supported provider or changing a source, choose **Check again**. After small edits to saved excerpts, **Check again** can open the updated passages in a separate tab. Check the wording before sending again. If the text moved ambiguously, grew into several lines or changed substantially, select it again.

**How do I update two files together?** When **Suggest edits** is available, make sure the relevant passages are checked. In chat, choose **Suggest edits** and describe your decision. Drafts, earlier versions and diagram excerpts are for questions only. If the files use different conventions, give the exact wording for each one. For example, “Change the closing time to 19 h 00 in the French notice and 19:00 in the Spanish notice.” Check the filenames and each replacement. Look for a note when a separator between numbers changes, such as a colon replacing the French “h”. If a change is missing or incorrect, cancel the review and clarify your request. Applying the selected changes opens editable drafts. You can undo in each file before saving. Choose **Save and check** to save the approved drafts together. If another app changed a file, review that file before retrying.

**Do the saved pages agree?** Return to the original Explore tab. The earlier answer still refers to the previous wording. Choose **Check again** at the top of the conversation. When the edits can be matched, a fresh tab opens with the revised passages selected. An unsent question stays in the original tab. Inspect them, then ask “Do these instructions now agree?” and follow both citations. Opening the tab sends nothing. If Explore cannot identify the same passages, select the revised text again.

### Check the impact of a proposed change

Open a folder with **File → Open…**. In [Atlas](../Examples/Atlas/README.md), open [rollback.md](../Examples/Atlas/operations/rollback.md) and select “above 2%”.

1. Choose **More (…) → Explore** to inspect matches first. Choose **Explore** beside a new selection to request an explanation. A link tells you where the author pointed. **Similar wording** and **Similar topic** are suggestions. Each result shows a passage, the file it came from and why it appeared. File links can be elsewhere in the document. Check the release, audience and status before relying on a match.
2. With two or more matches, choose **Show relationship map** to see how the files connect. Solid lines show links. Dotted lines mark possible matches. Look for a shared value such as **2%** beside the filename. **Show passage list** takes you back with your checks intact. Select a result to read its exact words. Choose **Open Source** to inspect the file. Use **Back** to return. Check the rollout instructions and the decision record. An old incident can help explain the rule without prescribing the current response.
3. Optionally open the chat and ask “What happens at exactly 2%?” Compare the answer with the drill table and the decision record. After changing a source, choose **Check again** or select the revised passage if the pin changed.
4. In **Edit**, change “above” to “at least” without saving. Choose **Review → Review Impact** to look for other instructions that may need attention. Open a source and use **Back** (⌘[) to return to the unsaved draft and your checked passages. Recheck any changed passages. Compare the formula, table, diagram and training instructions before deciding which ones to update.

Finding and reading related passages works without a provider account or Apple Intelligence. Your Mac checks links, names, exact values and nearby wording in the open folder. When macOS has a sentence model for that language, it also compares meaning. This stays on your Mac whichever assistant you choose. A partial-results message means some files or passages may have been missed. **Check again** keeps checks on unchanged passages even if the order changes. Review any new matches yourself.

In this fictional drill, 12 of 600 requests failed during the minute starting at 09:01 UTC. That’s exactly 2%. If equality counts, the fifth complete minute ends at **09:05 UTC**. The original rule resets the count and triggers at **09:07 UTC**. Confirm which rule is intended. Leave historical accounts intact.

The search skips hidden files and nested repositories. Choose **Check again** after saving or renaming files.

## Find text

To find a rule across documents, open its folder. Select a phrase and press **⇧⌘F** or choose the magnifying glass beside **Review documents**. You can also choose **Edit → Find in Folder…** and type a phrase or filename. Results follow shortly after you stop typing. Press **Return** to search at once.

Results use saved pages on this Mac. Search for discussions separately in **Comments**. The highlighted words show what matched in a filename or line. Click a result or use **↑** and **↓** to choose one and **Return** to open it. If the match is hidden in Markdown, such as a link address, you’ll see the source text in a read-only view. Return to the results tab to try another match. If the search is partial, choose **Search the next pages** when available. If a source changed or you stopped searching, choose **Check again** or press **Return** in the search field to refresh. This search works without an Assistant.

Choose **Find in Document** in the toolbar or press **⌘F** and type a phrase. To search for selected text, press **⌘E**. In a split comparison, click the version to search first. The same shortcuts work when you compare an unsaved draft. Find defaults to **Current**, or **Previous** for a removed file. Switching files clears the query. Returning from Edit to the same file keeps it.

Find ignores case and accents, so `cafe` also finds `Café`. Press **Return** or **⌘G** for the next match and **Shift-Return** or **⇧⌘G** for the previous one. Search wraps. A **0** means there’s no match. The document keeps your previous selection. If a long search leaves no room for the count, pause over the search field to see it. A count of **999+** means you can keep searching or narrow the query. Press **Escape** to clear the search and return to the text.

Click the draft, an Assistant reply, a review preview or a GitHub review before pressing **⌘F** to search just that view. In the draft, use **Edit → Find and Replace…** (⌥⌘F) to change matches.

## Inspect images and diagrams

Move the pointer over an unlinked image or Mermaid diagram to reveal its controls. They float over the image and disappear when the pointer leaves. Tabbing to the media also reveals them for keyboard navigation. Zoom with **+** and **−**, a pinch, or ⌘ and the scroll wheel. Drag to pan the enlarged content. Double-click or choose **Zoom to Fit** to see the whole item again. Ordinary scrolling over inline media continues to scroll the document. On a small image, open the ellipsis menu for the same actions. You can also Control-click media.

To copy an image or diagram, Control-click it and choose **Copy**, or focus it and press **⌘C**. To copy the Mermaid source instead, switch to **Source** in Edit.

Choose **Open in Separate Window** to inspect the item alongside the document. The inspector centers the whole item and fits it to the available space as you resize the window. After zooming manually, the percentage shows the scale when there’s room. Resizing keeps that scale. Use **Zoom to Fit** or press **0** to resume automatic fitting.

Use the item's **Toggle Full Screen** control to fill the screen. If you enter from the page, leaving full screen takes you back to the page. If you enter from a separate inspector, leaving full screen takes you back to that inspector.

With the media canvas focused, use the arrow keys to pan, **+** or **−** to zoom, **0** to fit, and **F** for full screen. **O** opens inline media in a separate window. Some embedded previews only support zooming, panning and copying. In a narrow window, look for the ellipsis button below the diagram. Images wrapped in a Markdown link open their link.

Keep relative image files alongside the Markdown file or in one of its subfolders. For example, `![Trail profile](Assets/Trail%20profile.svg)` refers to an image inside an adjacent Assets folder. For SVGs, use static, self-contained files. The reader keeps the original colors. Supply a light and dark version in a `<picture>` if the artwork blends into the page. SVGs that reference other files, scripts or web resources are blocked. Give them useful alternative text.

Write diagrams in fenced code blocks labelled `mermaid`. Supported diagrams render locally and stay sharp when enlarged. If a statement can’t be rendered, check the message above the source. Line numbers start inside the fence. A preview may appear alongside the source when the app uses its own styling or disables an action.

Markdown Viewer opens Markdown files up to 32 MiB. Keep local images under 64 MiB. The reader skips special files and images exceeding 64 megapixels across all frames, 1,024 frames or 32,768 pixels per side. When an image is unavailable, its description can still explain what it shows.

In Read or a rendered comparison, choose **More → Load Remote Images** to load missing HTTPS images. Hover over the command to see the hosts. Repeat to retry failed images. The host can see the requested URL and your IP address. Quick Look shows alternative text without contacting image hosts. Version 0.5.1 still requests images automatically, including in Quick Look. Remote images must be at most 10 MiB. Use a public HTTPS hostname without embedded credentials. The app checks redirects too and skips IP literals and local names such as localhost. Other document content remains readable when an image is unavailable.

## Work through comments

If a guide says “Wait 20 seconds”, you might wonder when the clock starts. Write that question beside the sentence and keep reading. You can decide later whether to ask a teammate, change the text or keep it for yourself.

- **Notes** in the inspector follows the current file.
- **Comments → This session** (⌃⌘2) collects private comments across the folder you opened. If you opened one file, it shows only that file’s comments.
- **Comments → PR number** shows team conversations when you have a pull request open. [Posting a comment](#send-a-question-without-changing-the-document) and [resolving a thread](#respond-to-pull-request-feedback) are separate actions.

### Leave a comment

Drag across a passage and choose **Comment** beside the selection. With text selected, you can also press **⇧⌘M**. For the whole file, choose **Review → Add Document Comment…**.

If you selected a passage in Work and opened an empty **Comments** list, choose **Comment on Selection…** to start writing beside those words. Choose **Work** to return without starting a comment.

Hover over a shortened quote to see the full selection. Type beside the passage. **Return** adds a line. The lock means **Private Note**. A speech bubble means **Question**, **Change** or **Preserve** can go into your [review preview](#prepare-a-review). Click **Save** or press **⌘Return** to keep the comment until you quit. Saving sends nothing.

### Follow up on one question or several

Choose **Comments** (⌃⌘2) and **This session**. Earlier highlights you [imported](#what-lasts-when-you-quit) appear as **Saved passage**. Choose **Add Comment** to turn one into a question.

**What should last?** Private comments and topics disappear when you quit. To keep a conversation, select the comments you want to share, choose **Prepare PR comment** and check the message before sending. GitHub attributes it to your signed-in account. To keep a decision in the knowledge base, review the edit, save the document and include it in a commit.

**By topic** groups comments by subject. The app starts with the section heading or words from the comment or passage. Switch to **By file** to browse paths and linked requests. Search by topic, filename or wording.

For example, check a question in the setup guide and another in the runbook. Choose **Set Topic…** and enter “Request timeout” or pick an existing topic. To move one comment, use **… → Set Topic…** on its row. Use **… → Rename Topic…** beside the topic to rename the comments shown together. Check the selected count if you’re filtering. **Use Automatic Topic** restores the suggested grouping. These topic changes last until you quit.

1. Check a comment to select it for a group action. Click its document link to revisit the sentence or choose **Explore** for related passages. With the row focused, **Space** toggles the checkbox and **Return** opens the source. If you have an open draft of the file, the app looks for the passage there. Check the original quote if the wording has changed. Choose **… → Edit document** to make the change yourself. For a saved suggestion with supporting evidence, **Review suggestion** checks both pages again.
2. Choose **Ask Assistant** for one question or **Ask about topic** for the visible open comments in a group. To choose a different set, check the comments you want across files. A dash in the topic checkbox means some comments are selected. Click the checkbox to select the group. When several groups are shown, **Select All** selects matching comments. Changing the search or status clears your selection. If the app is still looking for an assistant, choosing **Stop**, switching tabs or editing the prepared question cancels the queued request. Check the recipient and question before sending again.
3. If Assistant needs a decision, type your answer in the same chat. The proposal stays with this discussion in this tab. A new discussion about the same files starts separately. If a selected comment changes, copy any unsent wording, return to **Comments** and select the current comments again. Only edits matched to exact passages appear for approval.
4. For your own files, check the proposed changes. **Private topic** starts with the shared topic when there is one. Enter a name to group the approved edits or leave it blank to keep each comment’s topic. Choose **Open drafts**. With several approved drafts, **Save and check** saves the matching drafts together and checks the files on disk. If one save fails, earlier saves stay in place. Check the named files and retry the remaining drafts. For an optional second opinion, choose **Recheck saved changes** in the original conversation. [Review the saved changes by topic](#review-saved-changes-by-topic) before sharing. During review, use the answer to prepare feedback.
5. Choose **… → Done for me** to put a local comment away. Switch **Open** to **Done** to find it again and choose **Reopen**. This leaves discussions on GitHub alone.

**Accepted in draft** and **Adjusted in draft** record what you chose. Undoing the edit leaves that private record in Comments. Check the saved file before assuming the change is still there.

**What does Assistant see?** For proposed edits, the selected comments go with their saved documents. This can include text outside the quotations. Check the sharing preview before sending to an external provider. If you’re looking at an earlier version or reviewing someone else’s work, Assistant can help draft a reply from the saved comments and quotations. Check the current wording before you use it.

### Send a question without changing the document

In a connected GitHub project, select comments and choose **Prepare PR comment…**. For one comment, point to the row or focus it with the keyboard. The same actions are in its **…** menu. Check the destination. A private note starts with an empty message to the team. Write a new question or choose **Use comment text**. Review requests start with a copy you can edit. Give each selected comment a message to enable **Review preview**. Closing the sheet discards unsent copies.

Inspect the messages and matching lines in the preview. Include any unmatched messages in the summary only if you want to share them. **Submit Review** publishes the review. **Create Pending Review** sends it to GitHub for you to finish there. Both keep the original comments in this session until you quit.

If you’ve already made the fixes, save the files you want to share and choose **Pull Requests**. When no review is open, **Changed files** lists local Markdown changes found in your checkout. Click a file to inspect it. Choose whether to create a request or update your own, then check every file you want to send for unrelated edits. You don’t have to send the comments that prompted your changes.

### Make several comments

To open a comment box each time you select a passage, choose **Review → Auto-open Comments** and pick one of these actions. This shortcut works in both Read and Compare.

| Mode | Type selected for you | Example |
| --- | --- | --- |
| Take Private Notes | Private Note | Check this on my older Mac. |
| Ask Questions | Question | Does the installer support macOS 26? |
| Request Changes | Change | Add the minimum macOS version here. |
| Mark What to Keep | Preserve | Keep this example for readers using the older installer. |

**Notes** opens on the right. Drag across text and the comment box opens immediately. If the selection controls are already visible when you choose a mode, you can start typing for that passage right away. You can change the type for just that comment. Choose the next document on the left to continue reviewing. Choose **Done** or **Auto-open Comments → Off** to stop opening the comment box automatically.

In a Git comparison, select text in either **Previous** or **Current**, in raw or rendered Markdown. The comment belongs to that revision. In a mixed inline comparison, switch to side by side to comment on crossed-out text. If the whole file was removed, either layout lets you comment on **Previous**.

### Edit, resolve or delete

- Click a margin bubble to edit its comment beside the passage. If several comments share a line, choose one from the bubble. In **Notes**, select an item and choose **Edit…** just below the list. You can also double-click the item or press **Return**.
- Choose **Resolve** to hide the marker and keep the comment in **Notes**. Choose **Reopen** there to bring it back.
- To remove a comment or highlight, click the trash button beside its entry in Notes or in the editor. You can also select the item in **Notes** and press **Delete**. Confirm the deletion.
- If an external edit moves a passage, reopen the file. If you see **Passage unavailable**, switch to **Read**, select the note in **Notes**, select the intended text and choose **Review → Attach to Selection**.

To [bring in earlier notes](#what-lasts-when-you-quit), open the original document first.

## Prepare a review

1. Choose **Review → Prepare Review…**. Open requests in the active scope start selected. Branch review uses requests tied to the compared revisions. A waiting agent sees only the requested file’s feedback when you send it. Clear a checkbox or press **Space** on a row to leave it out.
2. Read the **Overview**. **Linked requests** keeps related passages together across files. The rest are grouped by file. Optionally add a focus such as **Consistency**. Select a request and switch to **Markdown** to see its exact path, excerpt, ID and comment. Switching back keeps the same request selected.
3. Choose **Copy Markdown** for the clipboard or **Export…** to save a separate file.

If two requests belong together, select one in **Notes** before preparing the review. Choose **Review → Link to Another Request…**, select the other request and click **Link**. It can be in another file. When the only other request is already linked, **Linked requests** shows both comments. Choose **Done** to return. The Markdown lists the related request’s ID only when both requests are selected. Use **Unlink Request** on the first request to remove the link.

If **Notes** shows **Agent waiting**, selecting a passage opens a **Change** request. Choose **Preview feedback…** to check the requests for that file. Choose **Back** to keep editing while the agent waits. **Return Feedback** sends the selection to the waiting process, which may pass it to its model provider. If there are no open requests, choose **Finish Review** to send just an acknowledgment, or **Cancel** to return to the file. Use **… → Cancel request** to stop. See the [local agent guide](agent-review.md) for Terminal and MCP setup.

When you send a copy of a private comment, return to **Comments** to see its GitHub link. A draft can still be waiting on GitHub. If you see **Check delivery**, open the link before sending again. Sharing never closes the private comment.

## Check changes after a review

When you copy or export a review, return feedback or send a review to GitHub, the app holds the available text of the relevant files in memory. Compare later edits before you quit, even outside Git. Look for **Files changed since handoff** at the bottom of **Notes**.

When two requests were linked and included together, a later change to either passage puts both decisions back up for review. Expand your check to the linked file before resolving the request again. Decisions on unrelated passages stay in place when their evidence is unchanged.

1. Choose **Review → Check Changes…** after your first handoff. Its date appears in the sidebar. If you have several reviews, use the date menu to switch between them. Compare **At handoff** with **Now**. Use **Compare File** to inspect the full Markdown or **Refresh** to read the files again. If you received a JSON reply, use **Import Responses…** and verify each reply against the file.
2. Choose **Resolve** or **Keep Open** for each request. Under **Other changes**, mark edits outside the requested passages **Reviewed** or **Flag for Follow-up**. **Next Unchecked** moves to another undecided item. These decisions leave the files unchanged.
3. Choose **Follow-up** to preview outstanding requests and flagged edits, then **Copy Follow-up** or **Export…**. The original snapshot is available until you quit.

If a request has changed or become unavailable, check it in **Notes** before preparing feedback again. Follow-up leaves those requests out. If a review changes in another window, check the latest decisions before copying or exporting.

**When an answer depends on another file**, select the request in **Check Changes…** and open **Tracked sources** beside its heading. Choose **Track source files…** and select the supporting Markdown files. The app holds copies in memory until you quit, up to 12 files and 512 KB in total. You can set a review date or ask the app to look for new mentions. Refresh to see a changed source, a missing file or a review that’s due. Compare the source before deciding again. A new mention is a suggestion and leaves your decision intact.

**Delete Review…** removes the selected session snapshots, responses and decisions. Your documents, notes and previously shared copies remain.

To document a decision, select a resolved request in **Notes** and choose **Review → Create Decision Record…**. Check the request and document name, enter a title and rationale, switch to **Markdown preview** to check the proposal, then confirm that you verified the fix. Use **Save Proposal…** to create a new Markdown file. The proposal includes the request and its file path. To leave a question for the next reader, add a shared review question. It becomes an unchecked Markdown task. Use links relative to the new file and check that the question is safe to share.

## Open in an editor

Choose **Edit** to [write in Markdown Viewer](#write-markdown). To use another app, choose **More → Open in Editor** or **File → Open in Editor**, then pick an app. If yours is missing, use **Choose Editor…** to find it. The next time you open the list, your last editor appears first with a checkmark.

## Review Git changes

A local Git checkout works without GitHub. History, changes and local branches belong to the nearest checkout. Pull request actions require a supported GitHub.com **origin**. After configuring one, switch back to the reader to refresh. The local Atlas demo has no remote.

**Prepare Review** (Feedback vorbereiten) gathers open feedback to share. **Check Changes** (Seit Übergabe prüfen) checks files against a saved handoff. For Git changes, use **Compare** (Vergleichen).

For a saved file in a Git project, choose **Compare** on the file bar or press **⇧⌘D**. If the panes say **Last saved** and **Draft**, you’re [previewing unsaved edits](#write-markdown). Save them first to review Git history. Choose **Read** to return to the document. To start at the first changed file with local highlights visible, choose **Review → Review Changed Files**. Selecting text still lets you copy it or add a comment.

- **Comment on a passage** by selecting text in **Previous** or **Current**. Use **Comment** or ⇧⌘M in either view. In a commenting mode, dragging opens the editor immediately. Choose the type and save with ⌘Return.
- **Click a colored band** to go to that change. To **comment on the whole change**, move from the band to the speech bubble with a plus beside it. With the keyboard, navigate to the change and choose **Review → Comment on Change…** (⌥⇧⌘M). Additions and replacements point to Current. Deletions point to Previous. For feedback about the old wording of a replacement, select it on the left.
- **Revisit feedback** from a margin bubble or **Notes**. The revision label tells you which version the comment refers to. Following a note can reveal Previous or switch one pane to raw Markdown to show a link address. If the underlying revision has changed, verify the passage before reattaching it. Choose the next file in **Changed files** on the left.

In a narrow window, choosing **Side by Side** can temporarily hide Outline, the empty Assistant or the file list to make room. Use the sidebar buttons to bring them back, or switch to **Inline** to restore the previous layout.

In inline view, select current text only. Switch to **Side by Side** for deleted text or a selection that mixes versions. If the comment button is missing, try selecting a smaller passage or switching to raw Markdown. Saving a comment leaves both files untouched. You choose what to include in a review before sharing it.

Files in a Git checkout show their change state directly in the tree. Start in **All files** to read even a modified document. Choose **Changed files** in the file filter and select a file to compare it. Selecting an unchanged document in **All files**, **Recents** or **Favorites** returns you to reading. Compare opens **Assistant** on the right when it fits. Opening Assistant sends nothing. For a list of changes without AI, choose **Review → Show Change Highlights**. Choose **Analyze Changes** or ask a question when you want an interpretation. You can still switch to Outline or Notes. **Read** restores your previous inspector. The left sidebar stays closed if you hid it.

Hover over a tick to bring nearby dates into focus without moving the selected version.

### Compare with your last visit

In Read, choose **Review → Changes Since Last Visit** or the clock in the document timeline. It appears when Git can recover the exact earlier text from the same checkout, branch and path and that text differs from today’s copy. If you are looking at an older version, return to the latest version to use the clock. An unsaved draft, a rename or a revision outside the loaded history may leave no match. A visit records what was open. It never marks a review complete. **File → Open Recent → Clear Menu** clears these markers.

### Trace a change through time

In **Read** or a local **Compare** view, look for a ruler at the bottom of the page. It appears when the file has at least two versions in your local Git checkout. Saved edits count as the newest version. A new, untracked file or a file with only its first commit has no earlier version to show.

![The fifth of seven Atlas revisions sets a 15-second timeout. Teal clocks mark rollout.md and its folder, and an orange pencil marks the modified file.](../site/assets/read-history.webp)

- Scroll over the ruler, drag the blue marker or focus it and use the arrow keys. Hover over a tick to see the date, author and change description without switching versions. Expand the ruler to keep those details in view. A teal clock marks the file and its folders while you view a revision. The colored Git markers still show actual changes.
- Select text in the latest version to follow just that paragraph. The ruler switches automatically if it can trace at least two versions. Choose **File** to see all changes again. For a question with a traceable source, choose **… → Question History** in Assistant.
- **Return to latest version** brings back your selection. Collapse the details to keep just the ruler. It appears automatically when history is available. Browsing leaves the files on disk untouched. Links and local images use files in your checkout relative to the historical path.
- Choose **Compare** at an earlier version to see what changed then, ask Assistant or comment. Finish any pending question or comment before switching revisions. **Last change** jumps to the latest change to this file. Choose **Edit** there to work on the local copy.

![Codex explains that ATLAS_TIMEOUT increases from 20 to 30 seconds per copy attempt beside the diff](../site/assets/timeline.webp)

History comes from the current branch’s first-parent path and the file on disk. It skips unrelated edits and follows recognized renames. **Partial** means the available history was limited or a passage could no longer be identified reliably. If no match is reliable, check the file history. Unsaved drafts and macOS backups are outside this timeline. Branch and pull request comparisons keep their selected revisions.

The two selectors below Files answer different questions.

- **Previous** is the target, such as `origin/main`. The left page starts at the last commit shared by both branches.
- **Current** is the source you want to review, such as `origin/feature/rollout`. The right page shows the committed version on that branch.
- **Working Copy** returns to your own branch and its **Last Change** comparison. Historical revisions show their dates in the selectors.

Choose either branch first. The other side starts with your checked-out branch. Both selectors list local and fetched remote branches. If you choose the opposite side’s branch, the sides swap. If Files is hidden, use **View → Comparison baseline**. For newer branches, fetch in your Git client, then choose **View → Refresh Changes**.

Choose a layout at the top of the comparison or from **View**. The center controls apply to both sides. Use the arrows to step through changes or open the **Change list** to pick one.

- **Side-by-side comparison** starts with both pages formatted. **Previous** is on the left and **Current** is on the right. Each heading has its own **Rendered Markdown** (document icon) and **Raw Markdown** (code icon) switch. For example, switch only **Current** to raw to inspect a changed link’s address while reading the earlier page. A missing version has no active switch.
- **Inline comparison** combines both versions on one page. Additions are underlined and removals are struck through. It follows the rendering of **Current**, or **Previous** for a removed file. Switching back to side by side restores each page’s setting.

**Raw Markdown** preserves delimiters and shows emphasis, strikethrough, underlines, link labels and inline code. Copy a passage and its Markdown comes with it. A raw pane shows image links and diagram source without loading that media.

To use the same rendering on both sides, choose **View → Rendered Markdown** or **View → Raw Markdown**. Changing rendering in the inline view also sets both sides. The window remembers your layout and rendering choices as you move between documents or hide and reopen Changes.

If someone saves a new version while you’re writing a comment or asking Assistant about a change, the comparison stays on the version you were discussing. Finish the discussion to let it refresh.

Green bands widen toward additions. Red bands narrow where text was removed. Blue bands join rewritten passages. Hover over a band for a description or click it to jump there. Use the change list and arrows to move between edits. Within a changed passage, stronger shading marks changed words. Code panels keep their syntax colors.

The pages scroll together. Long edits and different line wrapping can put corresponding lines at different heights. Rendered pages load relative images from your working copy. Back and Forward remember the comparison and reading position.

In a rendered comparison, select **Document properties changed** in the change list. When the reader can match fields, **Changes** shows the earlier and current values together. Look for the full field name, such as **international › deadline**. Choose **Previous** or **Current** to inspect the full list and expand nested groups. For differences in comments, spacing or headers the reader can’t match, compare the Markdown source.

When one page shows raw Markdown, look for YAML changes in the source. The **Changed files** list includes added, changed, renamed and deleted Markdown documents for this comparison. Selecting a file opens its comparison and keeps both selected branches. A comparison with your working copy follows a save or commit made in another app when you return to Markdown Viewer. Use **View → Refresh Changes** after fetching an updated target branch, or to list files added to a folder outside Git. Refreshing keeps your place in the open file. When you choose another file, the comparison reports progress instead of showing the preceding file’s revisions, and the tree updates to the selected target. Click **Read** or press **⇧⌘D** again to return to reading. The original reading position is restored. Files unavailable in the working copy can still be reviewed using Git, but Open in Editor and Share are unavailable for them.

### Submit a GitHub review

For a GitHub.com project with an SSH or HTTPS `origin`, install [GitHub CLI](https://cli.github.com/) and sign in with `gh auth login`. Fetch the latest changes in your Git client. You can stay on your own branch.

1. Open the checkout folder or a Markdown file inside it. Select **Pull Requests** on the left and choose an open PR. If you already have the number or URL, press **⇧⌘P**, enter it and press **Return**. Select a passage on either side and choose **Comment**.
2. Choose **Review → Prepare Review…** and select the requests. Choose **GitHub PR…** to check the account and destination. In a PR comparison, **⌘Return** opens this preview. Nothing has been sent yet.
3. Add a summary if you like. Switch between **Preview** and **Markdown** to check the exact files, lines and wording. Press **⌘F** in the preview to find a passage. Comments without a matching line stay out unless you include them in the summary. Private notes and focus instructions stay local.
4. To offer a replacement, choose **Suggest Changes…** and a matching **Current** comment. Edit the complete lines, keeping the surrounding text you want to preserve. Choose **Add Suggestion** to attach the change. Clearing the replacement changes the action to **Suggest Deletion**. This asks the author to remove those lines. To withdraw it before sending, choose **Remove Suggestion**. Closing the sheet discards unsent replacements.
5. Choose **Submit Review** to publish the comments together. This leaves approval and change requests to you. To finish later on GitHub, select **Save as a pending review instead** and choose **Create Pending Review**.

If the comparison changed, reopen the PR and check the new version. If GitHub already has a pending review, choose **Open on GitHub** to finish it. If GitHub didn’t confirm delivery, check the pull request there before trying again. If GitHub rejects the review, your summary and suggestions stay in the sheet. Correct them and submit again. Delivered requests are unchecked. Your local notes stay open. Without a signed-in GitHub CLI, use **Copy Markdown** in Prepare Review to share selected feedback manually.

### Review the important changes first

1. Open a comparison. For a model review, choose **Analyze Changes** or **Analyze Pull Request**. To navigate the Git edits without using a model, choose **Review → Show Change Highlights**.
2. These highlights list Git changes in document order and work offline. The labels describe the edits. They don’t judge urgency. Choose an open card to jump to that change and see its actions. Reviewed and dismissed cards expand in place. Click a change such as **ATLAS_TIMEOUT · 30 → 60** to see both passages. Scroll through the full list or step through it with the arrows. One excerpt can represent several edits. Use the full comparison for context.
3. Choose **Show** to find the passage or **Comment** to open its editor. If a link address is hidden, the reader switches that pane to Markdown. A removal opens on the previous side.
4. Click the circle to mark a highlight as reviewed. Choose **… → Dismiss** to set it aside. Select the card again and choose **Reopen** to bring it back. Checkmarks are private to this window and revision. They never approve a pull request or close a discussion.

**What changed for readers?** Choose **Analyze File Changes…** in the highlights or Review menu. This uses the file’s changes even if you have text selected. Analysis starts immediately when sharing is allowed. Confirm an external sharing request if prompted. Follow numbered references to confirm values, units and changed steps. **Diff excerpts** means only complete sections of a large comparison are included. Check the full diff for omissions.

### Review a specific pull request

Press **⇧⌘P** on the welcome screen or in **Read** or **Compare**. If prompted, select your local checkout or a folder inside it, then click **Choose Repository**. If you already have the repository open, you can also expand **Pull Requests** in the left sidebar and select a title or **Number or URL…**.

Search open requests by title, author or branch. Choose **Changes** or **Comments**, then double-click a request or select it with the arrow keys and press **Return**. To go straight to a request, paste its GitHub.com URL or enter `42`, `#42`, `pull/42` or `owner/repo#42`. The app suggests a PR when exactly one matches the current commit. Choose **Open PRs** to return from comments to the filtered list.

If the versions aren’t on your Mac yet, **Download and Compare** can retrieve them for a request from the same repository without switching branches. Comments on someone else’s work are feedback. To update a request, sign in as its author and open the matching branch.

**Start with the PR overview.** Look for review comments, replies and changed files in the main area. The question and latest answer appear together. Expand **Earlier replies** for the rest. **Refresh** checks for new comments on these revisions. If a colleague pushed new changes, reopen the PR. Choose a file to see its comparison. **Done** returns to the current diff. Choose **Review → Changed files in PR #…** to return to the report. Choose **Analyze File Changes…** to review that file with your assistant. The overview itself sends nothing to a model.

### Resolve a conflict in a pull request

Open the request in **Pull Requests**. You can read comments and changes while the overview checks the two versions. If you opened only part of the repository, choose **Check both versions** to include the saved revisions of the whole repository on this Mac. You can keep reviewing without it.

1. Choose the decision in the overview, or select the affected wording on the current side and choose **Review conflict**. In the fictional Atlas exercise, the question is whether exactly 2% counts. The same counts lead to a first action at 09:05 or 09:07 UTC.
2. Read both alternatives. **Compare passages** opens the exact source versions. Use Back to return. **Keep both edits** appears when the changes can be combined. You can also write your own version. **Explain this choice** shares the three displayed versions with your chosen assistant under its current permissions.
3. Unsure which rule applies? Choose **Ask the team**. Check the draft in the existing discussion or PR conversation before sending. If you already have a draft, copy the new message without replacing your work.
4. Choose **Review result** after the last decision. Expand a file under **Changes to the PR branch** to see everything the update brings in. **What reviewers will see** shows the difference still left against the team branch. Click a choice to revise it. Include a suggested correction where available, or explain why a remaining difference should stay. Check the public summary.
5. Check the account, branch and automatic merge setting. **Update PR branch** sends the reviewed result to the request branch. Your local files stay as they were. GitHub may merge later if automatic merging is on. Open the latest version to continue. Use the existing branch checkout action separately if you want to bring the new version to this Mac.

The author needs write access to update the PR branch. A repository maintainer or administrator can also update it. If you’re reviewing a teammate’s work, the branch is protected or it comes from another repository, choose **Prepare a message**. Changes such as competing moves or deletion of an edited file can require help. If delivery is uncertain, choose **Check status**. Retry only when offered. A change to either version can require a new review. **Forget pending update** removes the local recovery copy. Check GitHub first. Forgetting the copy can’t undo a change already sent.

Conflict choices stay in the active review. After reopening a request, check the latest versions again. If you worked offline, reconnect in the same review. With the same account, versions and decisions, your corrections carry over and the app checks the combined text again.

### Turn a team reply into changes

1. Under the agreed answer, choose **Suggest edits from this reply…**. To use an earlier answer, expand **Earlier replies** and choose **Use this reply…**. Resolved discussions are available below the open ones.
2. Check who said what. Include earlier replies if they affect the decision. For example, a shift checklist and desk card might both need the same restart rule. Check the document list and search **Other possible documents** by name or folder. Checked pages stay visible as you search. Verify the list in case it misses an affected page.
3. The discussion’s document is always included. If an open editor blocks the switch, save your work and close the editor. Choose **Check again** to check the files without switching branches. If the pull request has changed, reopen it to see the current discussion and files. Check the named assistant and what it will receive, then choose **Suggest edits**. Your private chat stays separate from the public discussion.
4. Compare the original and suggested wording on each page. Uncheck any changes you disagree with. **Open drafts** checks for newer replies and changes before opening the selected drafts in tabs. You can undo each draft. Nothing has been saved or posted by approving a suggestion.
5. Save the drafts you want. Return to the comparison and choose **Refresh Context** in Assistant to read the saved versions. Ask “Who can restart the handover, and do both pages agree?” Check a numbered reference in each document. If an answer lacks a source for one page, check that page before relying on it.
6. Use **Update Pull Request…** to review and send the saved changes together. Reopen the updated PR. When you’re satisfied, choose **… → Resolve on GitHub** beside the original question. A reply, an approved draft and a resolved discussion are separate actions.

### Which version am I reviewing?

**Compare** automatically sets both sides to the PR’s exact source and target commits. You keep your checkout and any uncommitted changes. To see newer commits after a push, open the PR again. Changing either selector starts a separate comparison. **Read**, **Open in Editor** and **Share** use your local file, which can differ from the PR.

For a PR from the same repository, **Check Out Branch…** appears when you need to switch branches or download missing revisions. If you already have the branch and both commits, choose **Compare**. Check the GitHub account, project, branch names and commit before confirming. The app downloads missing revisions if needed, then creates the local branch, reuses it or advances it without a merge. Switching changes the project files on your Mac. Other PR comparisons keep their pinned revisions.

Save drafts and close the project’s editor tabs first. Commit or set aside local changes, including untracked files. Use your Git client for forks, diverged branches, other worktrees or unfinished Git operations. If the switch stops partway through, check the current branch before editing.

To compare without switching when commits are missing, fetch the target and the PR in your Git client. For PR 42, run `git fetch origin` and `git fetch origin pull/42/head` in the repository, then try Compare again. If the origin is missing, correct it in your Git client and choose **Try Again**.

For a branch with multiple changed Markdown files, open **Review → Show Change Highlights** and choose **Changed files on this branch** or **Changed files in PR #…**. Check the files you want to include in each group of up to five. Choose **Summarize on This Mac**. To skip a group, clear its checkmarks and choose **Skip these files**. Apple Intelligence uses committed Markdown only. Click a file path to compare its exact wording. Choose **Stop** beside the filename to keep completed results in this window. If a summary fails, **Try Again** retries the remaining selected files. A different comparison clears the results. Open unavailable changes individually and check any files that exceed the model’s available space. Local highlights and comparisons work without a model.

**Prepare Review** in a branch comparison gathers open requests verified against the changed Markdown files and revisions. Private notes, resolved items and unrelated drafts stay out. Older notes on Previous that lack a branch identity are still accessible in a folder review. Leave comparison before preparing that review. Always check the account and destination in the GitHub preview.

### Check two changes together

Open a branch comparison. Choose **Check Together…** from the **Review** menu or below the **Change list** in the comparison. Pick the other branch. For a pull request, choose **Load Pull Requests**. The list shows other open requests with a different change for the same target revision.

If there are several matches, type a request number, title, author or branch. Press Return for a single match. **Stop** cancels the check and **Back** returns to the filtered list. If a revision is missing, fetch the indicated request and its target branch, then choose **Try Again**. If the branch or request changed, reopen the comparison.

The **Target** is the version that would receive both changes. **Change 1** is the one you opened. **Change 2** is the one you selected. Compare either change with **Together** and open a source to read the cited lines. **Only together** identifies a problem that first appears when both changes land. For example, one author could remove a page while another adds a link to it. Choose **Draft a question** to edit the suggested wording beside the relevant passage. Open the source and use **Back** to return to your draft. **Copy Question** puts the wording on your clipboard for you to share. Starting another check clears the previous result. If the pull request has changed, reopen it before continuing. When a check compares two exercises, verify they use the same counters. Confirming that changes the suggested question to a specific correction. Any words you’ve already edited stay yours.

A Git conflict, dependent branches, missing history or a partial check can limit the result. Return to Compare for the whole change. The preview leaves your branch, working files, index and GitHub reviews alone.

### Respond to pull request feedback

To answer from the overview, choose **Reply…**. Check the GitHub account and choose **Send Reply** (⌘Return). If you close the reply box, **Continue reply…** restores your text in either the overview or Comments. If the request changes while you’re writing, expand **Drafts from earlier versions**. Read your previous wording against its original version. The new reply starts empty so you can check what still applies. These drafts stay in memory for the same account and request. Closing the workspace can discard them. If delivery is unclear, check the GitHub thread and refresh before sending again.

In an open PR comparison, choose **Comments** and the request number. Read line discussions with their replies together. **PR conversation** includes general comments and review summaries. If a warning says comments or discussion statuses are missing, choose **Refresh** before deciding what’s still open. **Ask Assistant** can help with a discussion. Check which messages are included before sharing. A reply to a general message appears in the main conversation. You can resolve a line discussion separately when GitHub allows it.

Choose **This session** to go back to your private list. For the separate line-by-line view, choose **Review → Pull Request Comments…**. To read another PR’s comments, enter its number and choose **Load Comments**. Search by author, filename or text. Check the suggested wording under **Suggested change**. Choose **Show Full Comment** for the complete message or **Show in Diff** for a matching line or range. Older comments stay readable even when the passage has moved. Select **Only open discussions** to hide resolved threads when GitHub supplies their status.

1. As the author, find a matching **Current** comment. If you need the branch, choose **Check Out & Edit…** in **Review → Pull Request Comments…**. Confirm the branch switch. If you’re already on the right branch and commit, choose **Edit Locally**. The app selects the passage in a separate tab or an open, clean editor. If you already have unsaved edits, choose **Go to draft** to return to them with your selection intact. If the file has changed, **Load Comments** can refresh the discussion for the same pull request.
2. Click the comment above the draft to read it. If it contains a single supported replacement, **Apply Suggestion** changes the selected lines in your local draft. Press **⌘Z** to undo. Choose **Save & Review…** to [review and push the edit](#update-an-open-pull-request).
3. Close the editing tab with **⌘W**. If the comparison still shows the previous commit, reopen the PR. In Comments choose **Reply…**, check the account, write your response in **Live** or **Source** and choose **Send Reply**. Choose **Open Thread** to check an unconfirmed reply. Look under **…** when it appears.
4. When the issue is addressed, open **…** on the first comment and choose **Resolve on GitHub**. **Reopen on GitHub** makes the discussion active again. These actions depend on your permissions. If the controls are unavailable, open the thread in your browser. Resolving a local note affects only this Mac.

#### When one answer changes two instructions

Imagine a shift checklist says to wait ten seconds for a report and a desk card says twenty. A new starter needs to know who to ask, when to start counting and what to do if the report never arrives.

1. **Ask the team.** Open **Comments** and read the full exchange. The overview shows the first question and latest reply. Use **Reply…** and **Send Reply** to share a decision with the team. Asking Assistant leaves the conversation in the app.
2. **Update both pages.** [Start from the agreed reply](#turn-a-team-reply-into-changes). Check that both the desk card and the checklist are included. Review the suggested changes together.
3. **Check the result as a new starter.** Save and [send the two changes together](#update-an-open-pull-request). Reopen the updated PR. Read each page on its own. If an answer quotes wording that appears on both pages, check each original separately. Leave the discussion open if the next step is still unclear.

### Review saved changes by topic

Suppose you clarified the request timeout in two files and changed the retry rule in one of them. You can send both timeout edits together and leave the retry rule for later.

1. In **Comments → This session**, choose **Review** beside a topic with an accepted suggestion. For manual edits, look under **… → Review topic changes**. If the active draft belongs to this topic, **Save & Review…** saves the entire file on this Mac, including edits for other topics. Save any other drafts you want to include first. Choose whether to create a new pull request or update an existing one. Both options start with **Save & Review** when the current draft needs saving.
2. You can also start from the **Review** menu. The topic list opens automatically for matching topics or when the app can separate several edits in one file. For unrelated files, choose **Group by Topic** in the preview. If a change couldn’t be matched, check **Other changes**. A new file goes in as a whole.
3. Click a change to compare **Before this topic** and **After this topic**. Check just the edits you want. Use **…** beside a change to move it to another topic or choose **New Topic** to split a group. This organizes the proposed commits without renaming your comments.
4. Check each **Public commit title**. The app suggests a title from the selected files or an existing section heading. Once you edit it, your wording stays in place. Each selected topic becomes a separate commit. For a new pull request the app suggests a title from the public titles. You can edit it before publishing. The private topic name and comments last until you quit. The checked changes and public titles go to GitHub when you publish. Review the paths and the full comparison before continuing.

### Create a pull request from saved files

**Check what teammates will receive.** When you create or update a pull request from an opened project, Markdown Viewer checks the changes you selected against the saved Git revision. A correction left unchecked on your Mac cannot fix the published copy. Review the passages and use **Include** when offered to add the matching correction. Changing the selection runs the check again.

You can also choose **Close and review fixes…**. If leaving would discard text you wrote for the pull request, branch or commit, choose **Keep Editing** to return to it. Nothing is sent. Save the approved drafts and reopen the review. If a check fails or covers only part of the project, review the gaps or retry. Choose **Continue anyway** only when you understand the warning and intend to proceed. Committing and publishing still require your approval.

Start on the branch that should receive the PR, for example `main`. Its latest commit must match GitHub. Sign in with GitHub CLI and use an account with permission to push. If prompted, update Apple’s Command Line Tools.

1. Save the other tabs you want to include with **⌘S**. Choose **Review → Create Pull Request…**. With unsaved changes in this tab, choose **Save & Review for a New Pull Request…**. This saves the entire active file on your Mac before opening the preview. Cancelling the preview leaves that save in place.
2. Select a path to compare its saved text with the base. New files have an empty previous side. In the file list, check the files to include together in one commit and edit the summary. To separate changes, [review by topic](#review-saved-changes-by-topic).
3. Choose **Continue**. Check the account and base branch, name the new branch and edit the PR title. If the branch name is taken, change it in the same field. Your other choices stay in place. Add an optional description in **Live** or **Source**. Choose **Back** to change the selection.
4. Choose **Create Pull Request**. The app creates and switches to the new local branch, commits the checked changes, pushes them and opens the PR for review. Choose **Open on GitHub** to see it. Unchecked changes and unrelated staged work stay on your Mac.

When creating or updating a PR, check the count of unsaved tabs. To include those edits, cancel, save them and reopen the review. If the initial check fails, **Try Again** repeats the check. If a check fails before the commit, review the retained choices and confirm again. If a file or branch changed in the meantime, **Try Again** loads the current files for another review. Check the selected files again. New files stay unchecked. If a change no longer matches an edit you grouped by topic, select the updated edit yourself. Your summary, branch name, title and description stay with the same review.

If another app changed the file open in your editor, **Reload and Review** brings its saved text into the editor. Compare the changes before confirming. You can undo the reload in the editor.

Only eligible saved Markdown files appear. Hidden files, staged changes and ignored new files stay out. Use a Git client for projects that require signing, hooks or special file conversions. After a failure, keep the sheet open. **Retry Push** reuses the local commits. **Retry PR Creation** checks for an existing PR before sending again.

If the branch is already pushed, choose **Review → Create PR from Pushed Branch…**. Check the account, source and target. Check the suggested **Title** and add a description if useful. Use **Live** to check the formatting or **Source** to edit the Markdown, then choose **Create Pull Request**. If the app can’t verify the pushed commits, fetch the default branch and try again or choose **Continue on GitHub**.

If GitHub confirms the pull request but your browser won’t open, copy the link beside the message and paste it into your browser. The pull request already exists. If delivery is uncertain, check GitHub for the branch and pull request before trying again. **Done** closes the message.

### Update an open pull request

Sign in to GitHub CLI. Check out the source branch of an open PR in the same repository as `origin`. Start at the latest pushed commit. You need permission to push to that branch.

1. In Comments, choose **Edit Locally** on a matching comment. Make the change and press **⌘S**. Return to the PR tab and repeat for other files. Leave the tabs open if you want to keep the comments alongside your work.
2. Choose **Review → Update Pull Request…**. With unsaved changes, choose **Save & Review for an Update…** or **Save & Review…** above the draft when offered. This saves all edits in this file locally, including any you later leave unchecked. It leaves other drafts alone. If several PRs use the branch, open the one you want first.
3. Review the saved changes. Check the selected files, including any approved group. A linked new page needs your approval. Choose **Include linked file** to add it. Click a path or use the arrow keys to compare a file with the PR version. Switch either side to raw Markdown to check the source. Browsing a file leaves its checkbox unchanged.
4. For one commit, check whole files with **Space**, **All** or **None** and edit the summary. If you see topics or want separate commits, [review by topic](#review-saved-changes-by-topic). Check the count and paths. The checkout can include edits outside the PR discussion.
5. Check the repository, PR number, branch, GitHub account and no-reply address. **Commit and Push** (⌘Return) commits the checked changes and pushes them to that branch. Cancelling before this step leaves your saved edits on your Mac without committing.
6. After GitHub confirms the update, choose **Done**. Unchecked edits stay local for a later update. Return to Comments to reply or resolve discussions separately.

After a confirmed update, look for **Reply with update…** on the relevant open thread. Review the proposed message and send it if appropriate. Resolving the discussion is a separate choice.

Save other drafts before opening the sheet. New Markdown files start unchecked. Include only the ones that belong to this update. The review can hold up to 64 MiB of Markdown across both versions of all eligible files. Unchecked new files, staged changes and unsaved drafts stay out of the commit. If a checked file changes, choose **Try Again** to inspect the new version.

A clean file can still be waiting for a push. A warning triangle means delivery needs attention. Once a local commit exists, **Done** closes the sheet and keeps that commit. If delivery fails or GitHub hasn’t confirmed it, keep the sheet open. **Retry Push** checks the branch first and reuses the same local commits with the selection locked. Once the app sees that GitHub received them, retries during this session only check for confirmation. If someone updated the branch, fetch the changes and review again.

Use your Git client for forks, other unpushed commits, staged files, renames, deletions, merges, or projects that require hooks, signing or special file conversions.

### Propose a new file on GitHub

Use this when you’ve written a new Markdown file in a GitHub checkout and want the team to review just that file. The file must contain text, be untracked and unstaged, and be visible to Git. For a file already in the repository, use the [branch workflow](#create-a-pull-request-from-saved-files).

1. In **Files**, Control-click the destination folder and choose **New Document**. Write your page and use **⇧⌘R** to check the Markdown.
2. Press **⌘S** to save in the project. Return to **Read**, then choose **File → Propose File on GitHub…**. You can also Control-click the saved file in **Files**.
3. You can cancel while Markdown Viewer checks the repository. In the preview, check the account, repository, branch and path. Use the page and code buttons beside the filename to switch between the rendered page and saved Markdown. The base is the default branch recorded for `origin`, or your local branch if that default is unavailable.
4. Click **Create Pull Request** or press **⌘Return**. Markdown Viewer adds just this file to a new branch on GitHub and opens the PR. Your checkout stays on the same branch and the file stays untracked. If you see **Pull Request Created** but your browser didn’t open, copy the link and choose **Done**. If creation wasn’t confirmed, check GitHub for the displayed branch and PR before retrying.

If GitHub CLI is unavailable, choose **Copy Markdown and Open GitHub**. Check the path, paste the text, choose **Commit changes…** and create a branch for your pull request. Only the destination goes in the URL.

## Ask an assistant

Open **Assistant** beside **Outline** and **Notes** or choose **Review → Ask Assistant…**. In a compact window it opens in a separate panel. Opening Assistant sends nothing. Check the provider and scope by the message box before asking.

**On This Mac** is the first choice for Explore and other new chats when Apple Intelligence is ready and you haven’t chosen an assistant. Change **Settings → Assistant → Default Assistant** to choose one for new chats, or leave **Last Used** selected to remember your choice. Existing conversations keep their provider.

### Ask about a passage

In **Read** or **Compare**, drag across the words you want to ask about. Choose **[Explore](#explore-a-passage)** for an explanation. To write your own question, choose **Ask Assistant** beside the selection. Check **Selection**, type your question and send it when ready. If a question is already in progress, finish it first.

In a narrow pane, hover over a symbol to see its name. The sparkles open Assistant. The compass beside your selection requests an explanation. With a project folder open, choose **More (…) → Explore** to inspect sources first. When the selection bar appears, press **Tab** or **⇧Tab** to move through its actions. **Return** or **Space** uses the focused action. **Escape** returns to the selected words. If you selected text with the keyboard, use the **Review** menu.

### Review a document with your team

In **Read**, choose **Analyze Document** beside the file controls. If **Assistant** is open, use the same action there with **Document** selected. The selected provider summarizes the saved text and flags things to check. Opening a document or Assistant starts no review. The result opens in an **Overview** tab beside the document. **Assistant → Add context (+) → Check clarity and consistency** also opens its findings there when the source is **Document**. Switch to the filename to read or edit, then return to **Overview** for the findings and chat. Switching tabs doesn’t send another request. If the file changes, refresh the review before acting on earlier suggestions.

- **Check the evidence.** Follow a citation. If a linked page could settle a question, choose **Check with** and the filename in **Overview** to review both saved documents. With several links, use **Check with linked page** to pick one. To include other related pages, add them above the message box and choose **Check Consistency**. To also include the current document’s open private comments, choose **Add context (+) → Review with open private comments**. That command starts a review with the selected provider. Only include comments you want to share with it. If someone edits or resolves a comment during review, refresh the sources before trying again. **On This Mac** quotes a matching checklist item in its original language to preserve who does what. It may also quote a sentence to keep a technical name intact.
- **Decide what to do.** For a cited question or conflict in editable text, try **Prepare changes**. If the team has already decided, use **Answer in chat** or **Clarify in chat** to supply the decision. For an unresolved issue, choose **Comment**. If several passages are cited, choose which passage to attach it to. Check the prefilled wording and save it locally. You can decide what to share later in [Comments](#work-through-comments).
- **Check the wording.** Compare the original with the suggestion. Choose **Open draft** for a single verified change, **Adjust…** to give more detail or **Decline** to leave the question open. A draft stays unsaved. Use **Back** (⌘[) to continue the review. For a decision that affects several files, [select the relevant comments](#work-through-comments) and ask about them together.
- **Verify the result.** After reviewing the drafts, **Save and check** saves them together and checks the files on disk. Return to the original conversation, refresh the files if prompted and choose **Recheck saved changes**. Check the cited sentences in each file. A clean review can still miss a contradiction.

A private comment lasts until you quit. For a pull request, use **Prepare PR comment** in **Comments** and check the outgoing text before posting. Reviewing a file never publishes anything.

**Choose a reply language.** Explore and Assistant request explanations in the language of Markdown Viewer. The model can answer in another language or mistranslate a term. Check the original quotations. To switch languages, try “Please answer in French from now on.” This preference uses the recent messages in that chat. Repeat it if you change assistant or scope. Suggested edits normally use the language of the passage.

### Start with the text

Ask a specific question for a direct answer. A spinner beside the assistant’s name shows when it’s writing or checking a reply, including an analysis or a suggested edit. The status and **Stop** stay at the bottom of the chat even if you scroll away. Check the source menu after starting a review. **On This Mac** tries the whole document first. If it doesn’t fit and an excerpt is available, the review switches to **Document excerpt**, which covers only the first 2,048 characters. Select a later passage and choose **Explain Selection** to check it separately. The review count includes risks, conflicts, tasks, questions and proposed edits. Headings and sample questions don’t automatically become work to review.

For a first question about a longer document, type a specific name or phrase such as “When does the alarm fire above 2% in eu-west?” If the reader finds a close match, choose **Ask with matching passages** to use just those excerpts. Check the original text behind each answer. A definition or exception elsewhere may be missing. To use the usual document scope, press Return or click Send. For an external assistant, open the lock menu and choose **Review Matching Passages** to see those excerpts first. A connected provider can use the matching passages immediately. A follow-up can use the full document. Check the source beside your question before sending.

**Overview** appears after your chosen assistant generates findings. The review opens in the main area with chat beside it. Switch between the filename and **Overview** tabs. Use **Back** after visiting a source or Comments to return to your place. Use the same floating message box for a new question, a reply or a follow-up. For headings, use **Outline**. To review Git edits without sending anything, use [Show Change Highlights](#review-the-important-changes-first).

### Find instructions that leave room for guessing

Open the fictional [East Quay pilot](../Examples/Atlas/product/clarity.md) and choose **Analyze Document**. Look for a question about “Set the request timeout to 30.” If the model misses it, ask which unit is specified. Thirty seconds and thirty milliseconds differ by a factor of 1,000.

Use **Show** to check the original passage. When reviewing several files, follow the source numbers and check that each quote describes the right setting. The request timeout and export timeout are different. Without an approved definition, ask the author “Which unit applies to the request timeout?” The model may miss a gap or suggest an incorrect answer.

A table heading or nearby definition can supply the unit. Click **settings.md** above the message box to include the [approved console settings](../Examples/Atlas/product/settings.md). Links in the current document can appear here even before analysis.

After a full **Analyze Document** review in an open project, your Mac also looks for related Markdown files, including ones the author didn’t link. The search uses shared wording, phrases from cited passages and, for supported languages, similar meaning. A **Document excerpt** review skips this search. For example, the East Quay pilot and the rollout plan both describe when to route traffic back.

Click a filename to add it, or **Add both** to include the two files shown. When answering a question, use **Add both to reply** to keep the question attached. The number beside the files opens more suggestions. Your draft stays in the box. Adding files sends nothing.

To inspect more matches, choose **Add context (+) → Find Related Files…**. Search stops at nested checkouts. In the GitHub download it respects Git exclusions. Check the folder name and any partial-results notice. A search can miss relevant files.

Select the files you want to check. **Selected files** stays visible as you filter. The check uses the provider you selected in Assistant. Choose **Check on This Mac** for the local model or **Check with** the named external provider. The count shows how many excerpts will be checked. For the top matches, clear the filter and uncheck all files. An external check shares the topic and the selected excerpts according to your sharing settings. The topic can be the beginning of the document or the passage you’re replying to. **Stop** ends the current check and keeps your search, checked files and unsent answer.

If a file changed, choose **Refresh**. Your filter and unchanged selections stay in place. Check the new wording before selecting an updated file again. If the original document changed, reopen the search from that document.

Choose **Include Files** or **Add to Reply** to add the full saved contents of the checked files. Check the filenames and send when ready.

Choose **Check Consistency** to review both files. Check the quoted setting and its definition together. Use **Compare…** for conflicting passages. Confirm that the environment, version and setting match before choosing a value. In a selected-files review, choose **Comment** on a source. When the saved passage can be matched, edit and save a local **Question** in its source tab. If you see **Copy Question** instead, edit the question beneath the passage. Choose **Copy Question** or press ⌘Return. Only your question is copied. If copying fails, the wording stays available to try again.

For a focused review, choose **Add context (+) → Check clarity and consistency**. In a Git comparison, select **Current** to include unchanged instructions on that side. Check the version and audience before treating two different values as a conflict.

### Ask a question or request an analysis

1. **Check the context.** In a narrow inspector, look above your question for the source menu. A selection takes priority. Otherwise look for **Document**, **Draft** or **Git diff**. In a Git comparison, choose **Previous** or **Current** to discuss one side. When previewing unsaved changes, use **Draft** or select the new wording on the **Draft** side. To ask about a note’s passage, select it in **Notes**, open **Ask Assistant** again and verify **Selection**. This includes the selected words only.
2. **Choose the destination.** **On This Mac** uses Apple’s local model on a supported Mac running macOS 26 or later, even if you connect Siri to ChatGPT. You can also [set up an external assistant](#manage-providers-and-sharing).
3. **Ask in your own words.** Type “Which steps are still open?” and press **Return** to send. **Shift-Return** adds a line. If the app is still looking for assistants, your question waits and continues with the destination shown beside it. Edit the question or choose **Stop** to cancel. If no destination was shown yet, only **On This Mac** answers without asking. For another assistant, check the name on **Send** and press **Return** again. For an external assistant, enter your question and choose **Review Shared Content** from the lock menu to check the question and supporting text before sending. You can also inspect them when asked to share.
4. **Start an analysis.** Leave the question box empty and click the review action beside it. Depending on the context, look for **Explain Selection**, **Analyze Document**, **Review Draft**, **Analyze Changes**, **Analyze Pull Request** or **Analyze Feedback**. In a PR, check which file’s diff is selected. Use the [branch overview](#review-a-specific-pull-request) for multiple committed changes.
   Analysis starts without a second Send. Confirm sharing if asked. Choose **Recheck** after editing to run a fresh analysis.

In Explore, select a number beside an answer to read the passage it cites. Check that both rules apply to the same situation before acting on a comparison. Even a correct link can accompany a mistaken conclusion. If only part of the answer has usable references, you may see that part with a notice. Check the sources and ask about the missing detail. Apple Intelligence may try again on this Mac to finish an answer or attach missing references. You can stop it at any time.

**Stop or retry a request.** Assistant and Explore show progress beside the question. Choose **Stop** to end the wait. You can revise the question without losing previous answers or your place in the conversation. If you switch to Outline or Notes with the overview open, choose **Stop** beside the progress message there. Choose **Conversation** on a notice to return to the question. Stopping cannot recall a message already sent.

If the discussion or a document changes while you’re revising a reply, you can still select and copy your words in that chat. Copy them before reopening the discussion. Sending stays off until you work from the current sources.

If a request times out or the connection drops, **Try Again** repeats it with the same provider. If offered, **Retry on This Mac** runs the request with Apple Intelligence instead. **Use This Mac** changes the destination without sending. Neither action can recall text already shared. Check the provider and scope first. The app checks the source again and asks for permission when needed. If the text changed, use **Refresh Context**, select the revised passage or reopen the comparison. For CLI sign-in or installation problems, choose **Open Tools…** or **Rescan**, then send the question yourself.

You may see answers and proposed edits as the assistant writes them. OpenCode Console returns the whole answer at once. Codex may do the same. Wait for the finished review before checking sources or applying changes. Choose **View sources** below a cited answer to check the original wording in place. Click a number to visit the passage. Switch to **Outline** or **Notes** and back to keep the conversation, or hide the inspector with the toolbar button.

![An Atlas question, linked definition and suggested correction in chat](../site/assets/explore-review.webp)

### Check a finding and act on it

In **Overview**, select a finding to see its sources and actions. For findings with several citations, **Compare passages** shows the quotes together in the current tab. Match the numbers to the answer. When you shared a selection or a comment, the page contains just that excerpt. Drafts and previous versions keep the text you were reviewing. Choose the back button to return to the finding or conversation. Where available, the file path and line tell you where to look. **Contradictions**, **Risks** and **Open questions** come first. If you ask for edits in chat, the new proposals move to the top. Tasks, decisions and background facts have separate headings. In a Git review, **What changed** collects summaries that cite an added or removed line. These updates don’t count as open issues.

**Work through the open items.** The count covers decisions. Facts are there for reference. Choose **Skip for now** to leave a decision open and see another. Saving a local comment, checking a finding or opening an approved draft advances the review. Cancelling leaves the item open. Look under **Handled** and choose **Reopen** to reconsider a decision. A team discussion stays open until someone resolves it.

**Change a decision.** After saving a comment, click **Comment kept until you quit** to go straight back to it. Later, find the item under **Handled**. Choose **Edit Comment** to change the saved wording or **Reopen** to work on the finding again. Reopening keeps your comment. Deleting the comment brings a finding handled by that comment back into the open list. **Draft opened** means the wording went into an editor. Use Undo there to change the draft.

**Continue after editing.** You can open another independent change in the same draft. If you have changed the wording yourself, check the draft first. After saving the document, return to its **Overview** and choose **Recheck**. Copy and clear any unsent question first. The earlier conversation is available for reference. The new check uses the updated source.

Scroll through all findings or use the arrows. Choose **Show** to visit the passage. When reviewing complete files together, choose **Show context** for one source or **Compare passages** for several. Click a filename on a saved document to open the original. For a question or conflict, choose **Answer in chat** or **Clarify in chat**.

Click inside a reply and press **⌘F** to search it. **Partial**, **Document excerpt** or **Diff excerpts** means some text was left out. A result with no findings cannot rule out mistakes.

**Verify the source.** Click a numbered citation in chat or expand a source in **Overview**. In Explore, you can read the quote in place. Choose **Show source** to visit the document. Use **Back** (⌘[) after a jump to return to your conversation or selected finding. A source from another file can open in its own tab. Back takes you to the original tab with your unsent question intact. If a finding cites several passages, expand the one you want to show or comment on. A match locates the words. Check whether they support the claim. In a comparison, the reader can reveal the previous version or switch one pane to Markdown. Missing or ambiguous quotes stay unmarked. Links written by a model stay passive.

**Review a suggestion.** Choose **Comment** on an available passage to draft a local comment. Inspect the wording before saving. For a replacement in a document or draft, choose **Review edit…**. Check the filename, then compare **Original** (−) with **Suggested wording** (+) for each passage. **Apply Edit** changes the open draft. You can undo it before saving. Assistant never posts a review, commits or pushes on its own.

**Check your edits.** In Edit, use **Add context (+) → Set Checkpoint** before changing a passage. After editing, choose **Review Since Checkpoint** and check the scope. Ask “Did I fix it?” and name the requirement if the new context lacks it. If the source changes, choose **Refresh Context** or reopen the comparison, then run the check again. Return to the open Overview to continue. Changes to the document or an included page can make an answer stale. Recheck when ready. A new review starts without earlier findings.

### Answer a question and review the edits

![Two proposed edits shown together for approval](../site/assets/review-edits.webp)

1. Open the [East Quay pilot](../Examples/Atlas/product/clarity.md) and choose **Analyze Document**. If the unit is already settled, open the correction directly. To change both documents, select an open question about the timeout and choose **Answer in chat**. Check the [approved settings](../Examples/Atlas/product/settings.md) and answer “The approved East Quay request timeout is 30 seconds. State it explicitly in both files. Only change the two request timeout instructions.”
2. Click **settings.md** beside your answer. When it’s the only suggestion, the button reads **Include settings.md**. The pilot stays included. You can also drop a saved Markdown file from the open folder into the message box or use the paperclip to choose files. Hover over the file count to verify the list. Duplicate names include their paths.
3. Press **Return**. For **Document**, **Draft** or **Selected files**, Assistant asks for changes based on your answer. Other contexts support discussion. If no passage matches uniquely, check the text and clarify the answer.
4. For a set of proposals choose **Review Changes…**. In **All changes**, check that each file you wanted to change appears. Compare each original passage and replacement. If a file is missing, check that it was included and ask for that edit by name. Uncheck changes you don’t want. Choose **Selected** to verify the remaining edits across files, then **Open drafts**. Each file opens with unsaved edits. Use **⌘Z** in that file to undo its batch.
5. Save the drafts. Return to the original review and use **Refresh Context** for saved files if needed. Ask “Did I fix the missing request timeout unit in both files?” Check the two citations. The separate export timeouts still differ. [Review the saved changes together](#update-an-open-pull-request) before committing.

For a narrower check in the edited document, choose **Review Since Checkpoint**. When there are several separate changes, choose which ones to include, then **Include changes**. Verify the scope before sending. Pull request feedback uses the loaded discussions, including replies, and skips threads known to be resolved. Check **PR Comments…** for the latest status before responding.

### Check several files or review feedback

Try [Atlas](../Examples/Atlas/README.md), a fictional library search project. In **Add context (+) → Choose Markdown Files…**, select `operations/rollout.md`, `architecture/indexing.md` and `releases/2.4.md`. Check the selection, then choose **Check Consistency**. Ask which settings in the two drafts disagree with the approved runbook. Check both citations for each conflict. The picker accepts saved Markdown files totaling up to 512 KiB. It uses their saved contents.

Use **Include Private Notes** for all open comments and their quotations in the current document. To choose only some comments, start in [Comments](#follow-up-on-one-question-or-several). **Include PR Feedback** includes loaded discussions and replies, the repository, revisions, paths and available author names and line numbers. It skips threads known to be resolved. These are separate contexts. For an external assistant, check **Review Shared Content** before sending. Save fixes in each file, then [review the changes together](#update-an-open-pull-request) or [create a new pull request](#create-a-pull-request-from-saved-files).

### Manage providers and sharing

**If the answer seems incomplete**, check the original passages. For selections and matching excerpts, **On This Mac** can show only the parts it could cite or say it couldn’t find an answer. Another page may contain an exception. Even a cited answer can mix up two similar rules, such as a deadline for individuals and one for groups.

**If On This Mac is unavailable**, check [Apple Intelligence support](https://support.apple.com/en-us/121115) for your Mac, language and region. Check that Apple Intelligence is enabled in System Settings. If the model is downloading, wait for it to finish and choose **Rescan** beside the message. For a question that’s too long, select a shorter passage or use **New Chat** to clear earlier exchanges. The reader never redirects a failed request to another provider.

**Set up Claude Code or Codex.** Open [Settings → Tools](#optional-tools) for installation and sign-in checks. Under **Settings → Assistant**, open **Default Assistant** to see which provider **Last Used** refers to. Each choice shows its availability or sharing setting. If the provider is missing, choose another or open **Tools**. If sharing is off, check that provider’s permission under **Sharing**. The provider shown in an open chat is the destination for that chat.

### Use OpenCode Console

Markdown Viewer uses the [OpenCode Console API](https://opencode.ai/docs/console/models/). It has separate usage charges and works without the OpenCode CLI. OpenCode and the selected model provider receive the text you share.

1. In **Settings → Assistant → OpenCode Console**, check **Models and pricing**. Choose **Add API Key…**, enter your Console API key in the secure field and choose **Use for This Session**. Keep the key out of chat. Adding it sends nothing and doesn’t verify access.
2. Choose a model from the list. In chat, select **OpenCode Console** and check the model, scope and sharing settings before you send. Changing the key or model resets any automatic sharing permission to **Ask first**.
3. For an access error, check the model and your Console account. Use **Remove Key** to disconnect or replace the key. Quitting the app also clears it. The model choice stays saved.

### Choose a model

Select **Codex** or **Claude Code** in Assistant. Open the model menu beside the provider before you send. You can also use **Settings → Assistant** to set each provider’s choices.

- **Provider Default** sends no override for that setting. The CLI chooses for this request. It can differ from your desktop or Terminal settings and may cost more than you expect.
- If **Choose Model** appears, your draft stays in place. Choose a suggested model or **Other Model…** and enter a supported model ID. If **Use Model** is dimmed, enter just the ID shown by your provider. Press Escape to keep your current choice. Check available models in [Codex](https://developers.openai.com/codex/models/) or [Claude Code](https://code.claude.com/docs/en/model-config). Suggestions don’t establish account access or price.
- Under **Reasoning**, choose the effort level. Higher effort may use more time and paid usage. If a combination is rejected, choose another or use **Restore Provider Defaults**.

Choices are saved separately on this Mac for each provider and apply to subsequent requests across windows. Changing them doesn’t send a message or approve sharing. On This Mac uses Apple’s local model and has no external model picker.

### Control sharing across documents

In **Settings → Assistant**, set permissions separately for Claude Code, Codex and OpenCode Console. The lock menu in Assistant lets you switch to **Ask first** or **Never allow**. To enable **Allow in all chats**, use Settings. Each choice applies across documents and open chats for that provider.

- **Ask first** (default) prompts you the first time you send a question about a context in a chat. Choose **Send and Allow This Chat** to continue with that context. Under **Ask first**, starting an analysis or answering a finding requires separate confirmation.
- **Allow in all chats** sends the selected context to that provider when you ask, without a sharing prompt. This includes follow-ups, Explore, drafts, selected files, private comments, PR feedback and related-file checks. Changing the setting sends nothing. Select **Ask first** to restore confirmation.
- **Never allow** blocks sending to that provider and stops pending requests in open chats. It can’t recall data already sent. You can still write a question locally.

If you see **Files and Git only**, your earlier permission still applies. Choose **Allow in all chats** to extend that permission to other requests. To check installation or sign-in, choose **Check tools and sign-in**.

With **Ask first** or **Files and Git only**, **Send Once** applies to sensitive requests such as drafts, added files and private comments. You can always inspect the current question and context under **Review Shared Content** in the lock menu.

**If a request fails**, follow the message beside your question. **Refresh Context** updates changed text without sending it. If a selected file disappeared, choose the files again. **New Chat** appears under **…** when there’s an unsent question or conversation to clear.

**Resume an unfinished question.** Switching files or changing the comparison ends the conversation. Return to the file in the same tab and open **Ask Assistant**. The app can restore an unsent question after navigation or **Edit → Save → Read**. Returning from Edit reopens the same inspector when the file and passage still match. If you had switched from a selection to Document, that choice stays with you. A restored question keeps its previous provider. If that provider is unavailable, choose another to continue. Check the context before sending. Restoring a question does not send it or restore temporary approvals.

Each tab keeps up to eight unsent questions of up to 2 MiB each in memory. The app can’t restore unsent replies or questions about drafts, selected files, private notes, PR feedback or checkpoint changes. Copy any wording you want to keep before switching files. Recovery needs a matching local file version. A question about a comparison also needs the same pair of Git revisions. If you rename the file in Markdown Viewer, the question follows it. Moving the file to Trash clears it. Closing the tab forgets its questions.

**Start over.** Each provider and context has a separate conversation. For a selection or an Explore question, Apple Intelligence uses recent exchanges that fit on this Mac. External assistants can receive up to six recent exchanges. **New Chat** clears the current conversation and unsent question. Your document and saved sharing settings stay as they are. A selection review follows that exact passage. Selecting identical words elsewhere starts a separate review.

**If you already use the Codex or Claude desktop app**, check **Settings → Tools**. A CLI is a command-line program. Markdown Viewer starts that program directly. **Standalone** means it found a separate installation. **In ChatGPT**, **In Codex** or **In Claude** identifies an eligible program inside an app. With **Desktop app only**, install the [Codex CLI](https://developers.openai.com/codex/cli/) or [Claude Code CLI](https://code.claude.com/docs/en/setup), then choose **Rescan**. A shell shortcut alone won’t work.

**If a CLI needs sign-in**, use the provider’s own instructions for [Codex](https://developers.openai.com/codex/auth/) or [Claude Code](https://code.claude.com/docs/en/authentication). For a standalone installation, run `codex login` or `claude auth login` in Terminal. Choose **Check Sign-In** for that CLI. Keep credentials out of chat. The reader uses a restricted environment, so access that depends on shell variables, custom profiles or a different CLI may be unavailable. If your version rejects the safety options, update the CLI and rescan.

## Siri and Writing Tools

**Ask Siri to start a summary.** Save a shortcut once on your Mac. Use a name you’ll remember, such as “Review my page”.

1. Open a Markdown file in the installed app. In **Shortcuts**, click **+** and search the action list for **Markdown Viewer**.
2. Add **Summarize Document**, name your shortcut and close the editor. Return to the document you want to review.
3. With your Mac unlocked, activate Siri and say your shortcut’s name. Markdown Viewer opens a summary request in Assistant. Check the document and provider, then send it yourself.

To reuse a question such as “Which deadlines changed?”, make another shortcut with **Ask About Document** and enter the optional question. **Show Outline** jumps to the document’s headings without using AI. If the action can’t find a document, open one, close any dialogs and try again. See Apple’s instructions for [creating shortcuts](https://support.apple.com/guide/shortcuts-mac/apd84c576f8c/mac) and [running them with Siri](https://support.apple.com/guide/shortcuts-mac/apd07c25bb38/mac).

**Polish a comment before saving.** Where [Writing Tools](https://support.apple.com/guide/mac-help/mchldcd6c260/mac) are available, select text in a comment or question, Control-click and choose **Writing Tools → Show Writing Tools**. Review the edits before saving or sending. On a read-only page, you can request a summary of selected text without changing the file.

macOS handles Siri and Writing Tools separately from **On This Mac**. Assistant permissions don’t cover those services. Review [what each feature shares](https://sebastianwessel.github.io/markdown-viewer/privacy.html#apple-features) before using sensitive text.

## Print and share

Choose **File → Print…** (⌘P) and check the preview. Use **PDF → Save as PDF** for a formatted copy. To print an unsaved draft, switch to **Read** in that tab and print the preview. Printing includes document properties and expanded disclosures. Unavailable images appear as searchable text labels. A comparison prints the current snapshot, or the earlier one for a removed file, without the change marks.

Choose **More → Share** or **File → Share** to send the original Markdown file using Mail, AirDrop or another macOS service. Include local images separately. To send selected comments, [prepare a review](#prepare-a-review).

## Preview in Finder

Select a Markdown file and press **Space** for Quick Look. Use the arrow keys to preview another file or press **Space** again to close. When you switch files, Quick Look clears the old page while the next file loads. It expands disclosures and renders supported Mermaid diagrams. Finder may only have access to the Markdown file. If you see an image label, open the containing folder in Markdown Viewer. Open the document in the app to copy code, inspect media or add notes.

If Finder shows source text, search System Settings for **Extensions** and check the Markdown Viewer Quick Look extension. Finder manages preview providers separately from the default app.

## Try Atlas

[Watch the Atlas tour](https://sebastianwessel.github.io/markdown-viewer/guide.html#atlas) · [Read the transcript](https://sebastianwessel.github.io/markdown-viewer/guide.html#tour-transcript) · [Download the video](../site/assets/rollout-review.mp4)

Atlas is a fictional library project. The app doesn’t install it. [Download the repository ZIP](https://github.com/sebastianwessel/markdown-viewer/archive/refs/heads/main.zip), unzip it and open **Examples → Atlas** with **⌘O**. Choose the whole folder so the app can follow the references. For Git history, use a [local clone](../README.md#build-from-source) instead.

1. **Read the instruction.** From the [Atlas README](../Examples/Atlas/README.md), follow **East Quay pilot instructions**. Under **Prepare the gateway**, “Set the request timeout to 30” gives a number but no unit.
2. **Check the evidence.** Choose **Review documents** and open the [suggested fix](#review-all-saved-pages) for the request timeout. The [console settings](../Examples/Atlas/product/settings.md) define seconds for requests. The search timeout uses milliseconds. Check which timer the instruction names.
3. **Try the correction.** Choose **Accept** or **Adjust**. In the draft, choose **Compare** to verify that only the intended sentence changed. Save with **⌘S** and return to the folder review to check the saved result.
4. **Leave a decision open.** The export timeout is 10 seconds in the pilot and 20 in the settings. Choose **Draft a question** and ask whether the pilot is an exception. Choose **Save privately**, then find the question in **Comments → This session**.

These steps work without Git or an assistant. To go further, [analyze the page](#review-a-document-with-your-team) and check a finding against its sources. In a repository you can publish to, [review edits by topic](#review-saved-changes-by-topic) or [prepare feedback](#send-a-question-without-changing-the-document) for a pull request.

## Check for updates

**Upgrading from before 0.5.0?** [Review what lasts when you quit](#what-lasts-when-you-quit), especially if you have private comments in an older version.

**Upgrading from 0.3.0?** Choose **Apple menu → About This Mac** first. Version 0.5.2 requires Apple silicon and macOS 26 or later. An older copy may offer the new version even on an earlier Mac. Keep your current installation if your Mac cannot run it.

### Homebrew installations

In the update alert, choose **Copy** beside the Homebrew command, then **Not Now**. In 0.3.0, skip the in-app ZIP download and use Terminal. Quit Markdown Viewer and run the following commands in Terminal to keep Homebrew’s version record in sync.

```sh
brew update
brew upgrade --cask sebastianwessel/tap/markdown-viewer
```

The release workflow updates the tap automatically after each stable GitHub release. If Homebrew says you’re up to date and GitHub shows a newer release, check again later.

### GitHub downloads

**If you’re using 0.3.0**, the app always displays a warning about notarization before and after a download. That text is built into 0.3.0. It doesn’t check the new ZIP. Check the release notes for the new version and follow any warnings from macOS itself. The automatic update toggle in 0.3.0 is in the **Markdown Viewer** menu.

For a GitHub download, check the [latest release notes](https://github.com/sebastianwessel/markdown-viewer/releases/latest) or use the app’s update command.

Choose **Markdown Viewer → Check for Updates…** to check GitHub for a newer stable release. Automatic checks run at most once a day while the app is open. For manual checks only, open **Settings… → Updates** (⌘,) and turn off **Automatically Check for Updates**. Update checks send no document or folder information.

If a newer release has an archive for your Mac, choose **Download Update…**. The app checks the ZIP against the size and SHA-256 digest published by GitHub. It adds the version to the filename, so the checksum command for the original GitHub asset doesn’t apply. Open the verified ZIP in Finder, quit Markdown Viewer, and drag the new **Markdown Viewer.app** into Applications. Choose **Replace** and reopen the app.

Press **Esc** during a download to cancel. A connection or save error offers **Try Again** so you can choose a folder again. If the archive fails verification, the app saves nothing. Check for an update later. If you installed with Homebrew, copy the upgrade command from the alert and run it in Terminal.

If there is no compatible verified archive, review the [available releases](https://github.com/sebastianwessel/markdown-viewer/releases) or keep using your existing version. A failed check or download leaves the installed app in place.

## Report a problem

For a security concern, use the [private reporting form](https://github.com/sebastianwessel/markdown-viewer/security/advisories/new). For an ordinary bug, choose **Help → Report a Problem…**. Some error dialogs offer the same shortcut. Review the proposed diagnostic details before choosing **Open GitHub**. You can cancel here without sending anything. GitHub opens an editable bug report in your browser. Sign in if needed, describe what happened and how to reproduce it, and submit only when you’re ready.

If your browser won’t open, choose **Copy** beside the address and paste it into a browser. This address opens the issues page without your report details.

Reports are public. The app supplies version and build, macOS version, processor architecture and a problem category. Recognized file errors also include a short ID to help identify duplicate reports. The app excludes your files, paths, note text, raw error messages and logs. Check any details you add for secrets or private information. For a security issue, use the [security policy](https://github.com/sebastianwessel/markdown-viewer/security/policy).
