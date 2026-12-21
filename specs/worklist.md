# Reader development

Capture new feedback here while work is in progress. Use [GitHub Issues](https://github.com/sebastianwessel/markdown-viewer/issues) for the discussion and link the issue here when one exists. Keep private documents, branch names and logs out of public reports.

## High priority · Rendering quality and GitHub compatibility

Keep [cross-surface rendering](rendering-quality.md) alongside the release and interaction checks below. Re-run the corpus and compare [diagram geometry](mermaid-baseline.md) before changing any rendering dependency. Record remaining layout, accessibility, offline and fidelity gaps in the verification record.

- [ ] **Inspect a release installation.** Repeat Finder previews on a clean Mac with the Store extension, including image access, VoiceOver descriptions and keyboard navigation. Print the large-text sample on paper.
- [ ] **Keep native math experimental.** The [sandbox prototype](math-evaluation.md) required library internals. Before shipping typesetting, verify a supported font loader, distribution notices, inline selection, spoken navigation and Finder. The reader keeps selectable TeX.

## GitHub verification

- [ ] **Verify publication with a writable test PR.** Local Git and simulated GitHub tests cover selected files, one commit, push retries and lost PR responses. Exercise the live success and permission-denied paths in a designated repository.

## Inbox

Add a short entry with what you were trying to do, what got in the way and what a better outcome would look like. Check for an existing item before adding another. An idea in the inbox is a proposal, not a release commitment.

- [ ] **Compare assistant answers.** Ask the same question about a changed timeout and rollback procedure in On This Mac and Codex. Check the facts and references against the document. Use a public example.

## Checks still open

- [ ] **Check the full [interaction review](native-review.md) on a second Mac.** Open from Finder, switch from a selected passage to Edit, open a sibling tab while typing, then compare the saved file. Test all system tab preferences, tab detachment, and quitting with several dirty tabs. Keep a PR open in a separate tab and verify that no local edits alter either pinned revision.
- [ ] **Try writing on a second Mac.** Check VoiceOver, IME composition, iCloud conflict handling, sandboxed Save As and local images with a fresh file grant. Test the fallback for very large documents.
- [ ] **Resize the inspector by hand.** In a narrow and a wide window, drag the right divider, open Chat, resize it and return to Notes. Verify that Notes returns to its previous width. In-process mouse drags passed at 1000 and 1200 pt in English and German. Check with a physical pointer, Full Keyboard Access, VoiceOver and Increase Contrast. Include spoken file statuses and selected rows in the Files sidebar.
- [ ] **Check the first folder permission prompt on a clean Mac.** Choose Documents from Locations, cancel once, then grant access. Verify that canceling preserves the starting window and that a successful choice opens only the selected directory.

## Recent changes

| Feedback | Outcome | Checks |
| --- | --- | --- |
| Find changes in collapsed folders without a second line on each file. | Compact symbols mark changes up the tree. Type icons and filled folders distinguish Markdown and Mermaid. Open a diagram without leaving a draft. | MD-GIT-TREE-NAVIGATION |
| Switch from a PR comment to editing. | Check Out & Edit confirms a clean same-repository switch and opens the verified passage. The PR sheet offers checkout when a switch or download is needed. | MD-REVIEW-PULL |
| Find a branch or return to an open review. | Filter long branch lists by keyboard and resume the last open PR after expanding Pull Requests. Clear Menu removes the saved number. | MD-GIT-TREE-NAVIGATION |
| Opening Chat can shrink Files. | Preserve Files and the inspector’s previous width. Float Chat when docking it would take too much room. | MD-INTERACTION-CONTINUITY |
| Evaluate native math. | A one-font sandbox prototype drew the valid examples, preserved separate source selection and fell back on damaged resources. No app dependency added. | MD-READ |
| Improve connector routing. | The deployment diagram now has zero crossing pairs, down from four. The [benchmark](mermaid-baseline.md) retains the remaining dense and review crossings. | MD-DIAGRAMS |
| Show the end-to-end author workflow. | Updated screen captures and the two-minute film show checkout, edits, review, one push and a new PR. See the [native interaction review](native-review.md) and [verification record](verification.md). | MD-DISTRIBUTION |
| Tables, links and code are hard to edit. | Live tables align and support Tab from the first header, even in a new blank table. ⌘K edits inline link titles and destinations. Read, Live, Source and comparison share TypeScript and TSX colors. | MD-WRITE, MD-READ, MD-GIT-MIXED-RENDERING |
| Address comments across several documents. | Open the matching passage, apply a suggestion or write changes, review the saved diffs together and push the checked files in one commit. Working changes refresh across tabs even after a failed push. Reply, resolve and reopen GitHub discussions. | MD-REVIEW-PULL |
| Publish new and modified files together. | Review → Create Pull Request… creates a branch from the verified current tip, commits only checked Markdown files, pushes and opens a PR. The single-file proposal and already-pushed branch remain available. | MD-WRITE, MD-REVIEW-PULL |
| Create and revise Markdown directly. | Edit a local document in place. Live keeps underlined headings styled while typing and Tab skips generated closers. Start a project draft in Files and navigate unsaved headings in either writing mode. | MD-WRITE |
| Remember a passage without sending feedback. | Highlight Privately opens Notes at the saved entry. Convert it to a review request only when needed. | MD-REVIEW-PRIVATE |
| Switch files without losing edits. | Use native project tabs and separate windows. Selecting a sibling while editing an unsaved draft keeps the draft open. | MD-OPEN, MD-BROWSE-DOCS, MD-WRITE |
| Use existing Finder favorites. | Open the system sidebar directly from the welcome screen or via ⌘O. Project stars stay separate. | MD-OPEN, MD-FILE-SHORTCUTS |
| Launch forces a file choice. | Start in the last accessible folder or show Locations. Open a file, folder or PR directly. | MD-OPEN, MD-PROJECT-README |
| The Documents block duplicates navigation and Git crowds out files. | One scrolling outline, a folder menu and a compact filter. Keep file selection separate from comparison checkmarks. | MD-GIT-TREE-NAVIGATION, MD-FILE-SHORTCUTS |
| Expanding Git sections can leave blank groups and repeated errors. | Load on demand, omit empty groups, provide inline status and explicit retry. | MD-GIT-TREE-NAVIGATION |
| The left pane mixes notes with navigation. | Keep Notes, Outline, Summary and Chat on the right. | MD-WINDOW-DESIGN, MD-INTERACTION-CONTINUITY |
| A PR should compare its branches even with local edits. | Pin both PR revisions and allow changing either side independently. | MD-GIT-BRANCH-REVIEW, MD-REVIEW-PULL |
| Raw Markdown is hard to scan. | Preserve source text while styling emphasis, strike and underline. | MD-GIT-MIXED-RENDERING |

## Before closing a task

1. Turn accepted feedback into a testable outcome in [acceptance.yaml](acceptance.yaml). Keep one entry for the work, even if it spans several views.
2. Update the reader guide in `docs/reader-guide.md` when the steps change. Record what passed and what is still unverified in [verification.md](verification.md).
3. Move completed work out of the active list. Keep any outstanding checks or follow-up ideas visible here.
