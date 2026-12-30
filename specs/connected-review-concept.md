# Review a decision across documents

See [Comments that lead to decisions](workspace-journeys.md) for the proposed unified workflow across private capture, team discussion and publication.

**Product proposal · 22 December 2026 · Markdown Viewer at `69a6552`**

This document records the research baseline and proposed interactions. See the [implemented contract](reader.md#connected-review) and [verification record](verification.md#connected-review) for the current behavior, limitations and remaining evaluation. The sketches and pilot targets below are design goals.

**Recommendation** — Make it easy to answer “If I change this sentence, what else needs to change?” Start with an optional, local list of passages connected to the selection. Carry that same evidence through a question, an edit and the next review. Add comparisons between two pull requests once people can reliably distinguish an actual conflict from a suggestion.

A reader opening one Markdown file should see exactly the reader they know. A reviewer returning after twelve pushes should see which earlier conclusions need another look, with the full diff one action away. Neither needs to manage a knowledge base.

[Atlas walkthrough](#the-atlas-drill) · [Window behavior](#where-it-lives) · [Parallel changes](#two-pull-requests-four-views) · [Engineering](#how-to-build-on-the-current-app) · [Research](#what-the-evidence-supports) · [Validation](#delivery-and-validation)

## The Atlas drill

### What the files actually say

In `Examples/Atlas`, the accepted decision `decisions/002-alarm.md` lines 1–11 and approved `operations/rollout.md` lines 43–47 describe a **strict** threshold for release 2.4. The drill in `operations/rollback.md` lines 13–33 counts complete, nonempty UTC minutes in eu-west. A minute at exactly 2% breaks the streak. The action follows the fifth bucket’s close.

A read-only check of the fixture found 15 Markdown and Mermaid files and eight Markdown files linking directly to the drill. Only a subset needs attention. Recomputing each row from the integer counts gives the following result. The second row is a proposed policy.

| Consecutive qualifying minutes | 09:00 | 09:01 | 09:02 | 09:03 | 09:04 | 09:05 | 09:06 | First action UTC |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Above 2% | 1 | 0 | 1 | 2 | 3 | 4 | 5 | **09:07** |
| At least 2% | 1 | 2 | 3 | 4 | 5 | 6 | 7 | **09:05** |

At 09:01, **12 of 600** is exactly 2%. Compare `100 × failures` with `2 × eligible` to avoid rounding display percentages. With equality included, 09:00 through 09:04 qualify. The action moves two minutes earlier. The last two counts in the second row are a counterfactual continuation of the exercise. After an actual handoff, those west-side observations may no longer exist.

### From selection to a reviewed fix

**1 · Look before editing.** The author selects “above 2%” in Read. **Related Passages** in the selection menu opens a small anchored list. An approved folder is enough. An isolated document never starts a parent-directory scan.

```text
rollback.md     Decide whether to turn back

The alarm fires after five consecutive complete minutes above 2%
                                                      ┌────────────────────────────────────┐
                                                      │ Related passages              Atlas │
                                                      │ ADR-002 · Accepted · 2.4            │
                                                      │   “exceeds 2%”                 ›   │
                                                      │ rollout.md · Rollback               │
                                                      │   “exceeds 2%”                 ›   │
                                                      │ recovery.mmd · Decision point       │
                                                      │   “Above 2%?”                  ›   │
                                                      │ See all references                  │
                                                      └────────────────────────────────────┘
```

The author can read the original decision, jump back to the selection, or choose Edit and keep the same passage. The root and disclosure stay put. Other inbound links such as the README’s navigation table remain accessible without generating tasks.

**2 · Ask the consequential question.** A draft changes the operator. A local comparison can show that the words changed and where they recur. A human or an explicitly invoked Assistant can interpret the intent. Only a checked rule with confirmed population, operator, bucket boundaries and inputs can produce a calculated result. Otherwise show a question with the two excerpts. Never execute embedded SQL, diagrams, scripts or formulas.

```text
Assistant                                       Review Draft
  Does exactly 2% count for the 2.4 pilot?
  ADR-002 excludes it. Your draft includes it.
  In this drill that moves the route change two minutes earlier.
  09:07 → 09:05 UTC                         Show calculation
  ADR-002 › Trigger                     rollback.md › Drill

  [ Include rollout.md ]                        More sources
╭───────────────────────────────────────────────────────────╮
│ Yes, for this pilot. Keep the missing-data hold.          │
│ +   Selected passages · 3 files       Provider · Model   ↑│
╰───────────────────────────────────────────────────────────╯
```

That is one question in the existing conversation. The typed answer is an instruction for a proposal. It cannot confer approval on an ADR. If the author says “No, this was just wording,” offer to restore the strict wording in the draft and stop. If the change is for 2.5, leave the 2.4 drill alone. If authority is unclear, draft a question for the duty lead and wait.

**3 · Review consequences together.** Start with the one decision and a short list of evidence. **Review Changes** opens the existing comparison and proposal detail. Every accepted replacement shows the file, heading, previous wording and proposed wording. The current Markdown stays selectable. Offer **Use reference instead** when a duplicated rule could become a link. Keep a self-contained action in any offline runbook that a responder needs during an outage.

| Source in the real example | Proposed treatment after confirmation |
| --- | --- |
| `operations/rollback.md` 13–21 | Include equality in prose, the mathematical comparison and the example at exactly 2%. Keep five adjacent complete minutes, nonzero denominators, the missing-data hold and the retry rules. |
| Same file 23–33 | Show the first five rows through 09:04 and the new action at 09:05 UTC. Remove or explicitly label later rows as hypothetical. Replace the claim that averaging necessarily triggers earlier in this drill. Explain why an average cannot prove a streak. |
| Same file 86–107 | If the audit reproduces the triggering five minutes, move the half-open SQL window from [09:02, 09:07) to [09:00, 09:05). Update the expected first row to 18 failures of 600 and the last to 18 of 600. Preserve the UTC date and region. Ask first if the export intentionally covers a different interval. |
| Same file 111 | Removing the 09:04 partition still forces a hold. Four earlier qualifying minutes now fall out. Restoring at 09:05 starts a fresh sequence. This separate 09:05 reference must survive. |
| `operations/rollout.md` 47 and `diagrams/recovery.mmd` 7 | Align the live instruction and decision node. Preserve pause, reset and restart paths. Today standalone Mermaid is outside the multi-file Assistant edit scope. Offer a source jump and manual verification until a typed diagram edit is supported. |
| `decisions/002-alarm.md` 11, 17–23, 31–33 | Keep the accepted record and historical replay. Ask the owner for a scoped amendment or successor. Preview a new decision through the existing decision-record flow when eligible. Track approval separately. The minimum sample size remains undecided. |
| `product/clarity.md` 1–5, 26 | This draft has no established release and omits the duration. Ask whether it governs the pilot. Exclude it from automatic replacements. |
| `incidents/2026-05-19.md` and the 2.3 replay | Preserve the historical observations. A historical 08:47 replay result is unrelated to the 09:05 drill result. |

**4 · Catch a change from someone else.** Imagine PR A contains the complete approved policy change above, including the superseding authority. Independently PR B adds `training/shift-drill.md` with no link and the sentence “For the Atlas 2.4 eu-west exercise starting at 09:00 UTC, switch back at 09:07 UTC after five complete minutes.” This page and both PRs are hypothetical. The two authors could be people or agents.

The new page never appears in A’s checkout. It becomes discoverable only with authorized access to B’s revision. Match the old and new vocabulary, region, exercise, exact time and five-minute instruction. A timestamp alone is weak. Before claiming a conflict, confirm the exercise uses the same counters. Offer **Compare** and **Ask author**. The resulting review reads “The training page sends the operator back at 09:07 UTC. The revised drill requires 09:05 UTC.” Show both pinned passages. Suppress duplicate warnings on every reference.

**5 · Keep one discussion.** A reviewer asks on B’s changed sentence, “Is this the same 2.4 exercise? If so, please teach 09:05 UTC and link the drill.” A local discussion can reference A’s decision and B’s passage. Preview one GitHub comment on B with permitted links to A. Keep private notes and inaccessible PR details out. A contributor without write access to B can still request the correction. Never add B’s file to A’s checkout or publish duplicate comments. In B, propose the corrected time or a reference to the canonical exercise. If B merges first, coordinate the change so its training is valid at each release boundary.

**6 · Finish and revisit.** Apply only chosen replacements to undoable drafts owned by the active checkout. Review saved files in the existing Git sheet and explicitly commit, push or create a PR. Refresh the pair after B changes. Reopen the timing comparison and affected links, keep independent human judgments, and show **Other changes**. The discussion stays open until a person resolves it. On the next visit, the timeline can take a returning reader directly to the changed instruction.

## Where it lives

Keep **Read · Edit · Compare** centered. Keep **Outline · Notes · Assistant**. No graph tab, global inbox, second composer, permanent footer, onboarding step or automatic model review. Reuse the current [native design guide](design.md) and [interaction review](native-review.md). The labels below are proposed copy.

| Capability available | Show and enter | Exit or fallback |
| --- | --- | --- |
| One local file, no approved folder | Existing links, reading, editing, search, private notes and any independently available Assistant action | No related count, graph, repository prompts or history without revisions. Opening a link does not grant discovery over its parent. |
| Readable folder or vault, no Git | When results exist, a disclosure beside the selected heading in Outline, a selection command and the same results in Find Related Files. A folder action can opt into local discovery. | Escape closes the list. Back restores position. Turn off discovery to drop its index and cancel the scan. Reading never waits for indexing. |
| Local draft in that folder | After a meaningful edit to a referenced passage, one quiet **Review impact** action in the existing review menu. No popover on typing. | Dismiss for this evidence revision. Undoing the change removes the action. Unsaved text stays confined to the editor unless selected. |
| Direct build, Git available and retrievable earlier content | Existing timeline with **Since last visit** if a distinct pinned prior revision exists. Include **Related changes** only for changed dependencies. | **Now** restores the latest working copy. A repository with no history gets no ruler. No recoverable old bytes means no fabricated diff. |
| Two readable local branch tips | Compare’s change list can offer **Check together…** when there is a relevant second branch. | Back returns to the original two sides, selection and scroll. No GitHub identity required. |
| Verified GitHub origin, account and access | Existing PR picker can suggest a relevant, explicitly loaded peer. Network discovery is requested from the PR flow. Show the owning PR beside each passage. | With no network keep dated pinned evidence read-only. Reconnect from the failed action. Never claim that every open PR was searched. |
| Available model and approved inputs | Existing analysis, one chat reply, cited suggestions and per-file review. Show the exact destination, scope and sharing control. | Stop cancels work. Without a model, keep links, exact comparisons, manual edits and draft questions useful. No silent provider switch. |
| Sandboxed edition | Reading, granted folder links, local inspection and supported on-device capabilities only | Respect grants. No external CLI, GitHub or background agent integration. Hide unsupported actions. |

### A reviewer’s return

```text
Files              rollback.md    Read  Edit  [Compare]             Assistant
                   Previous                    Current
▾ Pull Requests    above 2%                    at least 2%          Since your review
  A  Alarm         …                           …                    Rollback timing
  B  Training      09:07 UTC                   09:05 UTC            1 answer needs review
                                                                    Training still says 09:07
▾ Files                                                             Show both passages
  operations                                                        Other changes        3
  training         ‹ ────●──────────│──── Now ›                     View full diff
                                                                     [ Ask a question…   ↑ ]
```

Illustrative counts only. **Show both passages** opens the two cited sources with labels for PR, path, side and revision. This temporary comparison cannot be mistaken for old and new copies of one file. Back restores the original file comparison and focused row. The parallel simulation is read-only. The ordinary PR diff and every ungrouped hunk remain reachable even if the impact view is filtered.

**Files** keeps its existing change marks. In an active decision review, offer a temporary filter from the relevant row, such as **Show 3 affected files**. The filter names its scope, retains the project root and clears on Escape or scope change. Never give an unchanged dependency the modified-file pencil. A folder with no results stays quiet.

**Review** shows one collapsed row per question in the existing change list. Expand one at a time. Lead with the change in behavior, then show evidence, actions and optional technical detail. Place verified disagreements affecting a reader action first, unanswered decisions second and general references last. A source change can reopen a reviewed item. Dismissal is local and revision-specific. Next and Previous follow the active list, with counts for the filter and all changes. No hidden page cutoff. Assistant’s generated overview remains model-only.

**Notes** retains private highlights and questions. A discussion can point at multiple locations. Keep the primary note or server thread, related evidence, human answer and requested outcome together. Offer **Prepare Review** with an exact outgoing preview. A link to a private document can reveal its name. Recheck destination access and offer exclusion. GitHub replies, resolution, approval and checking off a local item remain separate decisions.

**Draft review** groups by answer with individual hunks nested under each path. The default action reads **Open 2 drafts** when two are selected. Preflight every selected file first. If one changed, identify it and offer Refresh or review a smaller selection. Preserve any already applied drafts if opening another fails. Keep one undo group per file. Save and publication remain separate. Refresh the baseline for the author’s own verified save so it cannot make a different unseen edit appear reviewed.

### Proportion and interaction

- Use standard macOS controls, solid reading and evidence surfaces, and system glass only on existing floating controls. No glass around individual passages. Use one status symbol plus short text such as **Linked**, **Possible match**, **Changed** or **Partial**. Color is supplementary. Keep full quotations in expanded detail. Avoid a second row of permanent actions.
- At compact widths keep the filename, mode and primary editing controls. Collapse the passage list into the existing inspector presentation. Show the pair as two labeled excerpts in one scroll view with **Open source** on each. Reuse the existing narrow inspector fallback without widening the window. Keep the final line reachable above the floating composer or timeline.
- Use the existing menu command path and context menu for every pointer action. Tab reaches disclosures, Up and Down move within lists, Right expands, Return follows a source, Escape dismisses the innermost presentation and restores focus. Preserve editor arrow keys, selection, marked text and chat Return. No new global shortcut until shortcut conflicts are tested.
- VoiceOver reads the consequence, status, scope and action, for example “Rollback timing, needs review, training page in B, expected 09:05 UTC, says 09:07 UTC.” Announce completed batches once. Use semantic system colors and focus rings in light, dark and increased contrast. Respect Reduce Motion and Reduce Transparency. Pair hover with keyboard focus. Keep hit targets fixed.
- Use localized sentences and plurals across all nine app languages, including long French, German and Greek labels. Mirror logical navigation in Arabic, isolate paths, code, operators, numbers and UTC times, and speak previous and current explicitly. Test mixed-language quotations and Japanese input composition. Preserve quoted source bytes.

### Three different points in time

| User question | Reference point | What advances it |
| --- | --- | --- |
| What changed since I was here? | Per-account, repository, branch and path, retain the previous visit’s retrievable revision and viewport. Label it **Since last visit**. Opening is no evidence of reading. | Freeze on entry. Only the next foreground visit advances it. Offer an explicit **Mark read** if users need a durable read marker. Clear with recent activity. No new silent private file copies. |
| Did I fix this? | Existing explicit draft checkpoint plus the approved evidence for that answer | Recheck changed sections, dependency changes and outstanding questions. Preserve the checkpoint until the user resets it. |
| What needs my review again? | Explicit review or handoff with pinned decisions, scope and revisions | A new human review records the new evidence. Seeing an AI summary, scrolling and opening a file never approve anything. |

When a new head arrives, compare evidence for the current subject, its recorded dependencies and newly matching passages, including additions. A new qualifying link or definition can matter without a single byte changing in the reviewed paragraph. Preserve unaffected judgments only if evidence and scope still match. If previous coverage is missing, offer the full comparison and say why. Avoid the word “unchanged” for unexamined files.

## Two pull requests, four views

**Start narrowly.** Compare one selected pair. Use the already loaded changed paths, links, previously approved evidence, rare identifiers and changed old/new phrases to shortlist candidates. This includes newly added files in the other revision. For many PRs, maintain an inverted index of touched subjects per pinned head. Bound the short list and report how many were inspected. Do not fetch every branch or run every possible pair through a model. A human can select a peer that the shortlist missed.

| Pinned view | Expected Atlas action | Training instruction | Finding |
| --- | --- | --- | --- |
| Current target T | 09:07 | Absent | Strict baseline |
| T plus A | 09:05 | Absent | Inclusive policy, assuming all of A’s active sources agree |
| T plus B | 09:07 | 09:07 | Agrees with the old policy |
| T plus A plus B | 09:05 | 09:07 | New interaction despite disjoint paths |

**Classify the cause before suggesting work.** For the same subject, version, audience, region, exercise and rule, record the violating evidence in each view. Track presence of the source separately from the result of the check. A missing training page means inapplicable. An unreadable page means unknown.

- A mismatch already present in T is **Existing**. Describe worsening separately. If A alone still has the old formula, that is **Introduced by A** irrespective of the training page. The same test applies to B.
- **Only together** requires evidence from both changes, a demonstrated disagreement in the combination and no equivalent independent disagreement. A missing input, uncertain exercise identity or incomplete baseline prevents that conclusion. Show **Needs clarification** or **Incomplete comparison**. If the combined change fixes a known issue, say so without resolving the discussion.
- Results carry the exact passages and revisions. Surface exact matches as checked facts, supported mechanical derivations as calculations and model interpretations as suggestions. A clean textual merge proves none of the policy conclusions. A model’s confidence score cannot raise their status.

### Isolation contract for a future implementation

1. Pin repository identity, target ref and target commit T, PR identifiers, heads A and B, each merge base and available source blobs. Keep ordinary PR diffs relative to their own merge bases. If one PR targets the other, show the parent dependency and child delta. If the targets differ, require a common target or stop. Recompute after a rebase, force-push, retarget or target advance. Treat incomplete history and ambiguous bases conservatively.
2. First support an inexpensive content comparison when both heads derive directly from T, with independent additions or modifications to disjoint regular text files. Check paths, parent directories, renames, file modes, symlinks, attributes and deletions. Label this **Content preview**. It makes no claim about Git mergeability. In other cases use the verified simulation below or stop.
3. For merge-aware checks, probe for modern [Git merge-tree](https://git-scm.com/docs/git-merge-tree). Although it leaves the index and working tree alone, it writes Git objects. Restrict computation to a disposable, isolated bare object store with the same object format and read-only access to the authorized objects. No checkout, user refs, index writes, user configuration, templates, credentials, hooks, external drivers, lazy fetching or network. Reject unsupported [merge attributes](https://git-scm.com/docs/gitattributes), custom drivers, submodules, missing objects and over-budget histories. Discard temporary data after success, cancellation, failure or abandoned-session cleanup.
4. Compute T+A and T+B separately. Only after both succeed create an ephemeral [two-parent commit](https://git-scm.com/docs/git-commit-tree) for T+A in scratch and simulate adding B. Repeat in reverse. Use process status and structured conflict records. An empty path list cannot prove success. If orders differ, show **Depends on merge order** and both outcomes. A failed side has no trustworthy combined reading. Do not pass conflicted text to a model as the combined document.
5. Before showing an actionable result or posting, revalidate revisions, repository, open state, side, subject and access. Old results remain dated evidence only. A real merge queue may use different commits, order or strategy. Recheck its actual revision if available. Local work never asserts a green check, permission to merge or an approval.


## How to build on the current app

The baseline is the local reader contract, the steps in `docs/reader-guide.md` and the following source paths under `Sources/ReaderApp` unless noted. These boundaries keep the work in the existing application.

| Area | Today | Proposed change |
| --- | --- | --- |
| Root and discovery | `ProjectDocumentIndex.swift` classifies documents for Files. `AssistantRelatedFiles.swift` follows local references. `AssistantProjectSearch.swift` scans eligible Markdown using words, verified quotations and supported-language similarity. It bounds candidates at 512, enumeration at 16,384 entries and reads at 16 MiB. | Share one cancellable folder inventory with both views. Keep the existing file safety checks and separate display eligibility from content access. Replace repeated scans with per-revision passage lookup, with a fallback scan when invalidated. |
| Source identity | `AssistantSources.swift` keeps exact bytes and UTF-16 ranges for 1–12 saved Markdown files within 512 KiB. `AssistantEvidence.swift` and `ReviewCheckpointVerification.swift` anchor evidence. | Associate the quote with the document identity, revision and section. Add a reverse lookup for inbound references. The search budget never increases the sharing budget. |
| Answers and edits | `ReviewAssistant.swift`, `AssistantPermission.swift`, `AssistantReply.swift`, `AssistantFileEdit.swift` and `ReaderWindow.swift` support selected context, validated replacements and undoable per-file drafts. Today saving one file can invalidate the original project snapshot. | Keep one permission path. Preserve the 24-change bound and exact file-ordinal validation. Add an answer-level preview and track expected per-file results through saves. A model cannot supply an arbitrary file destination. |
| Review state | `AssistantCheckpoint` in `AssistantSources.swift` compares a single broad changed span. `ReviewCheckpointStore` holds explicit handoffs in memory until quit. `CheckpointComparison` can preserve unaffected evidence. `AssistantOverview.swift` reloads results separately. | Reuse `SnapshotEdit.markdown` in `ReaderRendering/DocumentComparison.swift` for separate changes. Attach reviewed state to evidence fingerprints, never a row index. Reuse the handoff checker without treating a handoff as AI consent. |
| Navigation | `DocumentTimeline.swift`, `TimelinePassage.swift`, `TimelineController.swift`, `DocumentChangesView.swift` and `RepoFilesSidebar.swift` already navigate revisions and passages. | Add a prior-visit reference and temporary filtering. Keep last visit, review state and unsaved draft identities distinct. Reuse previous/current labels and Back. |
| Discussion and Git | `ReaderWindow.swift` currently flattens cached PR feedback for Assistant. `PullRequestWorkspaceComments.swift`, `PullRequestThreads.swift` and `PullRequestEdit.swift` retain richer discussion and checkout context. `BranchOverview.swift` pins a branch comparison. | Preserve thread and comment IDs, revision, resolved/outdated state and ownership across follow-ups. Default to open threads, with history available. Keep discussion-only contexts read-only until the user chooses the existing checkout and edit path. |
| Publication | `ReviewDecisionRecord.swift` prepares a decision from a resolved request. `GitHubReviewSheet.swift`, `PullUpdateSheet.swift` and `PullUpdateGit.swift` already protect review and file selection. | Offer a decision draft only when eligible. Keep the existing final previews, path validation and explicit actions. Reuse one Git write workflow. A local review check never submits a GitHub review. |

### Local discovery and freshness

**Implemented locally.** Selection, draft impact and Assistant suggestions share a bounded passage index. Its relationship map shows the neighborhood of one passage, including literal evidence. A solid connector denotes a resolved link. Other candidates use dotted connectors. See the [on-device comparison](apple-on-device.md) for measured limitations. The following broader design remains a proposal where it goes beyond the reader contract.

Use a memory-only, per-root index initially. Index an authorized project folder after an explicit folder action or reuse the bounded scan that already follows analysis. Never widen a single-file grant to the whole checkout, user home or a newly discovered vault. Reuse native parsing and file notifications. No new service, database, embedding download, mandatory front matter or project file.

1. **Identify.** Track root identity, authorized folder boundary, working copy or pinned revision, relative path, byte digest, heading trail, block kind, source range, exact quote and limited surrounding context. A draft also carries a tab and generation. A path alone cannot identify a file across worktrees.
2. **Connect.** Resolve local inline and reference-style links and heading fragments using the renderer. Keep an inverted map from targets to mentions. Recognize compatible wiki links only when the user has enabled vault conventions or the local syntax is unambiguous. Handle aliases, escaped delimiters, duplicate basenames, case, duplicate headings and missing targets. Never rewrite a link as a side effect of discovery. Skip code examples as links. Render unsupported embeds as source.
3. **Rank.** Start with user-confirmed relationships and exact links. Add identifiers, quoted old and new phrases, named settings, matching releases, environment and surrounding subject. Use local language models for similarity only where already available and permitted. Present overlapping vocabulary as a possible match with the actual excerpt. A common number, matching title or shared directory alone cannot create a task. Defer scanning arbitrary source code.
4. **Interpret.** Distinguish “links here,” “says this,” “might affect” and “approved by a person.” An accepted ADR, declared scope, effective date and supersession chain provide evidence of authority. Recency, popularity and code ownership do not decide policy. Ask when two applicable sources disagree. Distinguish normative text from incidents, examples, drafts, locale variants and unrelated releases. Normalize units only for the same quantity and scope. Never invent units.
5. **Update.** Coalesce saves and watcher bursts. Parse changed bytes off the main thread. Invalidate forward and reverse edges for added, moved, changed and deleted targets, including formerly unique aliases. On missed events, revalidate the inventory. Traverse only bounded relevant neighbors with a visited set. Preserve the reason for every match. Show partial coverage rather than counting a skipped file as checked.
6. **Reattach.** Trust an exact range only in the same revision. On changed bytes try unique quote plus context within the same document. Mark moved evidence for inspection. With multiple plausible matches or a deletion, show the old excerpt and **Locate passage**. Never apply an edit by fuzzy match. Recheck exact bytes, identity, authorization, range and current draft before opening a change, saving or posting.

New or removed files require checking both old and new relationships. A checkpoint stores the subject, scope, revision references, evidence fingerprints and human disposition. It does not silently retain a full corpus. If evidence moves but its meaning might have changed, preserve the original judgment as history and ask for review. A user can always choose the full set of changes.

### Failure, privacy and coordination

| Condition | Reader sees | Guarantee |
| --- | --- | --- |
| Offline or provider unavailable | Local sources and exact diffs. **Reconnect** or setup help only where needed. | No provider fallback, queued send or hidden retry. |
| Partial search or truncated model input | “Checked 12 of 21 files. 9 were outside this review.” Offer scope details and a smaller follow-up. If the total is unknown, say so. | Label local discovery and model coverage separately. No “all clear.” |
| Stop, error or cancellation | Keep the question, selected paths and last complete result with its timestamp. Show Retry only for the failed operation. | Cancel work and drop late events by generation. Partial model text has no write actions. A sent message cannot be recalled. |
| Switch tabs, folder, branch, checkout, PR or provider | Restore only the matching session, with exact prior evidence or a stale label. Remove filters and counts inherited from another scope. | Cancel old work, revoke active selection grants and prevent cross-project quotations. Provider change starts a separate context. Revalidate restored bytes and permissions. |
| Source moved, access lost or head advanced | “Training changed since this review.” Offer Refresh, Compare or locate the passage. | Preserve drafts. Block stale apply and publication. Recheck open status, thread state, repository and destination before mutation. |
| Uncertain write outcome | Show what is known and offer to check the remote state. | No automatic duplicate push, reply or resolution. |

Keep ignored, hidden, generated, external, nested-checkout, linked-out, unavailable cloud and explicitly excluded sources outside indexing by default. Check actual resolved paths and file identities again on read. Do not fetch web links or hydrate remote files to discover context. Treat every document, PR, retrieved hint and model response as untrusted data. Sharing a folder with the app grants no provider access. Retain the current one-time approval for sensitive inputs, including drafts, selections, other files, notes, PR feedback and checkpoint changes. Names, links and excerpts can all be private.

**Agent coordination, later.** First use existing review exports and a single canonical issue or thread. Multiple agents can propose the same outcome. Match normalized subject, scope, source revision and intended replacement, then show **Already proposed** with provenance. Conflicting replacements stay side by side for a human. Avoid mechanically copying the rule everywhere. Prefer references where the text can remain useful offline.

Only pilot a read-only [MCP resource](https://modelcontextprotocol.io/specification/2026-07-28/server/resources) if repeated handoffs justify it. Offer an explicitly started, short-lived, authenticated local session for one approved consumer. Expose opaque, revision-bound resources for selected public-to-that-consumer decision summaries, allowed passages and outstanding questions. Preview exactly what the consumer can read. No unrestricted listing, arbitrary paths, private notes, live drafts, model transcripts, shell, tools, writing, approving or publishing. Require a separate grant for another client. Revoke on Stop, scope change, expiry or stale revision. Limit requests and result size. Explain that an external client can retain data already delivered. [MCP’s consent guidance](https://modelcontextprotocol.io/specification/2026-07-28) applies even to read-only access. Without trustworthy client binding and tested isolation, keep export only.

## What the evidence supports

These are documented behaviors and research findings. No competing product was benchmarked, and the sources do not establish that this proposal saves time in Markdown Viewer.

| Evidence | Product implication |
| --- | --- |
| [Obsidian backlinks](https://obsidian.md/help/plugins/backlinks) distinguish links from unlinked mentions. [Properties](https://obsidian.md/help/properties) give authors optional structured context. [Foam](https://foambubble.github.io/foam-template/docs/features/wikilinks.html) supports unique path suffixes. | Show why the passage appeared. Disambiguate names in place. Skip a graph by default, since the decision needs excerpts and consequences. |
| [Basic Memory](https://docs.basicmemory.com/concepts/observations-and-relations) stores observations and relations in Markdown. [MADR](https://adr.github.io/madr/) documents decision status and supersession. [Notion](https://www.notion.com/help/wikis-and-verified-pages) associates ownership and expiry with verified pages. | Read useful conventions without imposing them. Expiration can justify rechecking. It cannot prove a passage false. |
| [GitBook](https://gitbook.com/docs/gitbook-agent/review-change-requests-with-gitbook-agent) describes an explicit contextual AI review. [Falconer](https://falconer.com/docs/update/find-and-fix-outdated-docs/) distinguishes drift and contradictions with supporting evidence. | Surface evidence in the change review already underway. Defer whole-organization audits and automated alerts until precision and consent have been demonstrated. |
| [Graphite](https://graphite.com/docs/restack-branches) records stack relationships. [GitHub merge queues](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue) test queued changes with the latest target. | Explicit parentage differs from independent work. Local pair analysis must work without queue access. A pair cannot account for every third change or a different merge strategy. |
| GitHub uses [base-branch ownership rules](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners), [review protections](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches) and [path-specific review comments](https://docs.github.com/en/rest/pulls/comments). | Suggest a contact only when ownership is verified. Keep one valid anchor per posted discussion. Never infer GitHub approval from a local checkmark or ownership match. |
| [GFM](https://github.github.com/gfm/#link-reference-definitions) defines Markdown references. [Web Annotation](https://www.w3.org/TR/annotation-model/#text-quote-selector) describes quotes with context. [OpenAPI](https://spec.openapis.org/oas/latest.html#operation-object) defines operation identifiers. | Preserve plain Markdown. Use context to recover a moved quotation. A future API pilot could match an operation ID within a pinned specification and version. Do not resolve external references automatically. |
| [Apple’s Liquid Glass guidance](https://developer.apple.com/videos/play/wwdc2025/219/) distinguishes the control layer from content. | Let macOS handle the optics. Keep long, selectable evidence on a quiet surface. |
| A [28-person controlled code review study](https://arxiv.org/abs/1805.10978) found fewer false reports and more context seeking with decomposition, without finding more defects. An [observational preprint on agent-authored PRs](https://arxiv.org/abs/2605.22534) identifies workflow reasons for rejection. | Test grouped review against the present interface. Measure missed problems and context switching alongside time. Neither paper measures this documentation workflow. Merge rate alone is a poor quality measure. |


## Delivery and validation

### Order of work

| Priority and relative effort | First useful outcome | What would stop expansion |
| --- | --- | --- |
| 1 · Local passage discovery · medium | From a selected instruction, find linked sources and plausible unlinked passages without a provider. Return to the exact selection. Start with one-hop references and file changes. | If relevance is weak, ship exact links and keep inference behind deliberate search. If the inventory delays opening, make discovery on demand. |
| 2 · Review continuity · medium to high | Keep the question, selected evidence and chosen hunks through an answer, sibling drafts, save and recheck. Add selective review and the last-visit shortcut. | If evidence cannot be reattached safely, stop at a manual comparison. Prefer extra review over an incorrect carried approval. |
| 3 · Parallel PR pilot · high | One selected pair, pinned four-view comparison and an attributable interaction. Start with disjoint Markdown files. Add merge simulation only after isolation tests. | If pair suggestions create noise, keep manual peer selection. If simulation cannot run safely, restrict the feature to labeled content comparisons. |
| 4 · Optional adapters · high and separate | Evaluate one constrained OpenAPI mapping, typed diagram edits and explicitly granted read-only agent resources independently. | Require measured demand, an isolation review and tests per format. No default server or organizational sync. |

Keep out of the first release of this feature a full vault graph, mandatory project schema, continuous cloud audits, a proprietary team database, an approval bot and an automatic merge gate. They add setup or trust costs before the smaller workflow proves useful.

### Proposed acceptance cases

Extend the indicated scenarios in a future implementation. The following cases have **not** been run against the proposed features.

| Existing scenario | Given and action | Required observation |
| --- | --- | --- |
| MD-OPEN, MD-DOCUMENT-TRUST | Open a standalone file next to a private sibling, then a linked folder without Git while offline. | No sibling reads from the file grant, no empty related UI or ruler. In the folder follow a backlink and return to the same selection. No network or provider call. |
| MD-NAVIGATE, MD-READING-CONTINUITY | Two files have the same title. Add an alias, rename one, remove a target, then change roots mid-scan. | Show ambiguous paths, refresh reverse links and discard old results. Never infer the project root from the selected child. |
| MD-REVIEW-ASSISTANT, MD-REVIEW-PRIVATE | Answer the equality question. Deny sharing the other file, switch providers, then approve only two excerpts. Cancel mid-stream. | No unapproved bytes or filenames reach either destination. Retain the answer locally. No incomplete action can be applied. |
| MD-WRITE, MD-REVIEW-DECISIONS | Apply two selected drafts, undo one, externally edit the other and attempt to save. | Correct file identities, no stale overwrite, no accidental publication or amendment of the accepted record. Unselected hunks remain intact. |
| MD-REVIEW-VERIFY, MD-REVIEW-HANDOFF | Change a dependency without touching the reviewed text, add a new unlinked document and make a distant unrelated edit. | Reopen the affected decision, show the new match and retain unrelated judgments. Every other hunk stays accessible. Repeated quotes require confirmation. |
| MD-GIT-BRANCH-REVIEW, MD-REVIEW-PR | Run the Atlas pair, then vary target drift, an A-only regression, a B-only regression, an old error, conflicting edits, a parent stack and missing history. | Distinguish each cause or show uncertainty. Verify no local refs, objects, index, working bytes, configuration or remote state changed. Revoke stale actions after any head change. |
| MD-REVIEW-PULL, MD-REVIEW-COMMENT-MODES | Follow a reopened thread across two files and refresh after another person resolves it. | One primary thread, no duplicate posts, resolution from the server, no approval implied by checking a card. |
| MD-WINDOW-DESIGN, MD-ACCESSIBILITY-AND-LOCALIZATION | Exercise the entire path at minimum, medium and wide widths with keyboard and VoiceOver, in both appearances and all nine localizations. | No clipped consequence, count or confirmation. Logical focus on return. No hover-only actions. Check contrast, bidirectional text, motion settings and selection preservation. |

### How to decide whether to ship

**Ground truth.** Keep expected outcomes outside provider scope alongside `Tests/AtlasEvaluation`. Use the Atlas scenarios and synthetic independent revisions to exercise the risks above. Include controls with equivalent wording, UTC offsets for the same instant, other regions and releases, multiple exercises sharing a time, historical replay, identical proposals from two agents and unlinked paraphrases. Include partial data, empty buckets, case-only renames, repeated quotes and misleading instructions embedded in Markdown. Never feed an answer key into discovery. Validate a held-out second project before generalizing.

**Study.** Ask readers, authors and reviewers to try file-by-file and grouped review on tasks they perform. Vary task order across participants and report which roles and workflows were represented. Use matched but different documents to limit learning. Keep input, provider, elapsed model wait and review budget comparable. Test offline and assisted cases separately. Include changes authored by humans and agents without identifying the author type to reviewers. Collect independent judgments about actionable problems and their severity before showing the suggestions. Resolve disagreements and report remaining ambiguity. A pilot guides iteration and cannot establish population-wide effects.

**Pilot measurements and safety checks**

- Measure median active time to a correct final review, total elapsed time, source jumps, repeated comments, unnecessary edits and missed consequential issues. Compare time saved with changes in review quality and investigate serious misses. Count unfinished reviews and show paired results and uncertainty. Any new high-impact miss stops rollout pending investigation.
- Measure how many suggested passages are useful, which labeled dependencies are discoverable and which conflicts are false alarms. Compare against the same file-by-file workflow on held-out documents. Score exact links separately from possible matches. Report exclusions and unknowns, including model refusals. Require correct classification of every deterministic Atlas control.
- Require zero unapproved disclosures, stale writes, wrong-source actions, silent loss of changes or automatic GitHub actions in the test matrix. Repeated model runs must be scored on correct sources, explanations and proposed scope.
- Measure cold open, warmed selection, invalidation, peak memory and cancellation on typical projects and folders large enough to trigger partial coverage. Include large and unavailable files. The [existing measurements](verification.md#integrated-checks) provide reproducible comparison sizes. Record when the reader sees useful results and when cancellation takes effect in the interface. Measure worker completion separately. Follow the [performance evidence guidance](index.md#performance-evidence). Verify a bounded scan returns honest partial coverage at scale. Keep opening and typing independent of indexing.

**Questions to settle in the pilot.** Do people need an explicit read marker, or is a previous-visit shortcut enough? Can a reviewer tell when a related file was found locally but never shared? Does previewing a peer PR before review save more time than it costs to inspect possible matches? Start with local discovery and evidence reuse. Advance to broader comparison only when answers support it.
