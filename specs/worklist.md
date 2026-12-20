# Reader development

Capture new feedback here while work is in progress. Use [GitHub Issues](https://github.com/sebastianwessel/markdown-viewer/issues) for the discussion and link the issue here when one exists. Keep private documents, branch names and logs out of public reports.

## Inbox

Add a short entry with what you were trying to do, what got in the way and what a better outcome would look like. Check for an existing item before adding another. An idea in the inbox is a proposal, not a release commitment.

- [ ] **Find a branch in a busy repository.** Try a checkout with hundreds of remote branches. Decide whether native type-to-select is enough or an inline search would help.
- [ ] **Return to a review.** Evaluate offering the last PR as an explicit resume action. Keep startup offline and confirm the current revisions when reopening it.
- [ ] **Compare assistant answers.** Ask the same question about a changed timeout and rollback procedure in On This Mac and Codex. Check the facts and references against the document. Use a public example.

## Checks still open

- [ ] **Resize the inspector by hand.** In a narrow and a wide window, drag the right divider, open Chat, resize it and return to Notes. Verify that Notes returns to its previous width. Automated checks cover pane sizes and divider hit testing.
- [ ] **Check the first folder permission prompt on a clean Mac.** Choose Documents from Locations, cancel once, then grant access. Verify that canceling preserves the starting window and that a successful choice opens only the selected directory.

## Recent changes

| Feedback | Outcome | Checks |
| --- | --- | --- |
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
