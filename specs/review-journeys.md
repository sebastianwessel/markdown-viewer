# From understanding to a decision

See [Comments that lead to decisions](workspace-journeys.md) for the proposed unified workflow across private capture, team discussion and publication.

A person can read a document while reviewing a proposal, and compare versions while writing. Read, Edit and Compare describe what is on screen. They do not decide who should change the document.

## One review, several decisions

Start with the saved document. Keep the original and its Overview in adjacent tabs. The report holds the selected finding, the supporting text and the next decision. The inspector holds the conversation. Hiding it leaves the report usable.

| What I want to do | What changes | How I continue |
| --- | --- | --- |
| Understand a finding | Show its evidence. Facts add context without creating work. | Inspect the source and use Back. |
| Put it aside | Skip for now moves to another open decision. | Skipped items stay open. Reopen returns a handled item to the list. |
| Ask the team | Comment prepares a local draft with the relevant passage. Cancel leaves the finding untouched. | Follow **Comment saved locally** or select the item under **Handled**. Edit the same note or reopen the finding while keeping the note. Choose what to share separately in Comments or Pull Requests. |
| Fix the wording | Prepare changes keeps the proposed wording and question together. Adjust or decline when needed. | Open draft approves one verified change. Review related changes together when there are several. |
| Continue editing | Apply a separate change to the matching draft only while its exact text and edit history still agree. | Back returns to the next open item. Manual edits and overlapping changes require another inspection. |
| Verify the result | Saving changes the source version. Previous actions expire. | Recheck the saved document explicitly. Old messages remain readable without becoming evidence for the new answer. |

Work, Comments and Pull Requests share window navigation. Switching among them never confirms a draft, resolves a discussion or starts a model request. Finishing an analysis while another destination is active must leave the person there.

## Where the old flow breaks

The paper preview was fixed above the conversation. A follow-up could appear to be backed by the wrong sources. The correction path assumed saved working files, which excluded a committed comparison. A reviewer's comment and an author's proposed edit need different destinations. Checking a finding recorded a local status and left the next decision to the reader.

## Interaction contract

| What I am doing | Evidence the app has | Useful next step |
| --- | --- | --- |
| Understand a single file | Marked text, no folder grant | Explain just that selection. Offer its context and a route to the passage. |
| Check a rule in a folder | Mark and checked passages | Put the pages with the answer. Follow a mark, ask a follow-up or inspect the original. |
| Maintain several pages | Local source, permitted edits or an existing draft | Apply exact reviewed wording to an unsaved draft. For related changes use the existing multi-file approval and independent Undo. |
| Review someone else's work | Pinned change or PR without verified author access | Prepare a local review comment with proposed wording when grounded. Keep sending separate. |
| Answer feedback on my PR | Matching account, PR head, branch and working file | Reuse the team's decision. Inspect affected files, refine the draft, save and review the update. |
| Check again | A saved change, a changed dependency or a new revision | Reconcile local facts and indicate stale results. Ask before running another model turn. |

Keep read-only work available without accounts. Never infer ownership from a filename, a writable directory or a matching commit alone. Uncertainty about a PR must not turn a review suggestion into an edit. A historical passage can be discussed without applying it to today's file. Changes of scope invalidate pending actions.

Use the existing tab as the place to resume. Keep the answer, paper position and unsent question there. Visiting a source should not discard that work. A checkmark means the reader has considered a finding. It cannot resolve a GitHub conversation, claim a task is complete or prove that a defect was fixed.

## What travels with the work

Keep three kinds of state separate.

- **Purpose.** Start with the file, folder or review the person actually opened. A visit from a review carries review intent, even through another reference. It does not carry the ability to edit the author’s branch. A different history entry or an unrelated project starts fresh. A saved file by itself cannot tell us whether two people have agreed on its meaning.
- **Evidence.** Bind the selection, exact text, checked sources, provider permissions and comparison sides to their revisions. Keep the original question alongside its answer. Moving between marks changes only the local viewport. Opening another source does not add that file to a prompt. Reuse an existing review tab only for the same revisions and review.
- **Decision.** A proposal describes the original text and replacement. A comment describes the discussion and target line. Neither is a publication. Keep chosen edits, in-progress comments, local judgments and unsubmitted replies separate. Changing a file invalidates actions that depend on the old bytes. A new review can carry forward judgments only for unchanged evidence.

