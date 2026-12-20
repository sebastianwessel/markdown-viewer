# Markdown reader specification

This file defines the observable contract for the macOS reader. The reader guide in `docs/reader-guide.md` describes the shipped experience. [Verification](verification.md) records execution evidence and outstanding checks.

## Open

Launching the app by itself opens a native reader window without requiring a document or presenting a chooser. Restore the last accessible local project folder, falling back to the folder of an accessible recent Markdown document. Keep the document area empty until the reader chooses a destination. Skip root and home directories, unavailable paths, network volumes and saved paths that now resolve elsewhere. Save only a folder path in preferences. It grants no additional access.

When no project is available, show New Document and Open File or Folder in the center. Show Open Folder and Finder Favorites in the sidebar. Finder Favorites, File → Open (⌘O) and the folder menu’s Open File or Folder lead to the system Open panel. macOS owns the sidebar and grants access to the chosen destination. Do not copy its contents into the app’s project favorites. In the direct build, add Home, Desktop, Documents and Downloads under Locations without enumerating the destinations until selected. The direct build also offers Open Pull Request in the center. With no checkout selected, that command asks for a local repository or a folder inside it before showing the PR sheet. Cancel leaves the reader usable. Reopening the app brings an existing reader forward when one is available. The App Store test build offers authorized file and folder access only and omits repository actions.

An explicit open request takes precedence over startup restoration. Open local UTF-8 Markdown from Finder or File → Open. Bring an existing reader for the requested file forward. For new readers follow the system tab preference and group compatible windows by browsing root.

File → New Tab (⌘T) requires a root and opens it without selecting a document. Offer Open in New Tab and Open in New Window on readable local files in the sidebar. These explicit destinations leave the original tab intact and open the working file even when the originating tab shows another revision. Keep history, viewport and comparison per reader.

## Read

Render headings, paragraphs, emphasis, links, lists, fenced code, and tables as selectable native document text. Display checked and unchecked task-list states. Apply syntax colors to recognized fenced-code languages and keep unknown languages legible in monospace. Copying highlighted code preserves its text. Selections must span inline formatting and use the same text coordinates as navigation and annotation highlights.

The toolbar’s More (…) → Appearance submenu and View → Appearance share the same choices. Auto follows macOS by default. Light and Dark override it. Check the selected preference in both menus across windows. Keep the More symbol stable. Use View → Text Size to adjust reading size. Apply these preferences to open documents and remember them across launches. Keep headings, code, list markers, links and diagrams legible when the appearance changes. Preserve the current selection and annotations.

Keep the document in a centered reading column. Scale its hierarchy and vertical rhythm with the reading size. Give related list items closer spacing than paragraphs. Draw continuous quote rails and thematic breaks. Keep tables selectable and legible when the window narrows. Preserve the source offsets of cells and annotations as their presentation changes.

Preserve syntax colors for tagged Bash and dotenv blocks in reading, rendered, raw and mixed comparisons, including inline removals. Keep the original text, line endings and selection coordinates. Never expand variable references or run displayed code.

Show fenced code as a distinct panel with a language label when available. Offer Copy in the app, with plain-text clipboard output, confirmation, a context menu action and a keyboard equivalent. Exclude fence delimiters and surrounding list or quote prefixes. Quick Look shows the same document without app copy buttons.

Support the GFM task-list, strikethrough, table and autolink extensions, plus common GitHub document conventions: five labeled alerts, numbered footnotes and return links, Unicode emoji aliases, linked image badges, explicit anchors and disclosures. Present delimited YAML front matter in a scrollable popover under More → Document properties and View → Document properties. Disable the command when no properties are available. The reading surface starts with the Markdown body. Nested mappings and lists expand independently, and values support native selection and copying. Preserve the order, nested mappings and sequences, scalar types and multiline values. A source fallback keeps unsupported or malformed metadata readable. Show supported README HTML through native text, attachments and disclosure controls. The app allows collapsing sections; Quick Look presents their contents expanded.

