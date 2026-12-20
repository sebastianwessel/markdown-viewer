# Reading Markdown on macOS

Markdown Viewer is a free, open-source Mac app under the [Apache License 2.0](../LICENSE). You can read documents, compare Git revisions and write comments without an AI account. [AI chat](#ask-an-assistant) can run on a supported Mac without a separate account. See the [privacy policy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) for local storage, network access and deletion.

## Install Markdown Viewer

The GitHub download requires an Apple silicon Mac running macOS 14 or later. Check the version on the [latest GitHub release](https://github.com/sebastianwessel/markdown-viewer/releases/latest). If it still says **v0.3.0**, [version 1.0 features](#version-10) such as AI chat require a [build from source](../README.md#build-from-source).

### Download from GitHub

1. [Download the Apple silicon ZIP](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/MarkdownViewer-macOS-arm64.zip).
2. Optionally verify the download using the steps below. Double-click the ZIP in Finder and drag **Markdown Viewer.app** into Applications.
3. Open **Markdown Viewer** from Applications and choose a Markdown file.

The archive is ad-hoc signed and lacks Apple notarization. If macOS blocks it, [build from source](../README.md#build-from-source) or ask your administrator for a signed, notarized build.

To check the download yourself, save [SHA256SUMS.txt](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/SHA256SUMS.txt) beside the unopened ZIP. In Terminal, open that folder and run `shasum -a 256 -c SHA256SUMS.txt`. Continue only if it prints `MarkdownViewer-macOS-arm64.zip: OK`. If it fails, download both files again from the same [release](https://github.com/sebastianwessel/markdown-viewer/releases).

### Install with Homebrew

Already use [Homebrew](https://brew.sh/)? These commands work once the [project’s default branch](https://github.com/sebastianwessel/markdown-viewer) contains `Casks/markdown-viewer.rb`. Until then, use the GitHub download. Homebrew installs the same archive with the same macOS signing restrictions. Choose one installation method to avoid replacing a copy that Homebrew manages.

```sh
brew tap sebastianwessel/markdown-viewer https://github.com/sebastianwessel/markdown-viewer.git
brew install --cask sebastianwessel/markdown-viewer/markdown-viewer
```

Open the app from Applications. Choose **Markdown Viewer → About Markdown Viewer** to check your version. For future releases, [upgrade with Homebrew](#homebrew-installations).

## Open a file

On launch, choose one or more Markdown files in the file picker. With the app open, use **File → Open…** (⌘O) to open another document. **File → Open Recent** lists recently opened files. **File → Show in Finder** selects the active document in its folder. Opening a document that already has a window brings that window forward. You can also Control-click a file in Finder and choose **Open With → Markdown Viewer**.

To make it your default reader, select a Markdown file in Finder, press **⌘I**, expand **Open with**, select **Markdown Viewer**, and click **Change All…**. Finder applies the choice to the file type shown in Get Info.

In version 1.0, the toolbar’s **More (…)** menu groups editor, sharing, appearance and document properties. If you have an earlier version or the window is narrow, use the **File** and **View** menus.

## Reading appearance

Choose **More → Appearance** in the toolbar or **View → Appearance** in the menu bar. **Auto** follows your Mac’s appearance. Choose **Light** or **Dark** to keep one appearance as macOS changes. Choose **View → Text Size** to change the reading size. These choices apply to open documents and are remembered the next time you launch the app.

The reading column stays centered in wide windows. In a narrow window, a table can switch to labeled rows so a long cell can wrap beneath its own header. Quotes and alerts have a leading rule. Headings, paragraphs, lists and code use different spacing to keep related material together.

Task lists show checked and unchecked boxes. To change a task, edit its `- [x]` or `- [ ]` marker in the original file. Give a fenced code block a language such as `swift` to see syntax colors. Choose **Copy** in the block header to copy the entire example, including indentation and line endings. A checkmark confirms the copy. You can also Control-click the code or place the selection inside it and press **⇧⌘C**. Use **⌘C** for a selected excerpt. Supported languages include Swift, JavaScript, TypeScript, Python, Bash and other shells, dotenv, JSON, YAML, SQL, C, C++, Java, Go, Rust, HTML/XML, CSS, unified diffs, TOML, INI and Dockerfiles. Unrecognized languages use plain monospace.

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

The reader supports reference links, bare web and email addresses, strikethrough, tables, GitHub alerts, footnotes and emoji shortcodes. Select a footnote number to jump to the note, then use its return link to go back. The five alert types include a text label so their meaning is readable in either appearance.

Select a disclosure summary to expand or collapse its contents. README markup can also display keyboard keys, superscripts, subscripts, explicit line breaks, linked image badges and local light/dark picture variants. For a file with YAML front matter, choose **More → Document properties** or **View → Document properties**. Expand nested mappings and lists in the popover. Scroll to reach additional properties and select individual values to copy them. Multiline values wrap in the popover. Site templates, author styles and scripts have no execution environment in the reader.

## Browse repository documentation

Open a repository or docs folder with **File → Open Folder…** (⇧⌘O). The reader opens a README or index at the top level when one exists. If you open a Markdown file inside a Git checkout, the nearest repository is the starting folder. For a standalone file, the starting folder is the one containing it.

Use **Files** on the left to expand folders and open a Markdown document. The tree shows Markdown files and loads subfolders as you expand them. **Notes** shows comments and highlights on the left. The **Outline** pane on the right lists headings for the displayed document or comparison version. Click a heading to jump there. Drag the pane dividers to resize and use the sidebar and outline toolbar buttons or the View menu to show or hide each pane. Click a folder in the path above the document to return to **All files** and reveal that folder.

Use the shortcuts at the top of **Files** to choose what to browse. In a short window, choose the same options from the menu above the file list.

- **All files** shows the Markdown files in their folders. In a Git project, **Changed files** narrows the tree to the documents affected by the selected comparison.
- **Recents** lists up to 20 documents opened in this folder or repository, most recent first. The order stays steady while you move through this list. Leave Recents and come back to refresh the order. Use **File → Open Recent** to look across projects.
- **Favorites** lists your starred documents alphabetically. Click the star at the top of Files to add or remove the open document. To star another file, Control-click its name and choose **Add to Favorites**. Use **Remove from Favorites** to undo it.

Recents and Favorites are saved in the app’s settings on this Mac, separately for each folder you open as a project. No extra files are added to the project. If you open a subfolder as its own project, it has its own lists.

Relative links to Markdown files and their headings open in the current window. A relative directory link opens a README or index in that folder when one exists. Use the leading toolbar arrows or **Go → Back / Forward** to revisit your reading position and comparison context.

## Find text

In version 1.0, select a word and press **⌘E** to use it for Find, then **⌘G** to move to the next occurrence. The field shows your place among the matches when space permits. A count of **999+** means you can continue searching or narrow the query.

In version 1.0, the outline follows you as you scroll. Type the first letters of a filename or heading in the focused list to select it. Press **Return** on a folder to expand or collapse it. **File → Open Recent → Clear Menu** clears both the system list and sidebar recents across open windows. Favorites and notes remain. Version 0.3.0 clears only the system list.

Click **Find in Document** in the toolbar or press **⌘F** and type a phrase. In a side-by-side comparison, click inside the version you want to search first. By default, search uses **Current**, or **Previous** for a removed file.

Find ignores case and accents, so searching for `cafe` also finds `Café`. Press **Return** or **⌘G** for the next match and **Shift-Return** or **⇧⌘G** for the previous one. The search wraps at either end of the document. Press **Escape** to clear the search and return to the text.

## Inspect images and diagrams

Move the pointer over an unlinked image or Mermaid diagram to reveal its controls. They float over the image and disappear when the pointer leaves. Tabbing to the media also reveals them for keyboard navigation. Zoom with **+** and **−**, a pinch, or ⌘ and the scroll wheel. Drag to pan the enlarged content. Double-click or choose **Zoom to Fit** to see the whole item again. Ordinary scrolling over inline media continues to scroll the document. On a small image, open the ellipsis menu for the same actions. You can also Control-click media.

Choose **Open in Separate Window** to inspect the item alongside the document. The inspector centers the whole item and fits it to the available space as you resize the window. After zooming manually, use **Zoom to Fit** to resume automatic fitting.

Use the item's **Toggle Full Screen** control to fill the screen. If you enter from the page, leaving full screen takes you back to the page. If you enter from a separate inspector, leaving full screen takes you back to that inspector.

With the media canvas focused, use the arrow keys to pan, **+** or **−** to zoom, **0** to fit, and **F** for full screen. **O** opens inline media in a separate window. Images wrapped in a Markdown link open their link.

Keep relative image files alongside the Markdown file or in one of its subfolders. For example, `![Trail profile](Assets/Trail%20profile.svg)` refers to an image inside an adjacent Assets folder. Write diagrams in fenced code blocks labelled `mermaid`. Supported diagrams render locally and stay sharp when enlarged. If the native renderer cannot interpret a diagram, the reader displays its source. Mermaid styling and interactive directives have limited support.

Version 1.0 opens Markdown files up to 32 MiB. Keep local images under 64 MiB. The reader skips special files and images exceeding 64 megapixels across all frames, 1,024 frames or 32,768 pixels per side. When an image is unavailable, its description can still explain what it shows.

Documents can also include remote HTTPS images. The reader and Quick Look fetch these automatically, so the image host can see the request and your IP address. Remote images must be at most 10 MiB. Use a public HTTPS hostname without embedded credentials. The app checks redirects too and skips IP literals and local names such as localhost. Other document content remains readable when an image is unavailable.

## Highlight and comment

In **Reading**, drag across a passage and choose **Comment** or **Highlight** beside the selection. With text selected, you can also click the **Add Comment** speech bubble in the toolbar or press **⇧⌘M**. Your sidebar stays where you left it. For the whole file, choose **Review → Add Document Comment…**.

Start typing beside the passage. **Return** adds a line. Click **Save** or press **⌘Return** to save on your Mac. The default **Private Note** and plain highlights stay out of reviews. Choose **Question**, **Change** or **Preserve** to include a request in a [review preview](#prepare-a-review). Saving sends nothing.

### Make several comments

Open **Reading** beside the navigation arrows or choose **Review → Commenting Mode**. In a narrow window, the picker shows just the current mode’s icon. Look for the book in Reading mode. Pick what you want to do in this window.

| Mode | Type selected for you | Example |
| --- | --- | --- |
| Take Private Notes | Private Note | Check this on my older Mac. |
| Ask Questions | Question | Does the installer support macOS 14? |
| Request Changes | Change | Add the minimum macOS version here. |
| Mark What to Keep | Preserve | Keep this example for readers using the older installer. |

**Notes** opens for you. Drag across text and the comment box opens immediately. If the selection controls are already visible when you choose a mode, you can start typing for that passage right away. You can change the type for just that comment. Switch to **Files** to browse other pages while you continue reviewing. Choose **Done** or **Reading** to stop opening the comment box automatically.

In a Git comparison, select text in either **Previous** or **Current**, in raw or rendered Markdown. The comment belongs to that revision. In a mixed inline comparison, switch to side by side to comment on crossed-out text. In version 1.0, if the whole file was removed, either layout lets you comment on **Previous**.

### Edit, resolve or delete

- Click a margin bubble to edit its comment beside the passage. If several comments share a line, choose one from the bubble. In **Notes**, double-click an item or select it and press **Return**. This also lets you add a comment to a highlight.
- Choose **Resolve** to hide the marker and keep the comment in **Notes**. Choose **Reopen** there to bring it back.
- To remove a comment or highlight, click the trash button beside its entry in Notes or in the editor. You can also select the item in **Notes** and press **Delete**. Confirm the deletion.
- If an external edit moves a passage, reopen the file. If you see **Passage unavailable**, switch to **Reading**, select the note in **Notes**, select the intended text and choose **Review → Attach to Selection**.

Notes are saved by file path in Application Support on this Mac. Saving leaves the Markdown and project folder unchanged. If you have an older `Guide.md.review.json` beside `Guide.md`, open the document and choose **Review → Import Companion Notes**. This copies the highlights and comments into private storage. The original companion file remains in the folder, so check it before sharing or committing the folder.

## Prepare a review

1. Choose **Review → Prepare Review…**. Open requests in the active scope start selected. Branch review uses requests tied to the compared revisions. A waiting agent sees only the requested file’s feedback when you send it. Clear a checkbox or press **Space** on a row to leave it out.
2. Read the **Overview** grouped by file. Optionally add a focus such as **Consistency**. Switch to **Markdown** to check the exact paths, excerpts, IDs and comments.
3. Choose **Copy Markdown** for the clipboard or **Export…** to save a separate file.

If two requests belong together, select one in **Notes** before preparing the review. Choose **Review → Link to Another Request…**, select the other request and click **Link**. It can be in another file. The Markdown lists the related request’s ID only when both requests are selected. Use **Unlink Request** on the first request to remove the link.

If **Notes** shows **Agent waiting**, selecting a passage opens a **Change** request. Choose **Preview feedback…** to check the requests for that file. **Return Feedback** sends the selection to the waiting process, which may pass it to its model provider. Use **… → Cancel request** to stop. See the [local agent guide](agent-review.md) for Terminal and MCP setup.

## Check changes after a review

When you copy or export a review, return feedback or create a GitHub draft, the app saves a local snapshot of the working files covered by those requests, including their full available text. You can compare later edits even outside Git. Look for **Files changed since handoff** at the bottom of **Notes**.

1. Choose **Review → Check Changes…** and select a review by date. Compare **At handoff** with **Now**. Use **Compare File** to inspect the full Markdown or **Refresh** to read the files again. If you received a JSON reply, use **Import Responses…** and verify each reply against the file.
2. Choose **Resolve** or **Keep Open** for each request. Under **Other changes**, mark edits outside the requested passages **Reviewed** or **Flag for Follow-up**. **Next Unchecked** moves to another undecided item. These decisions leave the files unchanged.
3. Choose **Follow-up** to preview outstanding requests and flagged edits, then **Copy Follow-up** or **Export…**. The original snapshot stays available for another check.

**Delete Review…** removes the selected local snapshots, responses and decisions. Your documents, notes and previously shared copies remain.

To document a decision, select a resolved request in **Notes** and choose **Review → Create Decision Record…**. Enter a title and rationale, verify the fix and check the preview. Use **Save Proposal…** to create a new Markdown file. The proposal includes the request and its file path.

## Open in an editor

Choose **More → Open in Editor** or **File → Open in Editor**, then pick an app. If yours is missing, use **Choose Editor…** to find it. The next time you open the list, your last editor appears first with a checkmark.

## Review Git changes

To leave feedback across several files, choose **Review Changed Files** from the toolbar’s **Reading** menu. **Changed files** stays visible while you select passages and request changes.

- **Comment on a passage** by selecting text in **Previous** or **Current**. Use **Comment** or ⇧⌘M in Reading. In a commenting mode, dragging opens the editor immediately. Choose the type and save with ⌘Return.
- **Comment on an entire change** by hovering over its colored band and clicking the speech bubble with a plus. With the keyboard, navigate to the change and choose **Review → Comment on Change…** (⌥⇧⌘M). Additions and replacements point to Current. Deletions point to Previous. For feedback about the old wording of a replacement, select it on the left.
- **Revisit feedback** from a margin bubble or **Notes**. The revision label tells you which version the comment refers to. Following a note can reveal Previous or switch one pane to raw Markdown to show a link address. If the underlying revision has changed, verify the passage before reattaching it. Use the shortcut back to **Changed files** in Notes to continue.

In inline view, select current text only. Switch to **Side by Side** for deleted text or a selection that mixes versions. If the comment button is missing, try selecting a smaller passage or switching to raw Markdown. Saving a comment leaves both files untouched. You choose what to include in a review before sharing it.

Files in a Git checkout show their change state directly in the tree. Click **Show Changes** (+/− icon, ⇧⌘D) in the toolbar to compare the current document. Selecting a changed file opens its comparison from any of the file lists. Selecting an unchanged document in **All files**, **Recents** or **Favorites** returns you to reading. Showing Changes preserves your sidebar visibility and Files/Notes choice. **Since the last commit** shows staged and unstaged edits together. When other branches are available, choose the pull request’s target, such as `origin/main`, in the footer at the bottom of the Files sidebar (or View → Comparison baseline when the sidebar is hidden). The reader compares the checked-out commit with its last common commit on the target branch. The version labels identify the two versions in view. The menu uses local branches and remote-tracking branches you have already fetched.

Choose a layout beside the document path or from **View**.

- **Side-by-side comparison** starts with both pages formatted. **Previous** is on the left and **Current** is on the right. Each heading has its own **Rendered Markdown** (document icon) and **Raw Markdown** (code icon) switch. For example, switch only **Current** to raw to inspect a changed link’s address while reading the earlier page. A missing version has no active switch.
- **Inline comparison** combines both versions on one page. Additions are underlined and removals are struck through. It follows the rendering of **Current**, or **Previous** for a removed file. Switching back to side by side restores each page’s setting.

To use the same rendering on both sides, choose **View → Rendered Markdown** or **View → Raw Markdown**. Changing rendering in the inline view also sets both sides. The window remembers your layout and rendering choices as you move between documents or hide and reopen Changes.

Curved connections between the two pages show exactly which passages correspond. Green bands widen toward newly added content; red bands taper toward where text was removed; blue bands connect replacements, with red on the earlier edge and green on the current edge. A short endpoint marks a missing or offscreen counterpart. Changed words within comparable replacements have stronger highlighting. Code panels of the same language highlight changed lines while preserving the original syntax colors and unmodified lines. Hover a band for its description and click it to jump to the change, or use the change list and arrow buttons. Red and green margin marks also identify removed and added content. The sides scroll together using matching change locations; large changes and differently wrapped content may not align exactly line for line. An absent version is labeled. Relative image files load from the working copy. Back and Forward remember the review baseline and reading context of the destination.

In a rendered comparison, select **Document properties changed** in the change list to inspect both versions of the YAML front matter. When one page shows raw Markdown, look for YAML changes in the source. **Changed files** at the top of **Files** filters the folder hierarchy to added, changed, renamed, and deleted Markdown files for the selected comparison. Selecting a file opens its comparison and keeps the selected target. Use **View → Refresh Changes** after saving local edits, committing, or fetching an updated target branch. While loading, the comparison reports progress instead of showing the preceding file’s revisions, and the tree updates to the selected target. Click **Hide Changes** or press **⇧⌘D** again to return to reading. The original reading position is restored. Files unavailable in the working copy can still be reviewed using Git, but Open in Editor and Share are unavailable for them.

### Create a pending GitHub review

For a GitHub.com project with an SSH or HTTPS `origin`, install GitHub CLI and sign in with `gh auth login`. In your Git client, fetch the base branch and check out the pull request’s latest commit.

1. Open a Markdown file in the checkout. Choose **Review → Review a Pull Request…**, select the pull request and click **Compare**. The app shows **Changed files** and starts **Request Changes**. Select a passage on either side to type your feedback.
2. Choose **Review → Prepare Review…**, select the requests and click **GitHub PR…**. Check the account, repository, pull request and exact preview. Comments without a matching line are omitted unless you include them in the summary. Markdown focus instructions stay out of the GitHub review.
3. **Create Pending Review** sends the previewed feedback to GitHub. Version 1.0 unchecks delivered requests and leaves local notes open. Choose **Open on GitHub** to check and submit the review there. If GitHub didn’t confirm creation, check for a pending review before trying again.

## Version 1.0

If your copy is still on version 0.3.0, [check for updates](#check-for-updates) or [build the 1.0 preview](../README.md#build-from-source).

### Review the important changes first

1. Open a comparison. Choose **Summary** beside **Outline**, or **Review → Show Change Summary** if the inspector is hidden. **Review Changed Files** starts here automatically.
2. Check the original and new wording. The local summary highlights up to six excerpts in this file. It looks for changes in values, links, requirements and structure. One excerpt can represent several edits. Use the full comparison for context and to catch changes the summary missed.
3. Choose **Show** to find the passage or **Comment** to open its editor. If a link address is hidden, the reader switches that pane to Markdown. A removal opens on the previous side.
4. Check off the highlights you’ve reviewed. This window remembers up to 128 recent comparisons. Come back to an unchanged comparison to pick up where you left off. New contents or a changed revision start a fresh checklist. They never approve a pull request or close a discussion.

**What changed for readers?** Choose **Summarize File Changes** in Summary or the Review menu. Chat uses the file’s changes even if you have text selected. It asks for short bullets grouped by topic, including old and new values with units, added or removed steps, and clarifications. For example, a timeout moving from 30 to 90 seconds changes how long a deployment waits. Follow any numbered references to verify the answer. AI can miss details.

- **On This Mac** starts the summary immediately. **Diff excerpts** means only complete sections of a large comparison fit. Check the full diff for omissions.
- With **Claude Code** or **Codex**, check the prepared question and context, then press **Send**. This applies even with Always Allow. If you already have an unsent question, the reader returns to it.
- Switch to **Outline** or **Summary** to give the page more room. Return to **Chat** to continue. Replies support headings, nested lists, tables, quotes and code. Only verified references jump to the page. Links in generated text stay passive.

### Review a specific pull request

Open a document in the local repository. Choose **Review → Review a Pull Request…** or use the comparison menu below the file tree. Paste a GitHub.com PR link, enter `#42` or `owner/repo#42`, or pick a match for this commit. Switch between **Changes** and **Comments** without retyping the number. If the head or target differs, fetch the target and check out the latest PR commit in your Git client first.

For a branch with multiple changed Markdown files, open **Summary → Branch overview** (or **PR #… overview**). Choose **Summarize** to run Apple Intelligence on up to five files at a time. Click a file path to compare its exact wording. **Stop** keeps completed results in this window. A different comparison clears them. The overview uses committed Markdown only, never your unsaved edits, private notes or an external assistant. For very large changes, unavailable files or files beyond the first 100, open the individual comparison. Without Apple Intelligence you can still review local highlights and ask your chosen assistant about one file.

**Prepare Review** in a branch comparison gathers open requests verified against the changed Markdown files and revisions. Private notes, resolved items and unrelated drafts stay out. Older notes on Previous that lack a branch identity are still accessible in a folder review. Leave comparison before preparing that review. Always check the account and destination on the pending review sheet.

### Create a pull request and respond to feedback

Choose **More → Open in Editor** to make changes. Use **View → Refresh Changes** to review your saved work. Commit and push the branch with your Git client. Choose **Review → Create Pull Request…** and continue to GitHub to confirm the source and target branches, write the description and create the PR.

Choose **Review → Pull Request Comments…** and **Load Comments**. Search by author, filename or text. **Show in Diff** takes you to an exact single-line Markdown comment on the matching revision. For older comments, multiline selections or other files, use **Open Thread**. Reply and resolve on GitHub. Resolving a local note affects only this Mac.

### Ask an assistant

Use **Summary** to check changes offline. For a question about a specific change or passage, click **Ask Assistant** (the sparkles button) in the toolbar or choose **Review → Ask Assistant…**. In the right sidebar, **Chat** sits beside **Outline** and, during a comparison, **Summary**. In a compact window, Chat opens in a separate panel.

1. **Check the destination.** On a supported Mac running macOS 26 or later, Chat starts with **On This Mac** if Apple’s on-device model is available. You can ask questions offline once the model is ready. If you’ve already chosen a provider, Chat remembers it. Check the name before sending.
2. **Check the context.** Chat starts with your selection. Without one, it uses the current file’s Git diff if available or the document itself. In a comparison, use **Context** to ask about **Previous** or **Current** separately. For a different passage, select it in the reader and open **Ask Assistant** again. Switching documents ends the chat.
3. **Ask a question.** Try **Summarize**, **Review** or **Explain**. With [the Atlas rollout plan](../Examples/Atlas.md) open and **Document** selected, ask “What would trigger a rollback? Answer in one sentence and call this check Amber.” Click the eye button (**Preview prompt**) to check the question, context and recent conversation. Press **Return** to send or **Shift-Return** for a new line. Confirm sharing when prompted.
4. **Follow up.** Ask “What did we call that check, and which two tasks are still open? Give a short heading and two bullets.” In our example, Codex recalls **Amber** from the first question. Under **Verification**, the plan confirms the team still needs to run a search from the new region and compare the first ten results.

![The Atlas rollout plan with an answer from Codex, numbered citations and two highlighted tasks](../site/assets/assistant.webp)

**Review a Git change.** Open [a comparison](#review-git-changes) and choose **Git diff** in **Context**. Ask “Which setup steps changed in this file? Quote the old and new wording for each change.” Check the answer against the comparison. To share a question with the author, [comment on the passage](#highlight-and-comment) and [prepare your review](#prepare-a-review). Chat itself doesn’t post a GitHub comment.

**Check a citation.** The reader scrolls to the first matching passage and marks it in yellow. Click a numbered citation to jump to its source. During a comparison this can reveal **Previous** or switch one side to Markdown. The reader leaves missing or ambiguous quotes unmarked. Check the words yourself before relying on the answer. Switching conversations or ending the chat clears the temporary marks without editing the file.

**Ask about a marked passage.** In **Notes**, click a highlight or comment attached to a passage. Open **Ask Assistant** again and check that **Context** shows **Selection**. Use **Preview prompt** to verify the selected words. Chat doesn’t attach your saved comment or tell the provider that you marked those words. To discuss the comment itself, include the details you want to share in your question.

**If On This Mac is unavailable**, check [Apple Intelligence support](https://support.apple.com/en-us/121115) for your Mac, language and region. On macOS 26, check that Apple Intelligence is enabled in System Settings. If the model is downloading, wait for it to finish and choose **Rescan**. For a question that’s too long, select a shorter passage or use **New Chat** to clear earlier exchanges. The reader never redirects a failed request to another provider.

**Use Claude Code or Codex.** The GitHub build detects supported installations. Install your preferred command-line tool, sign in through Terminal, choose **Rescan** and select it in Chat. If the on-device model is unavailable on first use, Chat can offer an installed tool. If your saved choice is missing, choose a provider yourself. External providers may charge for usage and handle requests under their own policies.

**Control sharing across documents.** The lock menu appears for external providers. Open it in Chat, for example **Sharing with Codex**. The setting applies to every document and open chat for that provider. Claude Code and Codex have separate settings.

- **Ask** (default) prompts you the first time you send a question about a context in a chat. Choose **Send and Allow This Chat** to continue with that context.
- **Always Allow** skips confirmation. You still send each question yourself.
- **Never Allow** blocks sending to that provider and stops pending requests in open chats. It can’t recall data already sent. You can still draft and preview a question.

You can also check **Always allow Codex for all documents** in the confirmation dialog and choose **Send and Always Allow**. To bring back confirmation, choose **Ask** in the lock menu.

**Start over.** Each provider and context has a separate conversation. Follow-ups can include up to six recent exchanges from that conversation. **New Chat** clears the current conversation and keeps any saved permission. **Stop** ends the wait but can’t recall a sent request. The separate [App Store rehearsal](app-store.md) supports local chat and offers **Copy Prompt** when local chat is unavailable.

**If Claude Code or Codex is missing**, check for a current native command-line tool signed by its developer. The reader checks common installation locations, including Homebrew, local and npm directories and some desktop apps. A shell alias or script alone won’t work. If the tool appears but requests fail, check its sign-in and version. Older tools may reject the options the reader uses to restrict tools and session storage.

### Siri and Writing Tools

**Ask Siri to start a summary.** Save a shortcut once on your Mac. Use a name you’ll remember, such as “Review my page”.

1. Open a Markdown file in the installed app. In **Shortcuts**, click **+** and search the action list for **Markdown Viewer**.
2. Add **Summarize Document**, name your shortcut and close the editor. Return to the document you want to review.
3. With your Mac unlocked, activate Siri and say your shortcut’s name. Markdown Viewer opens a summary request in Chat. Check the document and provider, then send it yourself.

To reuse a question such as “Which deadlines changed?”, make another shortcut with **Ask About Document** and enter the optional question. **Show Outline** jumps to the document’s headings without using AI. If the action can’t find a document, open one, close any dialogs and try again. See Apple’s instructions for [creating shortcuts](https://support.apple.com/guide/shortcuts-mac/apd84c576f8c/mac) and [running them with Siri](https://support.apple.com/guide/shortcuts-mac/apd07c25bb38/mac).

**Polish a comment before saving.** Where [Writing Tools](https://support.apple.com/guide/mac-help/mchldcd6c260/mac) are available, select text in a comment or question, Control-click and choose **Writing Tools → Show Writing Tools**. Review the edits before saving or sending. On a read-only page, you can request a summary of selected text without changing the file.

macOS handles Siri and Writing Tools separately from **On This Mac**. Chat permissions don’t cover those services. Review [what each feature shares](https://sebastianwessel.github.io/markdown-viewer/privacy.html#apple-features) before using sensitive text.

## Print and share

Choose **File → Print…** (⌘P) for a paginated copy of the rendered document. The print panel previews the result and offers paper size, scaling and **PDF → Save as PDF**. Printing includes document properties and the contents of disclosures, and leaves your reading position intact. In a ready comparison, Print renders the current snapshot (or the earlier snapshot if the file was removed), not the combined change markup or a different working-copy version.

Choose **More → Share** or **File → Share** to send the original Markdown file using an available macOS service such as Mail or AirDrop. To send a self-contained rendered document with its images, save a PDF from the print panel.

## Preview in Finder

Select a Markdown file and press **Space** to request a Quick Look preview. Press **Space** again to dismiss it. If Finder shows source text, check whether the Markdown Viewer Quick Look extension is enabled in System Settings. Search Settings for “Extensions” to locate the controls on your version of macOS. Quick Look shows disclosure contents expanded and omits the copy and media controls. It displays text and local media first. Images linked over HTTPS can appear as they download. Open it in the app to inspect media or work with annotations. Finder manages preview providers separately from the default app. If a local image appears in the reader but is missing in Quick Look, the preview extension may only have access to the Markdown file. Open the document in the app to view its adjacent assets.

## Check for updates

### Homebrew installations

Quit Markdown Viewer and run the following commands in Terminal to keep Homebrew’s version record in sync.

```sh
brew update
brew upgrade --cask sebastianwessel/markdown-viewer/markdown-viewer
```

The project updates its Homebrew package after publishing each GitHub release. If Homebrew says you’re up to date and GitHub shows a newer release, check again later.

### GitHub downloads

For a GitHub download, check the [latest release notes](https://github.com/sebastianwessel/markdown-viewer/releases/latest) or use the app’s update command.

Choose **Markdown Viewer → Check for Updates…** to check GitHub for a newer stable release. **Automatically Check for Updates** is on by default. Turn it off in the same menu to check manually. A background check contacts GitHub at most once a day while you use the app. It sends no document or folder information.

If a newer release has an archive for your Mac, choose **Download Update…**. The app checks the ZIP against the size and SHA-256 digest published by GitHub. Open the verified ZIP in Finder, quit Markdown Viewer, and drag the new **Markdown Viewer.app** into Applications. Choose **Replace** and reopen the app. The current distribution is ad-hoc signed. macOS may block it because it has not been notarized.

If there is no compatible verified archive, review the [available releases](https://github.com/sebastianwessel/markdown-viewer/releases) or keep using your existing version. A failed check or download leaves the installed app in place.

## Report a problem

For a security concern, use the [private reporting form](https://github.com/sebastianwessel/markdown-viewer/security/advisories/new). For an ordinary bug, choose **Help → Report a Problem…**. Some error dialogs offer the same shortcut. Review the proposed diagnostic details before choosing **Open GitHub**. You can cancel here without sending anything. GitHub opens an editable bug report in your browser. Sign in if needed, describe what happened and how to reproduce it, and submit only when you’re ready.

Reports are public. The app supplies version and build, macOS version, processor architecture and a problem category. Recognized file errors also include a short ID to help identify duplicate reports. The app excludes your files, paths, note text, raw error messages and logs. Check any details you add for secrets or private information. For a security issue, use the [security policy](https://github.com/sebastianwessel/markdown-viewer/security/policy).
