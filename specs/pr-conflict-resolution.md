# Resolve a pull request by deciding what readers should do

**Design and delivery · 26 December 2026.** The illustrations below are design studies of a fictional Atlas PR. See the [reader contract](reader.md#resolve-competing-edits), [tested behavior](verification.md#resolve-competing-edits) and [original experiments](verification.md#pr-conflict-design-study).

The direct app now checks an open PR against its target in the existing report. It supports private choices for unambiguous text conflicts, source papers, an optional explanation, an editable discussion draft, inspection against both parents, a separate guarded branch update and recovery. A broken link after a clean combination can lead to a proposed correction in a discussion. Direct conflict publication requires a verified overlap. The app keeps structural conflicts with a maintainer and preserves the local checkout. A moved revision requires a new review. The richer policy propagation, automatic follow-up from a team answer and cross-revision carryover described below remain design goals. The exercise calculation applies only to a supported explicit rule and a complete table.

## One report for the whole request

When someone opens a pull request, answer “What would readers be told if we accepted this, and what needs my decision?” Keep the answer in **Pull Requests → PR overview**. Use the same rows, decision view, source papers and Back behavior as [Review documents](reader.md#folder-review). The report belongs to this PR and stays independent of the folder currently on disk.

| What happened | What a person sees | Useful action |
| --- | --- | --- |
| Both versions changed the same instruction and Git cannot combine them | **Needs a decision** · “Should exactly 2% count toward rollback?” | Inspect the proposal, choose the rule or ask the team. |
| Git can combine the files, but a new link would break | **Would break after merging** · “The onboarding guide sends readers to a page that moved.” | Review the corrected destination and the page it opens. |
| A source might refer to a different audience, date or environment | **Check the context** · “Do these limits apply to the same customers?” | Identify an exception, compare the sources or ask. No automatic replacement. |
| The merge is waiting for checks, review or repository policy | **Waiting for review**, **Checks running** or the specific reported condition | Show the responsible check or review. No document editing prompt. |
| Status or source material is missing | **Still checking** or **Couldn’t check these pages** | Keep the rest of the report usable and explain how to refresh or recover. |

A clean review ends with **No new issues found in the checked pages**. Continue reviewing without an extra task. A request can have several conditions at once. Count decisions, show what is preventing the update, and keep discussions, affected pages and the full diff accessible. A confirmed conflict stays visible even if a filter hides its row. Never present an existing issue as damage caused by this PR. Keep **Check Together** for the separate question of what could happen if another pending request lands.

![Proposed Atlas review with one blocking decision, a separate conversation and access to all changes.](assets/pr-decisions/overview.webp)

## Walk one decision through the app

The [Atlas runbook](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Examples/Atlas/operations/rollback.md) and [accepted decision](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Examples/Atlas/decisions/002-alarm.md) currently require five consecutive complete minutes **above** 2% in eu-west. Imagine two independent edits to the same passage. The team adds “Each minute must include at least one eligible search.” The PR changes “above” to “at or above”. Both versions also contain useful edits elsewhere.

1. **Open the PR.** Show the existing report immediately. As the authorized check finishes, put the decision in the first actionable row. The row opens the question directly. A person already looking at the affected paragraph gets the same destination from its margin. Returning restores the passage or selected report row.
2. **Understand the consequence.** At 09:01 the drill has 12 failures in 600 searches. Exactly 2% breaks the old streak. With the proposed rule it counts. The first action moves from **09:07 to 09:05 UTC** in this exercise. Show the calculation alongside the supporting table. The timing is specific to these counts.
3. **Choose the meaning.** Prepare both complete alternatives. Preserve the eligible-search clarification either way. Show which option matches the accepted decision, which changes policy, and what each would discard. Leave contested choices unselected until the user decides. Offer **Write another version** and **Ask the team** alongside the choices.
4. **Review the consequences together.** Keeping the strict rule drops the threshold change but retains the other edits. Choosing the inclusive rule should bring the equation, boundary sentence, streak values, drill action, [rollout](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Examples/Atlas/operations/rollout.md) and [diagram](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Examples/Atlas/diagrams/recovery.mmd) into review. Identify the need for a superseding policy decision. Preserve historical incident reports and the record of what was previously approved. If the intended release is unclear, ask before updating related pages. Permission to push does not authorize a policy change. If the team needs a policy owner’s decision, link their answer before presenting the change as approved.
5. **See the final wording.** Show the combined pages and what would be gained or lost relative to both versions. Distinguish changes already on the team branch from the actual PR changes. Unrelated work and partial checks stay visible. A decision can be revised until the update is sent.

![Proposed detail after the user chose the existing rule. It shows the two alternatives, their consequences, the exact wording and evidence.](assets/pr-decisions/decision.webp)

### When no policy decision is needed

If one editor clarifies who starts a timer and the other clarifies when it starts, offer the complete combined sentence first. Let the user **Keep both changes** after inspecting it. If the actor, timing or exception is disputed, ask specifically about that difference. Never concatenate alternatives blindly.

If one person removed a page and another updated it, ask **“Should readers still use this procedure?”** Show the reason for retirement when documented, the new instructions, any replacement page and the links that still point here. Offer a proposal to move the useful changes to the replacement, keep the page retired and repair references, or restore it. A technical limitation changes the delivery path, not the value of capturing that decision.

If the team already made the requested improvement, explain what is already covered. If no PR-specific change remains, offer **Draft a note to the author**. Never silently close a request, publish a redundant change or mark the discussion resolved.

## Keep the person in control

- **Author or authorized maintainer.** A choice updates a private preview. **Review result** checks all decisions together. **Update PR #42** is the explicit external action. Show the destination, whether approvals may need refreshing, and any enabled auto-merge or merge queue before sending. Updating brings the current target branch into the PR branch. The app does not itself merge the PR into the target.
- **Reviewer.** The same detail leads to **Review suggestion** or **Draft a question**. Prefill the consequence, proposed wording and source links. Use a valid suggestion on a commentable PR line when possible. Otherwise prepare a single discussion with the related passages and file changes. Show a send preview. Never imply that accepting a suggestion by itself clears a Git conflict.
- **Waiting for an answer.** Prefer an existing relevant thread. Draft “Should exactly 2% count for release 2.4? In this drill that moves the switch from 09:07 to 09:05 UTC. The accepted rule currently says above 2%.” Keep the question private as **Unsent** until the user sends it. Show **Waiting for an answer** only after confirmed delivery. Allow work on the next decision. When a reply arrives, show who answered and prepare a revised proposal. Recheck its scope before reuse. A reply is evidence, never automatic approval.
- **Returning author.** Resume from the PR report, the linked comment or the original passage. They reference one local decision. Preserve drafts and scroll position across tabs and relaunch under the existing private storage rules. If the author uses a different Mac, only shared GitHub messages and published revisions follow them.

![Proposed final review, separating the threshold that would be dropped from the incident wording that remains.](assets/pr-decisions/review.webp)

### Navigation and feedback

Keep **Work**, **Comments** and **Pull Requests** stable. A folder report may link to an affected PR, but it does not duplicate its queue. Use a single click target for a decision row and plain headings above independent actions. On wide windows place choices beside sources. Stack them when the wording needs room. Keep the question, consequence and selected result together. Enlarge the papers in the same tab, with Back to the exact choice. Open the exact cited revision in a sibling tab. Never substitute a local namesake. For several decisions show **2 of 3 prepared** and **Next decision** until the combined result can be reviewed. The inspector remains optional.

Use the app language for questions and explanations and preserve source quotations. Support navigation by keyboard, VoiceOver labels that include consequences, visible focus, and status text alongside color. Return can open a decision. A selection, Return or Escape alone never publishes. Show progress on the action that is running, allow cancellation while checking, and offer retry only where it can work.

```mermaid
flowchart TD
    Open[Open PR or return from a comment] --> Check[Check current PR and target]
    Check -->|Versions overlap| Decide[Review one decision with evidence]
    Check -->|Git can combine them| Inspect[Check the combined documents]
    Check -->|Incomplete| Recover[Show the missing input and a safe next step]
    Recover -->|Refresh| Check
    Decide -->|Ask the team| Draft[Prepare one linked discussion]
    Draft -->|Confirm and verify delivery| Wait[Waiting for an answer]
    Wait -->|New evidence| Decide
    Decide -->|Choose or refine| Inspect
    Inspect -->|Affected decision changed| Decide
    Inspect -->|No new issues or update needed| Done[Continue review]
    Inspect -->|Reviewer chooses to suggest| Draft
    Inspect -->|Authorized changes prepared| Preview[Review result and remaining changes]
    Preview -->|Revise| Decide
    Preview -->|Confirm update| Send[Update PR branch and verify delivery]
    Send -->|Either version changed| Check
    Send -->|Confirmed| Status[Show GitHub checks and outstanding discussion]
```

## Implementation boundaries

### Check the exact versions

1. **Identify the review.** Extend [GitHubReviewClient](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/GitHubReviewClient.swift) with a separate readiness snapshot. Pin host, repository IDs, PR, source and target refs and commits, account, permissions and check time. Inspect the authorized PR detail on open, refresh and return. A list entry or a matching checkout establishes neither ownership nor permission. [GitHub can still be calculating mergeability](https://docs.github.com/en/rest/pulls/pulls#get-a-pull-request). Distinguish that from an unavailable response. A new target commit alone does not establish a conflict.
2. **Simulate one PR.** Extract the isolated object handling from [ParallelGit](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/ParallelGit.swift). Its current comparison needs two independent changes and reduces conflicts to names. Keep that behavior for Check Together. For a PR, record common ancestor O, head P and current target T. Simulate T entering P in a disposable bare repository. Preserve [Git’s result tree, status, stages, modes and typed path groups](https://git-scm.com/docs/git-merge-tree). No edits in the user checkout, repository hooks, drivers or implicit fetches. Keep the existing safety exclusions. Multiple possible ancestors, incomplete history and discrepant server results need inspection.
3. **Account for every conflict.** Git can report a conflict without markers, and paths and logical conflicts are many-to-many. Assign each affected region an identity against exact source bytes. Limit the first write path to unambiguous regular Markdown content conflicts where all regions and untouched bytes can be independently verified. Preserve Git’s automatic combination outside those regions. Reject ambiguous markers, unsupported file modes, structural conflicts and uninspected paths for publication. Keep the rest of the decisions available for a handoff. Never pass a conflicted tree to the model as the combined document.
4. **Group without losing work.** A business decision may cover several edits, and a single file may carry multiple decisions. Require corroborating context before linking a release, parameter, audience and condition. Let people separate exceptions or combine related decisions. Every required region has exactly one accepted resolution in the candidate. A split, overlapping edit or stale dependency invalidates only the affected choices. Defer is allowed. Hiding a finding cannot satisfy a required conflict.
5. **Check the result.** Build a private candidate R after the edits. Compare O, P, T and R with [KnowledgeIntegrity](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/KnowledgeIntegrity.swift) and the existing evidence checks over the same authorized scope. Compare the candidate before and after each choice where possible. Distinguish pre-existing issues, issues from either side, interactions and new consequences of the chosen wording. An omitted or unreadable source means unknown. Keep ordinary editorial concerns separate from unfinished Git resolutions. A known contradiction in the chosen fix needs a correction or an explicit explanation of the exception. Incomplete semantic coverage needs a visible scope statement. Never certify the whole knowledge base.
6. **Keep AI optional.** Without a provider, show complete changed passages, the common original, directly supported choices and exact local checks. With permission, use the existing Assistant to explain impact and prepare concise alternatives, complete with citations. Preserve provider and sharing boundaries for other files, comments, drafts and private notes. Never infer approval from a label or a model response. Validate references, allowed regions and proposed replacements locally. Show a neutral question if the policy or scope is unclear.

### Deliver without overwriting work

Reuse [PullReviewReport](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/PullReviewReport.swift) for navigation, the decision layout in [FolderReviewDetail](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/FolderReviewDetail.swift) and [EvidencePages](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/EvidencePages.swift) for pinned revisions. Provide a common decision view with different sources and permitted actions. A PR preview must never fall through to a folder repair, a local draft save or the ordinary **Update PR** handler. Ordinary feedback edits remain available separately and trigger a recheck.

[GitHub’s resolution updates the PR branch with the entire target branch](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/resolving-a-merge-conflict-on-github). The existing [update verifier](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/PullUpdateGit.swift) intentionally requires a single parent per commit. Preserve that contract.

- When T is already included in P, use a normal reviewed edit for any remaining correction. When P is already included in T, show the latest status and offer a fresh review. For a divergent PR with a real conflict, require an open writable same-repository request and a compatible branch policy. Review the complete resulting tree against P and T, including automatic changes, removals and any companion edits. Separate the full update from the remaining PR diff. Only on confirmation create a resolution commit with exact parents P then T, the approved tree, author and summary in isolation. Verify that every byte outside the reviewed edits matches the expected combination. Withhold publishing when the destination, effective policy or auto-merge state cannot be verified. No force pushes, history rewriting, target writes, silent checkout changes or implicit merges. Keep unrelated worktree, index, open drafts and any in-progress Git operation untouched.
- Recheck account, destination, policy, evidence, target and source immediately before sending. Reuse the expected remote tip protection of [PullUpdatePush](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/PullUpdatePush.swift) and the delivery checks in [PullUpdate](https://github.com/sebastianwessel/markdown-viewer/blob/239e80bd5a27f111d1ffdb76f42205e34aed7977/Sources/ReaderApp/PullUpdate.swift). Verify both tips after sending. The source guard cannot freeze the target. An advanced target after delivery means **PR updated · Check newer changes**. A changed source before delivery means **Review new changes**. Rebuild the preview and preserve only choices whose evidence and proposed changes still match.
- A lost acknowledgement means **Checking whether the update arrived**. Verify the exact submitted commit and current PR state before allowing another attempt. Before transmission keep a private receipt and the exact approved objects for recovery. On restart, revalidate them and both tips. If the objects are unavailable, check status only and require a new preview and approval for any new update. Never recreate the commit or resend blindly. Remove temporary objects on confirmation or explicit discard. Offer a separate guarded local sync when the checkout can safely advance. Do not equate delivery with approval, resolution of a discussion or mergeability.
- For a fork, restricted branch, required signing, unsupported files or local merge in progress, offer the reviewed wording and a specific handoff to the author or maintainer. Explain what remains. GitHub’s web editor supports only some cases. Respect [branch protection](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches), [auto-merge](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/automatically-merging-a-pull-request) and the [merge queue](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/merging-a-pull-request-with-a-merge-queue). If auto-merge is active, explain that GitHub could merge after the remaining requirements pass.

## Delivery order and acceptance

| Deliverable | What must be demonstrated |
| --- | --- |
| PR report and inspection | Distinguish a real overlapping edit, an unknown result, a clean but outdated PR, failed checks and a clean combination with a broken link. Local inspection must leave Git and the editor unchanged. |
| Private resolution and collaboration | Prepare a common sentence when the edits are compatible. With conflicting policy choices, require a decision. Show an author and a reviewer different actions for identical evidence. Return from a source, a reply, another tab and a restart without losing an unfinished choice. |
| Combined result and safe publication | Resolve separate decisions in one file and one decision across files. Prove exact preservation of unrelated edits on both sides, a verified two-parent update in a disposable remote, no writes to the target, safe rejection of a stale head and recovery after lost acknowledgement. |
| Wider coverage | Test renamed sections, conflicting moves, deletion, links, lists, tables, front matter, diagrams, mixed languages, different policy periods and old incidents. Expand direct resolution only for cases whose complete result can be checked. |

Evaluate with people unfamiliar with Git. Ask them to explain what changed, who can decide, what will be sent and which edits survive. Observe wrong decisions, unnecessary navigation, manual transcription, lost work and cases that require a Git client. Compare with today’s review flow. Use the evidence to set priorities.