The document hierarchy follows Apple's typography guidance and GitHub Primer's Markdown scale and paragraph rhythm. Code copying and GitHub extensions follow the conventions readers encounter on github.com. [Apple typography](https://developer.apple.com/design/human-interface-guidelines/typography) · [Primer Markdown styles](https://github.com/primer/css/tree/main/src/markdown) · [GitHub formatting syntax](https://docs.github.com/en/get-started/writing-on-github/getting-started-with-writing-and-formatting-on-github/basic-writing-and-formatting-syntax) · [GFM specification](https://github.github.com/gfm/)

Preserve GitHub-style inline and display math as selectable TeX. Retain Markdown-sensitive characters in recognized spans and leave code spans, fenced examples, escaped dollars, prices and following text intact. Use the [rendering corpus](rendering-quality.md) to check offsets through nested tasks, escaped pipes, reordered notes and image fallbacks. See the [typesetter evaluation](math-evaluation.md) for the conditions for introducing a dependency.

## Navigate

Focus Files in a restored or newly opened folder without a document. Offer the sidebar toggle and, in the direct package, access to pull requests. Add the document controls on first navigation. Keep their order through reading and comparison.

Use the local file under the pointer for context actions. New Document proposes that folder. Offer Show in Finder, Copy Pathname (⌥⌘C), Rename (Return) and Move to Trash (⌘Delete) for eligible files. Scope bare Return and destructive shortcuts to the file list. Never modify a virtual Git entry. Verify the selected file and the version in every reader before accepting a move. Require a writable containing folder, a regular Markdown file and a visible Markdown name in the same folder. Keep the existing extension if omitted. Protect edits, pending saves, comparisons and comment or Chat drafts. Reject duplicate files and unrelated saved notes.

On rename, carry the working copy’s notes, in-memory drafts, stars, recents and navigation to the new path. Keep historical review anchors at the original path. Preserve the active passage. Confirm before using system Trash. Leave notes at the original path for Finder recovery. Return to the previous destination or the empty folder. Never fall back to permanent deletion.

On return to a clean reader or reopening the same file, check for changes to its identity, date, size or availability. Reload changed text while preserving the scroll position. Leave active drafts, comments, unfinished questions and pinned comparisons alone. Distinguish unavailable local files and unreadable text from missing working copies in a repository.

Open a documentation folder through File → Open Folder. Use a root-level README or index as the landing page when available. In the direct build, opening an individual file infers its nearest Git root, including worktrees, and otherwise uses its containing directory.

Keep file navigation and creation together in the leading sidebar. The folder button at the top opens a file or folder, switches to a different folder or navigates to a parent folder. Ask for authorization if needed. In a checkout, present Branches, Pull Requests and Files as collapsible groups in one native outline with one scrollbar. Keep the current file as the sole file selection. Use a checkmark and accessibility value to identify the active branch comparison or PR. Load their children asynchronously on expansion. Separate local and fetched remote branches. Keep Number or URL available while loading PRs and offer a retry after failure. Ignore cancelled loads and results for a previous repository. Restoring a folder and browsing files must not initiate GitHub PR discovery. Load directories as needed, reveal the active Markdown document, and skip hidden, build and dependency directories and symbolic links in the ordinary file tree. Group Outline, Notes, comparison Summary and Chat in the trailing inspector. Keep Notes visible during file navigation and update its contents for the selected document. Both side panes can be resized, collapsed, and reopened independently. Show the current file and its path from the browsing root in a native path row above the central reading surface. Clicking a breadcrumb folder reveals it in Files → All files.

Use one compact menu beside the star at every window size. Offer All files, Changed files when available, Recents and Favorites. Changing the list preserves the selected comparison. Recents remembers the 20 most recently opened Markdown paths with the newest first. Favorites lists starred documents alphabetically. The star beside the menu targets the active document. The context menu targets the clicked file. Save both lists locally per browsing root, independently of the app-wide Open Recent menu. Clear Menu removes system and sidebar recents across windows and forgets the startup folder while keeping favorites and notes. Follow visible headings as the reader scrolls without altering history. Show a parent path to distinguish matching names. Omit inaccessible entries unless available in the active Git comparison. Opening a document from a list follows the same navigation and comparison rules as opening it in the tree.

Follow same-document fragments and relative Markdown links in the current reader window, including names with encoded spaces and heading destinations. A directory link may open its README or index. Track navigation through files and headings with Back and Forward. Restore the viewport on return and keep the current page and history intact if a target cannot be opened. Keep print, sharing, the title, outline and annotations bound to the active file. While editing, navigation through Files leaves a clean editor and proceeds in place. While unsaved or saving, open another readable local file in a new tab. Keep the original file selected in the draft’s tab, including when a chosen revision has no readable local original.

Use the toolbar’s Find in Document field and the Edit menu for search. Search the last focused visible revision, defaulting to Current or to Previous for a removed file. Ignore case and diacritics. Select matching text and bring it into view. Search wraps in both directions. Report a miss without changing the selection. Escape clears the query and returns focus to the document. Clear the query when switching files. Support Use Selection for Find (⌘E) and show the match position where space allows. In Edit, use the native find bar on the focused draft or Preview. Allow Find and Replace (⌥⌘F) only on editable text. Keep search in a focused Chat transcript or review preview local to that view.

## Images

Render relative image paths that resolve inside the document directory, including subdirectories and paths with encoded spaces. Skip nonregular local files and images exceeding 64 megapixels across all frames, 1,024 frames or 32,768 pixels per side. Bound Markdown reads to 32 MiB and local image reads to 64 MiB. Reject URL credentials, literal IPs and local host suffixes for initial remote images and redirects. In the direct build fetch each referenced HTTPS image URL once per document load. Remote image requests are automatic, ephemeral, and bounded to 10 MiB with request and resource timeouts; reject redirects to insecure schemes. Keep surrounding text readable when an image is unavailable. Explain the remote request and resulting disclosure to the image host in the reader guide.

Accept static, self-contained SVG up to 2 MiB, 10,000 elements and 64 levels. Reject external references, active content and unsupported declarations before native rendering. Retain transparency and authored colors. Resolve local light and dark picture variants independently of a missing fallback. Print the light variant. Keep the alternative text selectable when an image cannot be drawn.

## Diagrams

Render fenced Mermaid locally using a native parser, graph layout and drawing backend. Reduce avoidable crossings and overlaps in flowcharts while preserving their labels, connections and declared direction. Use the same diagram in the reader, inspector and Finder preview. Keep document text readable when a diagram has a syntax error.

Preserve authored accessibility metadata and provide a label summary when available. Show a useful diagnostic with the original code for unsupported statements. Keep source with a warning alongside diagrams with ignored styling or actions. Keep diagnostics out of copied code and source ranges. Surface the first issue while inserting a diagram. Reproduce the [baseline](mermaid-baseline.md) before changing the pinned renderer or layout selection.

## Inspect

Allow panning, zooming and fitting an unlinked image or rendered diagram directly on the page. Keep controls hidden at rest. Reveal them on pointer hover or keyboard focus without moving the figure or changing its zoom. Small media groups the actions in a compact menu. Provide controls there to open just that item in a window or in macOS full screen. Fit the entire item inside a newly opened inspector, preserving its aspect ratio and centering small as well as large media. Keep it fitted as the inspector resizes until the reader zooms manually. Returning from inspection preserves the reader's place. Linked images retain their link action.

## Review annotations

Highlight Privately remembers a passage on this Mac without requiring a comment. Reveal Notes and select the Private Highlight, or the existing annotation on that passage. The reader can return to it later or add a comment with Return. Only an explicit change to a review request type can make it eligible for feedback. Use a speech bubble for Add Comment and sparkles for Ask Assistant. Give both toolbar buttons accessible names and tooltips. Keep ⇧⌘M for adding a comment and a margin marker for opening it. Show saved comments in Notes in the right inspector and distinguish them from plain highlights. Store annotations separately from the original Markdown. Reopen the document after an external edit and restore unambiguous annotations. Keep a note available for review and manual reattachment when its passage has been removed or its match is ambiguous. Support editing a comment and deleting an annotation. Place a trash button beside each note. Confirm deletion against that specific entry even when a different row is selected.

### Commenting modes

In Reading, offer Comment and Highlight Privately after a deliberate pointer selection of one continuous passage. Choosing a mode while those controls are visible starts that passage’s comment immediately. Also offer the context menu and ⇧⌘M for a selected passage. Keep keyboard selection, Find, restored selections and ordinary copying free of automatic editors. Focus the text field beside the passage. Show its excerpt, type, a useful prompt, Save and Cancel. Support multiline input and ⌘Return. A whole-document comment or missing anchor uses the same controls in a sheet. Protect unsaved edits when leaving.

For repeated feedback, choose a per-window intent from Review → Auto-open Comments. Take Private Notes, Ask Questions, Request Changes and Mark What to Keep reveal Notes alongside the current file tree and start the appropriate editor on each drag. A one-off type edit changes only that comment. Show a short instruction and Done. Keep manual sidebar choices during navigation and restore the earlier sidebar on Done when it was opened automatically. Opening a PR or reviewing changed files starts with ordinary selection, without automatically composing comments. An incoming agent review opens Notes for one document and offers a feedback preview. Starting a mode never submits a review.

Quick saves keep the file tree and reading location. A marker edits its own comment. Offer edit, resolve or reopen and confirmed deletion in context. Keep resolved comments in Notes and leave their passages unobstructed. Preserve keyboard access, direct reattachment of missing passages and protection against stale selections across files and revisions.

### From a note to a review

Use Private Note by default. Allow Question, Change and Preserve on a passage or a whole document. Bind the note to the focused revision, original quote and verifiable source range. Keep notes in private per-user Application Support storage. Import companion files only by explicit action, as private notes. Never write into a source document to annotate it.

Prepare Review gathers open requests for the folder or repository. Let the reader link related requests, select a subset, optionally add a review focus and inspect both a readable overview and the exact Markdown. Include a related ID only if both requests are selected. Check eligibility again at delivery. Leave private notes, bare highlights and resolved requests out. Preserve the selected working files in a local snapshot at handoff. Keep the saved snapshot separate from the outgoing text.

A local agent can request review of one Markdown document through the bundled helper or a bounded MCP session. Show who is waiting by identifying the file and make cancellation available. Deliver only an explicit response to the live request. Navigation, closing and expiry cancel the wait. Treat imported replies as unverified text associated with known request IDs. Never execute instructions in an imported reply.

GitHub review uses the signed-in GitHub CLI on demand. Check the repository, pull request head and local comparison base. Only attach inline feedback to verified locations. Require explicit inclusion of unmatched feedback in the summary. Preview the account, destination, exact Markdown and formatted feedback. Submit Review publishes one comment review. Keep Create Pending Review as an explicit alternative. Offer editable GitHub suggestions on verified Current lines only. Start from complete source lines even for a partial selection and never reinterpret a prose request as replacement text. Recheck privacy, account and revisions before posting. Never retry an uncertain write automatically.

### Checking a handoff

Compare the saved copy with the current files independently of Git. Separate changes near requests from other edits in those same files. Expose ambiguous and missing locations without guessing. Include a full source comparison so a changed URL with an identical visible label is discoverable. Show imported responses alongside evidence. The reader decides whether to resolve, keep open or flag another edit. Recheck evidence before accepting decisions and surface later changes again. Follow-ups include eligible outstanding requests and flagged edits. Deleting a review leaves the notes and documents intact.

A resolved request can become a proposed decision record after explicit verification. Require a title and rationale, preview the exact Markdown and save only to a new file.

## Write Markdown

Start at the top unless the reader selected a passage. Keep marked text, ordinary paste and inserted Markdown literal. Let ⌥⌘1 through ⌥⌘6 set heading levels. Pairing respects code fences and closing markers follow the last non-space character. Keep the saved source authoritative, including its original newline and byte-order conventions. Stage a save privately on the destination volume when permitted. Clean up after success, conflict or cancellation.

Read, Edit and Compare act on one document in one reader. Offer Edit Markdown (⇧⌘E) for a readable local original from Read or a ready working-copy comparison. Leave the comparison before editing. A branch, PR, deleted revision or loading comparison cannot be an edit target. Keep Files available and map the reading selection or visible passage to source when possible. Focus the existing writer when another reader requests the same file.

File → New (⌘N), New Document beside the star in Files and the folder context menu focus a new draft immediately. Reuse an idle empty reader. With a project document open, add a native tab in that project. Suggest the chosen local folder, then the active file’s folder or the project root. Ignore unavailable folders and paths outside the project. Create no file until Save. Read on an untitled draft offers Save. Cancellation preserves Edit. The saved document stays in the same tab.

Show Outline in the right inspector when space permits, including before the first save. In Live and Source, derive headings from the latest Markdown, follow the caret and scrolling, and jump to the chosen heading without selecting text. Keep headings navigable in large drafts. Hide review tabs while editing. Restore side panes temporarily hidden to accommodate Preview when it closes.

Live and Source (⇧⌘R) share plain Markdown, selection and undo. Live formats text during entry and reveals syntax for targeted edits. Source shows every character. In ordinary prose, complete `**`, `__`, `~~`, backticks, square brackets, parentheses and braces. Preserve single-asterisk list entry, escapes, code, pasted text and marked input. Accept a pending closer with Tab or by typing it. Delete an empty pair together. Store the inserted Markdown in the text, keeping completion state temporary.

Share commands between Format, the slash chooser and shortcuts. Provide native editing sheets for links, images, tables and Mermaid. Reopen supported objects at the caret or from a full selection. Use optional side-by-side Preview (⇧⌘P) for rendered blocks, local media and diagrams from unsaved text. Preserve the caret and avoid remote requests. For more than 262,144 UTF-16 units, use plain source and explain why live formatting and Preview pause.

In Live and Source, use Format or ⌘Return on a parsed task line to change only the checkbox character. Allow one focused task at a time, including nested tasks. Keep selection, undo, redo and normal explicit saving. Disable this command during input composition, outside parsed tasks, across lines and in plain-text fallback.

Save explicitly (⌘S). Preserve UTF-8, the original byte-order mark and the first line-ending convention. Reject external file changes and unsafe replacements. Reserve Save As (⇧⌘S) destinations against other writers. Follow the saved copy in the current tab and keep the original in Back history. Refresh open readers and folder listings after a successful save without checking out another revision or dismissing a comment.

Protect unsaved changes on close, quit and switching to Read or Compare. Save or discard before continuing. Cancellation or failure keeps the draft open. Restore the inspector on exit and the mapped selection when possible. Compare, review, Assistant, printing and sharing act on saved content outside Edit.

## Edit externally

Offer the same editor list under More → Open in Editor and File → Open in Editor. List the remembered editor first with a checkmark. Include Choose Editor… to browse for another app. Open the current document in the selected editor.

## Review repository changes

Offer Changes for documents in a Git working tree. Compare the file on disk with the version in the current branch’s latest commit. A single comparison includes the net staged and unstaged edits. An untracked file or a file in a repository without a commit appears as added. A deleted file can be opened from Changed files. Recognized renames retain the earlier path.

Show change states in the ordinary folder hierarchy. The Changed files scope uses the same folder tree restricted to affected paths, including missing files. Marked files open comparisons by default. After choosing Read, ordinary file lists open readable files in Read. Changed files and deleted snapshots still lead to comparison. During comparison, the left sidebar footer lists Previous above Current, following the reading order of the two panes. Full ref and commit details remain available in its accessibility help and tooltips. The View menu provides the same baseline choice when the sidebar is hidden. The trailing outline follows the current version, or the earlier version whenever the current snapshot is missing.

Offer Previous and Current selectors for the comparison target and source. Both support local and fetched remote branches. Working Copy compares disk changes with Last Commit. For a branch pair, compare the source commit with its merge base with the selected target. Read both Markdown versions from Git and use that same commit range for Changed files. Keep both choices across document navigation within the repository. When the target disappears or the available history has no merge base, show an explanation and let the reader choose another option. [GitHub branch comparisons](https://docs.github.com/en/pull-requests/reference/branches#three-dot-and-two-dot-git-diff-comparisons)

Keep feedback in the same workspace across reading and comparison. Preserve a visible changed-file tree when changing intent. Group comments by passage and identify Previous and Current in Notes. Keep the unresolved count and the return to Changed files available without resetting the baseline. Use the range, digest, path and commit on the actual revision. A valid hidden note may reopen split view or show only its own pane as raw Markdown. Never jump to identical wording on another revision or enable a stale action after navigation.

Offer a contextual comment button on a matching connection and a Review menu command (⌥⇧⌘M). Anchor a replacement or addition on Current and a deletion on Previous. Require a continuous source range. Inline selections must map entirely to Current, or entirely to Previous for a deleted file. Preserve exact selections through layout and rendering switches and protect unsaved comments when changing revisions. Keep comments disabled for read-only handoff comparisons. Revalidate feedback privacy at final delivery and discard unsent snapshots on cancellation.

Keep the reading view separate from comparison. Offer independent **Rendering** (rendered Markdown or raw Markdown) and **Comparison layout** (inline or side by side) choices using compact labeled icon controls and corresponding View menu choices. Start with rendered Markdown and side-by-side comparison.

Raw Markdown preserves every source character, line ending and selectable offset. Apply visual emphasis, strike, underline, link color and code shading from the parsed document without making links active or interpreting markup in code.

Place an independent rendering switch with each revision heading in the split view. A missing version has a disabled switch. Keep scrolling linked in both mixed orientations and show source changes, including YAML differences, without an extra properties entry for the same change. The View menu indicates mixed rendering when the two visible revisions differ. Selecting a rendering command there sets both versions. Inline comparison follows Current, or Previous when Current is absent. Changing rendering in inline comparison sets both sides. Preserve each version’s rendering across layout changes, navigation and review toggles in the same window.

Inline comparison uses underline and tint for added text, strikethrough and tint for removed text, and colored margin marks. Compare rendered prose by words where the Markdown blocks match. Show old and new blocks for structural changes and source excerpts for changes such as link targets. Raw inline comparison preserves Markdown syntax and marks edited lines. Side by side displays the earlier snapshot on the left and the current snapshot on the right, with distinct change margin marks and tinted affected text. Emphasize changed words within comparable small replacements and changed lines in paired same-language code panels. A narrow central gutter connects the actual visible text ranges with curved bands: green for insertions, red for removals and blue for replacements, with a red earlier and green current edge for replacements. Taper insertions and removals to the opposite insertion or deletion point; when a counterpart is offscreen, taper to that viewport edge. Hide connections when both endpoints are offscreen. Draw from the laid-out text geometry after wrapping, scrolling or resizing. Hover a connection to identify the change and click to navigate to it; the change list and Previous/Next provide equivalent keyboard and accessible navigation. Align scrolling using corresponding change boundaries, allowing for different document lengths and wrapping. Identify a file absent in either revision rather than implying it is an empty document. Raw side-by-side views retain the exact Markdown of each snapshot. Review front matter changes from the rendered change list or the Document Properties control, which can display either metadata snapshot. Previous and Next step through changes in the selected comparison; the change list identifies additions, removals and modifications in words. Closing Changes restores the regular reader and its scroll position.

For comparison, use local Git if available and leave the working tree, index and repository configuration untouched. Disable external diff helpers and configured filters while inspecting the working tree. The user can refresh explicitly after saving in an editor.

### Reviewing a pull request

Open Pull Request (⇧⌘P) accepts a number, pull/42, qualified reference or GitHub link from a local checkout, including a folder without an open document. Keep input when retrying repository detection. Start guided file review with the changed tree and the Summary inspector. Allow direct selection of Outline. Rank up to six excerpts from the pinned Markdown pair locally, independently of display layout. Identify omissions. Show both sides with non-color cues, reveal evidence, support comments, and remember progress for up to 128 unchanged comparisons during a window session. Reset progress for a changed snapshot. Checking an excerpt never acts on GitHub.

Show an exact value transition when the surrounding text agrees. Summarize the active file’s diff in Chat using grouped Markdown and verified evidence. Keep complete sections of a partial diff in a separate labeled context. Leave an existing draft intact. Render answers with passive Markdown, including headings, nested lists, quotes, code and compact tables. Never load assistant-provided media or make model-provided URLs actionable.

For a branch with multiple changed Markdown files, offer an explicit, on-device overview in Summary. Pin the root, common ancestor, target tip and reviewed commit. Process up to five files per request and 100 per comparison. Use separate model sessions and bound the input for each file. Identify skipped files. Stop work on cancellation, leave completed entries available for the same revisions and let the reader open the verified path from each result.

Accept a GitHub.com pull URL, number or repository-qualified reference scoped to the current origin. Keep Changes and Comments in one sheet. Require explicit selection for ambiguous matches and verify the PR repository and both revisions before using it as a feedback destination. Pin both PR commits by ID, independently of the checked-out branch. Require both commits locally. Show fetch guidance if either is missing. Keep branch feedback restricted to the verified changed set. Never infer a Previous note’s branch from the common ancestor alone. Revalidate the selected destination before sending feedback. Load searchable inline comments when the reader chooses a pull request and navigate only to unambiguous lines or ranges that match the head and patch. Keep both pinned revisions read-only. Offer Edit Locally for a matching Current comment only after checking the local checkout, revision, path and file contents. Revalidate before selecting the line. Use a separate tab or an existing clean editor. Preserve drafts and show the request with its thread link while editing. Allow explicit, undoable application of a single unambiguous suggestion to an unchanged matching draft. Offer Save & Review in the editing tab and Update Pull Request in Review for the saved file. Keep older and ambiguous comments readable. Offer a direct reply to the verified discussion using the signed-in account. Use GitHub’s thread state and permissions to distinguish open discussions from resolved comments. Offer an open-only filter. Require an explicit action to resolve or reopen the root discussion and verify its current state before sending. Keep REST comments and GitHub thread links available if thread state cannot be loaded.

In the direct build, show a rendered and raw comparison of one saved Markdown file with the open PR head before committing. Identify the GitHub account, commit identity, repository, branch, PR and path. Allow editing the commit summary. Only Commit and Push may advance the verified local source branch and update the same PR. Protect staged work, unrelated files, remote configuration and existing commits. Reject ambiguous PRs, forks, detached or mismatched branches, conflicts, partially staged target files, changed snapshots, and unsupported Git policies. Never force-push. Preserve a local commit when delivery fails. Show its ID and offer a guarded push-only retry that recognizes previous success. Refresh the original comparison only when it is still showing that PR. Leave replies and resolution explicit.

Offer Propose File on GitHub for a saved new Markdown file in the project. Use the recorded default branch of the verified origin, falling back to the current branch if necessary. Reject ignored, staged, tracked or conflicting paths and preview the destination and saved text. After explicit confirmation, use the signed-in GitHub CLI to create a new branch with only that file and open a PR. Recheck the file and destination before sending and report any partially created branch. Offer direct PR creation for branches already pushed. Retain the browser fallback without putting document contents in URLs. Neither path changes the local checkout or index.

### Optional assistant

Open a resizable chat beside the reader from the toolbar, review menu or review summary. Use the visible selection first, then the current file diff or Markdown. Offer each available comparison side by name. Use the right inspector with Outline and Summary, falling back to a floating panel in compact windows. Reuse the chat for the same reader and close it on document or revision changes. A different selection replaces only the passage threads.

Keep unsent text for up to eight documents per tab in memory. Restore a question only for the same document version, including a deliberate in-app save. Discard stale evidence, approvals and conversation history. Clearly indicate that the context is fresh and require Send again. Closing the tab forgets the drafts.

Offer On This Mac in both packages using Apple’s on-device Foundation Models system model on supported Macs running macOS 26 or later. In the direct package also discover signed native Claude Code and Codex installations locally. For new chats, follow Default Assistant. Last Used initially prefers the available on-device model, then an available external tool. Keep open chats and drafts with their chosen provider. Require an explicit choice if that provider becomes unavailable. Only the explicit Summarize File Changes action may start an on-device answer directly. Never automatically submit an external request, a shortcut or an ordinary draft, or retry with another provider. Show the destination and an exact prompt preview on demand.

Use a fresh local session for the previewed prompt. Never send that request to a cloud model or external tool. Check model readiness before generation. Explain availability, unsupported languages and context limits. Suggest a shorter selection or New Chat when the prompt is too long. Allow rescan and cancellation. Keep a stopped or failed question available to retry.

Store a sharing choice for each external provider across all documents. Default to Ask and confirm the first send per context in a chat. Renew session approval for a new selection, rescan, New Chat or a draft carried between threads. Always Allow skips confirmation for that provider only. Never Allow blocks sending, cancels pending requests and preserves local drafts and preview. It cannot recall data already sent. Let readers switch policies from Chat. Apply policy changes to every open window and invalidate pending confirmations and temporary grants. Only explicit approval can persist a choice from a sheet. Escape and Cancel preserve the unsent draft and current setting. Never promote old file permissions.

For every provider keep separate in-memory histories by document context. Include at most six completed exchanges within 32 KiB in a follow-up. Omit saved comments, highlight metadata and unrelated files. After revealing a note, prefer the indicated revision’s selected words when reopening Ask Assistant. Keep the waiting-agent workflow separate.

Offer numbered links only for unique, verbatim quotations from the supplied context. Scroll to the first visible match and mark the answer’s passages in the reader, with an underline on the active one. Clicking an earlier answer’s number restores that answer’s marks. Resolve selections against the original displayed span and Git hunks against the matching revision. Never guess a target or navigate to provider-supplied links. Hide marks with the chat and clear them on reset, replacement and close. Preserve the document, selection and annotations.

For external providers verify the chosen executable again before each request. Request isolated, temporary sessions with restricted tools, bound reply size and wait time, and allow cancellation. Keep a stopped or failed question available to retry. Distinguish permission, authentication, connection, usage limit and unsupported tool failures without exposing provider diagnostics. Style headings and bullets in replies while preserving literal code and exact prompt previews. Never auto-apply an answer or load remote content from an answer. Keep Copy Prompt available in the sandbox if the on-device model is unavailable.

### Siri and Writing Tools

Provide Ask About Document, Summarize Document and Show Outline as actions for custom shortcuts on Mac. Users can run saved shortcuts by name with Siri. Require an unlocked Mac and an active reader, bring it to the foreground and explain how to recover if unavailable. Accept an optional question and open the question or summary request as a draft. Show Outline navigates directly to the outline. Never send a prompt or return document content, paths or answers to Shortcuts.

Offer system Writing Tools where supported for read-only selections and plain-text comment and chat drafts. Preserve the document and review anchors. Keep Save and Send explicit. Explain that macOS processes these system actions separately from in-app chat.

## Print and share

Keep text searchable when saving a rendered page as PDF. Include expanded details and useful alternative text for unavailable images. Copy Image places the visible image on the system pasteboard. Keep a search in progress when focus moves between the toolbar and the same page.

Offer macOS Print from File and ⌘P. Print the complete rendered document using the selected paper size, light paper colors, local and loaded media, expanded disclosures, and the print panel’s PDF destinations. Exclude interactive reader controls and annotation markers. During comparison print the intact current snapshot, or the earlier snapshot of a removed document, and disable printing while the snapshot is unresolved. More → Share and File → Share offer the active document’s original Markdown URL through macOS sharing services. Disable both commands for historical-only files.

## Finder

Retire obsolete Quick Look work when a newer preview arrives or the preview closes. Avoid loading media for inactive previews or raw comparison panes.

Ship an installable application registered as a Markdown viewer and a Quick Look extension for rendered document previews. The preview renders locally available content immediately and can fill in HTTPS images as they arrive. The app supplies annotation and media inspection controls. Let the user choose the default viewer in Finder.

## Resources

Use native macOS text, graphics and windowing. Render Mermaid only when a diagram occurs. Opening a document or its media must not require a web engine, JavaScript runtime or external layout process.

## Interaction continuity

The [native interaction contract](design.md#state-consistency) defines the coordinated reading, editing and review states. Use the same command path from toolbar, menus and keyboard. Keep reading and review intent distinct from file filtering, baseline choice and comparison presentation. Choosing an item in Changed files opens a comparison. The other file lists respect an explicit choice to read a local file and return to reading for clean files. History retains the destination and relevant presentation context. Loading, error, absent and clean comparison states must stay visibly distinct. No obsolete async result may replace the active file, comparison, or tree. Keep all displayed context attached to the active destination and preserve an independent sidebar's visibility unless a command explicitly asks to reveal it.

An annotation operation must remain bound to its originating document. Highlighting an already annotated passage reveals that note instead of creating another plain highlight. During comparison, anchor to the selected revision. Reject unmappable inline selections and offer side by side for deletions. Source-only features such as opening in an editor or sharing the original are available only for an accessible local file.

## Accessibility and localization

Use the [native design guide](design.md) for action groups, navigation, comparison layout, and narrow-window behavior.

Use native controls, meaningful accessible names and localizable interface strings. Support keyboard navigation and system appearance. The app ships English and German interface text.

## Document trust

Treat Markdown and diagram text as document content. Reading a local document must not execute author-provided JavaScript.

## Diagram layout decision

The reader and Quick Look use the MIT-licensed [MermaidKit 2.13.0 release](https://github.com/2389-research/MermaidKit/releases/tag/v2.13.0) from 2389 Research for parsing, layout and vector drawing in-process. Both bundles include the upstream license. SwiftPM resolves no transitive packages for the Apple build. Parse the entire diagram so an unfinished connection cannot silently disappear from a review. Use the source fallback for unsupported diagrams and retain vector output for zoom and print. The engine can ignore advanced styling and interactive directives.

For flowcharts with 2–48 edges and up to 32 nodes and groups combined, the reader compares up to four spacing choices using MermaidKit’s rendered geometry. It prioritizes node and label obstructions, then other layout warnings, then connector crossings. A tie keeps the earlier choice. Larger charts use the engine's regular layout to limit the time spent opening a document. The reader and inspector share the selected geometry across appearance changes.

## YAML front matter

The app and extension compile pinned LibYAML 0.2.7 sources. The reader uses the native event API to retain value order, type and source ranges, and ships its MIT notice with both bundles. Anchors, aliases, complex keys and custom tags use the readable YAML fallback. [LibYAML source revision](https://github.com/yaml/libyaml/tree/1ebd83d894d4fc476a23977e85a2164c28aadf6b)

## Emoji data

The reader ships a compact alias-to-Unicode table derived from GitHub’s gemoji v4.1.0, a tagged release maintained in GitHub’s gemoji repository. The pinned source blob is `65d4c8db9b110c241c7238ac0b0bbae6f8e6d0d7`. The app and extension each include the roughly 34 KiB table and its MIT license. The operating system draws the glyphs. [Pinned source and license](https://github.com/github/gemoji/tree/v4.1.0)

## Implementation boundaries

The application owns document windows, the outline and editor selection. The reusable rendering component owns Markdown interpretation, heading destinations, media rendering and document resource access. Finder owns preview presentation and chooses which installed preview provider to invoke. File associations change through the user’s Finder preferences. The distribution target is macOS 14 or later.

Changes to user-visible behavior update the corresponding acceptance scenario and guide in the same change. A successful build establishes compatibility with the SDK used for that build. Interactive behavior and performance claims require separate observations.

## Updates and support

Offer Settings (⌘,) in both packages for appearance and text size. Synchronize those choices with View. In the direct package, include Default Assistant, per-provider sharing choices, setup guides, a rescan of signed tools, manual checks and automatic updates. Distinguish tool verification from account authentication. Sign-in stays with the external tool. Keep Check for Updates in the application menu as well. Check the official public GitHub repository at most once a day automatically. Only offer stable releases newer than the installed numeric version. A check must not upload reading history, document details or file paths. Keep unavailable or failing background checks quiet and explain manual results. A compatible user-requested download must match the expected release, name, architecture, size and digest. Preserve quarantine. Keep installation a deliberate Finder action.

Offer a guide and reporting action under Help. Provide a report shortcut on recoverable opening, annotation and editor errors without suppressing system recovery options. Preview only allowlisted diagnostics before opening a public GitHub bug form. Leave final submission to the user. Never send file content, personal paths, raw error messages or reports automatically.

## Distribution and privacy

Both editions provide Help → Privacy Policy and the same local Markdown reader. Direct builds support Git and the external tool actions described above. Bound each local Git inspection command to 30 seconds and 32 MiB of standard output, and interrupt it when the task is cancelled.

The App Store rehearsal described in `docs/app-store.md` uses a separate identity and a sandboxed app and extension. Limit file access to user-selected files and folders, explain how to open a folder for related files and keep review data local. Omit the CLI, alternative updater, Git actions and external provider invocation. Keep local chat and prompt copying available. Never fetch remote images in either sandbox rehearsal target.