### A handoff between people

1. A writer reads a runbook and selects an ambiguous instruction. The answer cites both the action and a definition. The writer inspects the two pages, moves between the related marks and returns to the proposal.
2. With no trustworthy definition, keep the question open. With an exact supported change, the writer can accept the visible wording in a draft. After refinement, save each intended file, inspect the combined changes and choose which ones to publish. A new branch uses the existing create-pull-request flow.
3. Another person opens the pull request. They see the proposed wording and its supporting material. They can ask a question or prepare a comment containing the full suggested line, then decide which feedback to submit. A historical value in a removed line is never enough to complete an instruction.
4. The author reads the thread, clarifies or disagrees before proposing an edit, and checks affected pages together. A fresh reply, account change or moved head can invalidate an earlier choice. Reuse the verified team-decision review for multi-file edits. Review the saved changes before updating the PR.
5. The reviewer returns to the changes since their checkpoint, checks remaining evidence and deliberately resolves the discussion when satisfied. A local checkmark alone leaves the team’s discussion open.

### Action boundaries

| Input | Check on activation | Recovery |
| --- | --- | --- |
| Source or page | Same document, revision and UTF-16 range | Reopen the current source if a reference is stale. Never search for the first similar phrase. |
| Current wording in a comparison | Map one exact quotation back to Current. Preserve line prefixes, Markdown, surrounding prose and line endings. | Leave multi-line, uncertain or previous-side proposals available for inspection. |
| Unit from a linked file | The folder still admits the evidence. Both snapshots match and there is a single applicable definition. | Ask for clarification when the evidence conflicts. The check confirms wording and unit, not the number’s business meaning. |
| Proposed edit to an author’s checked-out PR | Recheck the live account, open PR, repository, branch, head, saved bytes and other drafts. | If verification fails, keep the draft unopened and use the review path. |
| Saved correction | Compare the saved bytes to the approved replacement and unchanged definition. | If the writer also changed nearby text, ask them to check the result. A new model interpretation is explicit. |
| Last checked item | Determine whether any open entries remain in the current scope. | Keep reopening and full changes reachable. Never claim completeness when coverage is partial. |

## Refactor and validation sequence

1. **Context and routing.** Derive the available action from the originating work, pinned revision, file state, account and checkout. Check them again on activation. Share the route between Explore and findings. Keep the existing comment composer, undoable editor and publication preview.
2. **Conversation.** Place evidence with the answer it supports. Remove the competing header. Keep local inspection in Sources. Exercise scrolling, cancellation, stale citations and narrow widths.
3. **Papers.** Use source identity and revision to group passages. Move between exact offsets, expand the document locally and return to the same comparison. Exercise repeated quotes, multiple files, wide pointer targets and keyboard access.
4. **Review progress.** Advance through open work in display order. Preserve context and let the reader reopen a decision. A complete review of a partial scope remains partial.
5. **Integration.** Test the routes with Atlas and unrelated fixtures. Check draft contents, Undo, saved bytes, PR comment preparation, revision changes and return navigation. Record observed coverage separately from this target in [verification](verification.md).

The route is a recommendation. A maintainer can ask for advice. A reviewer can deliberately start separate editing work. Avoid a new role selector, a second inbox or a requirement to declare a goal before reading.


## Implementation boundaries

`ReviewDestination` chooses between reading or maintaining local text, a verified author edit, a review comment and history. `PassageChange` maps reviewed wording to the exact source. `KnowledgeFix` adds a separately verified definition when available. `DraftGuidance` follows a change through Undo, Redo and Save. `TranscriptEvidence` places the active source preview in TextKit. `EvidencePapers` groups validated marks and preserves the canvas during inspection. `nextReviewItem` is shared by Assistant and comparison highlights.

This is tab-local guidance. The app does not infer a person’s job title, persist their conversations across accounts or manage a team queue. Only a supported, verified correction receives the linked-definition check. Other wording suggestions are for human judgment. Historical or ambiguous evidence can still inform a question. Additional GitHub writes and model turns stay behind their own explicit actions.
