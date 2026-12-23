# Keep a Markdown knowledge base useful

**Design proposal · 23 December 2026** · [Try the Atlas sketch](knowledge-walkthrough.html) · [Refactor and delivery plan](knowledge-refactor.md) · [Current behavior](reader.md#folder-review)

## What the walkthrough shows and what ships

The [interactive example](knowledge-walkthrough.html) uses three hand-written questions and simulates reviewing a change and drafting a comment. In the app, open a writable copy of the fictional Atlas folder and click **Review documents** beneath the project name in Files. The results come from the saved files.

| Question | Current route | What remains a human decision |
| --- | --- | --- |
| Which unit does 30 use? | **Suggested fixes → Review fix** links the definition in `settings.md` to the instruction in `clarity.md`. The expanded preview compares both sources. **Open draft** creates an undoable edit. Save and return to check both sources. | Approve the wording and verify the number independently. |
| How long should the desk wait? | Under **Decisions to make**, look for “export timeout”. **Ask the team** records a question about 10 and 20 seconds. **Team questions** shows replies, decisions and changed sources in this copy. | Establish whether the pilot has an exception. Share the Markdown record through the team’s usual workflow. |
| Who covers the evening shift? | Filter **Open tasks** for “evening shift” and choose **Open task** to read the duty lead’s existing request in `tasks.md`. | Confirm the branch and update the task. Opening it does not assign work or notify anyone. |

**Current boundary.** A portable discussion file can move with the project. Its status reflects the copy on disk. A saved reply gives no delivery or identity guarantee. The reader performs no automatic synchronization, assignment or publication. Private notes and hidden results stay separate.

**Proposed extensions.** The design below explores broader discovery, consequences, cross-repository decisions and shared handoffs. Validate them with independent working copies before relying on them for coordination.

## Design direction

Give a team a way to ask **“Can someone carry out this task from the docs we have, and will the answer still be right after this change?”** Make the unit of work one answerable question with evidence, an audience and a scope. The best result may be a two-word clarification, one link to an existing answer or a decision to leave a document alone.

Start with the familiar reader. Keep Read, Edit and Compare. Use Explore on a selection to understand evidence across files. Assistant provides reasoning and drafting in that same context. Notes holds human conversations and decisions. Use the existing review and Git paths to approve and share changes. A loose file stays a loose file.

## What a team could do

A branch coordinator opens the fictional project folder `Examples/Atlas` and chooses **Review → Review documents**. The first run reads eligible local files. It groups issues by what the reader is trying to do. It shows a useful source immediately, even offline. The coordinator can narrow to a folder, release, entry page or changed files. Opening a document alone never opts it into a folder audit.

| What the reader needs | What the sources establish | Best intervention |
|---|---|---|
| Start the pilot | `Examples/Atlas/product/clarity.md` lines 19–22 jump from signing in to verification. `Examples/Atlas/product/settings.md` lines 9 and 32–38 specify the duty lead, the Start pilot action, expected state and recovery. | Show the missing action and its consequence. Only the duty lead may start the pilot. Propose a short role-specific handoff and a link to the exact procedure. A numbering gap by itself proves nothing. |
| Set the request timeout | The draft supplies **30** at line 13. Settings supplies **seconds** at line 13. Neither establishes that 30 is the approved value. | Preview **Set the request timeout to 30 seconds.** in the draft only. If the definition is unavailable, ask which unit. Never borrow milliseconds from the search timeout. |
| Export the report | The draft says **10 seconds** at line 30. Settings says **20 seconds** at line 42. A shorter wait may cause the operator to give up early. | Compare both in context. Ask whether this pilot intentionally overrides the console setting. Only after a decision propose the resulting edits. Leave collector and upload timeouts alone. |
| Cover an evening handoff | `Examples/Atlas/operations/rollout.md` line 51 asks which branch. `Examples/Atlas/tasks.md` line 17 already asks the duty lead to confirm. | Show **Pending · Duty lead to confirm** and open that task. Do not invent a branch, tick the task or create a second request. |
| Change an alarm | The `Examples/Atlas/decisions/002-alarm.md` and `Examples/Atlas/operations/rollback.md` exclude equality. A proposed inclusive boundary changes the drill from 09:07 to 09:05 UTC. | Reuse the [worked comparison](connected-review-concept.md#the-atlas-drill). Check the operator, population and all five buckets before showing a computed time. Revisit the runbook, diagram, notice and any new training material. Keep historical incident reports intact. |

A second team illustrates the general rule. A lab handbook asks “Who may release a sample after the second check?” The answer exists only in a quality policy. A bench card must remain usable when printed. Offer the role and exception on the card with a link back, keep the full procedure in the policy, and remember the dependency. If the new policy names a different role, reopen that question. An older training exercise with a different effective date stays historical.

## A single interaction

The following example assumes the two listed passages are accessible. The consequence is an interpretation and needs review. Offline the first line can simply show the two exact settings. The [interactive sketch](knowledge-walkthrough.html) uses fixed text and simulates revisions in memory.

```text
Atlas  ›  East Quay pilot  ›  Export a report                 Back

How long should the desk wait?
The draft allows 10 seconds [1]. Console settings allow 20 [2].
The desk could stop waiting before the export finishes.

[Compare]   [Ask author]                     Sources · 2
```

1. **Orient.** Opening Explore on a selection pins its document, section and revision. Review documents uses its own project tab with a folder origin. In Compare default to what changed and what depends on it. Selecting a topic reveals the affected decision and one expanded issue. Show the most consequential open question first. Unrelated issues stay collapsed. No forced task list in Read.
2. **Inspect.** One Sources disclosure shows why each passage matters, the quoted original, role, heading and revision. The map uses the same selection and order. Clicking a citation previews first. Opening the source reuses a compatible tab or opens a new one. Back returns to the exact issue, scroll, draft answer and checked evidence. Only the active evidence span is emphasized.
3. **Decide.** If the issue has a checked mechanical repair, show **Review fix**. For disputed intent show **Compare** and **Ask author**. Use one composer for an answer or a follow-up. Say what would change before suggesting it. No provider means navigation, copy, comment, editing and local checks still work. No prompt templates or empty chat surface.
4. **Repair.** Use the existing grouped before/after review. Show the subject, file and reason for each change. Select edits, open undoable unsaved drafts, save normally. If a target is already being edited, take the user to the existing draft or let them skip it. Recheck saved and pending files separately. A proposal expires when its input changes. Preserve the user's words.
5. **Return.** After a successful local recheck, show what was verified and which question remains. Offer the next affected issue. A person's approval is a separate act. Closing Explore restores the underlying reader. Local dismissals, private notes and unsubmitted proposals never become team decisions.

At narrow widths show one level at a time with a named Back action. At wide widths keep the document and a single inspector, allowing the existing expanded evidence view. Use native glass for navigation and controls, solid content, one accent selection and quiet secondary typography. Hide unavailable actions, retain a short reason when an expected action became unavailable. Never rely on color alone. Avoid a fifth mode, a dashboard, a health score, extra toolbar buttons and a second notification queue. Follow the [native design guide](design.md).

## Define gaps before searching for them

A large corpus can be internally consistent and still omit an entire job. Define coverage against named user needs. Derive leads from headings, procedures, broken references, explicit decisions, assigned tasks and the current change. Let people deliberately add a recurring question from a review. Never ingest private conversations, clipboard history or usage analytics to build a backlog.

Keep the local scan factual. Headings and recurring terms help navigation, never create review obligations on their own. A missing step, misleading explanation or insufficient warning needs a human or model judgment. Show a person's question, an observed link problem and a provider interpretation with distinct labels. Only actual model analysis creates the existing Assistant overview. Use the interface language for explanations, follow a deliberate chat language switch, quote originals and draft fixes in the source language.

A team can choose a normal Markdown page and select existing checklist items as review questions. Offer an ordinary Markdown draft only if they want a shared version. Example of portable input for a team creating a page at the Atlas root:

```md
## East Quay · Branch coordinators · Pilot 2.4

- [ ] Who starts the pilot and what confirms success?
  - Start at [Pilot instructions](product/clarity.md#open-the-branch).
  - Check [Console procedure](product/settings.md#open-the-branch).
```

The example is readable in any editor. A user explicitly chooses this section and confirms entry versus evidence links. Ordinary tasks stay ordinary. Checklist state belongs to the team. No mandatory schema, generated index files or hidden repository database. Store derived dependencies locally. On a second Mac rebuild from the chosen page and revision. If ordering, locale or link roles are ambiguous, ask for confirmation. A changed checkbox alone cannot prove that instructions work.

Keep three distinct observations for each question.

| Observation | Evidence | What the user can do |
|---|---|---|
| Reachability | An entry page has a working path to the answer, a broken fragment, or no path in the checked navigation set. | Repair the nearest relevant link. Check that the link text tells the intended reader what it opens. |
| Sufficiency | Instructions give a role, action, material conditions, expected result and recovery where relevant. A step, exception or decision may still be missing. | Fill only the missing part, ask one discriminating question or link an existing discussion. |
| Currency | Accepted dependencies still match, a new exception appeared, or applicability changed. | Show the previous conclusion and changed passage together. Request human confirmation where needed. |

**Triage by consequence.** First show a changed rule that makes the current task unsafe or impossible, then unresolved decisions and inaccessible prerequisites, then optional concision and organization suggestions. Within a tier prefer evidence relevant to the active audience and change. Collapse repeated symptoms under their root question. Never interrupt typing or elevate a task solely on file age, word count, number of backlinks or a model score. An isolated page can be an intentional entry point.

Use **Confirmed issue** for reproducible failures such as a missing local anchor in a fully checked target. Use **Check this** for a possible contradiction or unclear procedure. Use **Pending** when a person or live check is required. Use **Not checked** for missing access or unsupported input. When search finds no answer say which material was searched. Keep “No issues found in the checked material” distinct from completeness. No hard link failure for an inaccessible target, ambiguous wiki alias, unsupported heading dialect or unexamined revision.

## Structure that follows the work

**Use overlapping groups of passages.** A procedure can contribute to both a launch and an emergency response. Keep each file at its real path. Show a short task label taken from a heading or confirmed question, a useful entry page, the governing sources, the instructions that depend on them, and only then background. Let the same passage appear in several groups while one underlying issue is counted once. Keep useful standalone pages ungrouped.

In [the Atlas probe](verification.md#knowledge-structure-probe), only 7 of 105 file pairs share a directory. Ordinary links connect 45 pairs directly. A two-hop walk connects every pair because the README links everywhere. Use navigational hubs to find candidates and to assess paths. Require independent evidence for topic membership.

1. Parse sections, list nesting, link destinations, definitions, table headers, code keys and diagram labels into source ranges. Preserve raw quotes and qualifiers. Use short windows to search and intact blocks to interpret. Include other passages from the same file. Exclude only the pinned span and true self-overlap.
2. Start from an explicit question, decision, section, selected text or changed fact. For a folder with no curated questions use sparse candidate seeds from recurring distinctive subjects, titled procedures and explicit links. Prefer a named entry page. Never synthesize hundreds of speculative obligations.
3. Union exact links and backlinks, identifiers, vocabulary, aliases, names and available local semantic matches. Downweight navigation hubs and boilerplate. Expand one bounded step through strong members. Require an anchored subject and compatible scope, or corroborating signals from distinct members. A single number, heading, shared template or vector similarity is insufficient. Leave plausible weak leads under **Other matches**. Do not force a global partition.
4. Rank separately by purpose. For definitions prefer applicable explicit decisions. For impact promote dependent instructions, including drafts. For historical questions retain the correct past revision. Compare version, effective date, environment, audience, units, operator and exceptions. Unknown scope lowers confidence. Conflicting authorities trigger inspection. An approved label, Git recency or reviewer assignment alone cannot establish truth.
5. Detect repeated passages using normalized token sequences and an inverted index. Measure both shared fraction and how much of a shorter passage is contained in a longer one. Retain negation, punctuation in identifiers, numbers and boundary operators in exact comparisons. Distinguish shared boilerplate, deliberate self-contained repetition, diverged copies, translations and genuinely redundant explanations. Offer **Keep both**, **Link to source** or **Compare**. Never rewrite a translated warning or delete a page on similarity alone.
6. Suggest structure only where it changes an outcome. A remote answer needs a better entry link, independent tasks in a sprawling page may merit a split, two competing procedures may need a canonical one, and an urgent instruction may need the key rule inline. Preview inbound references, anchors and redirects before a move. Defer bulk moves until a safe transaction and recovery path exist.

Group identity follows a confirmed question or seed plus scope. Retain user labels and exclusions locally while that subject is unchanged. Splits and merges suggest reassessment. Never carry approvals across inferred membership changes. Compare this approach with simpler heading and link retrieval. If groups add navigation cost without improving outcomes, keep grouping internal.

## Automation with boundaries

| Trigger | Automatic local work | Explicit user action |
|---|---|---|
| Open an approved project | Reuse eligible metadata, show the current document immediately. Build a bounded snapshot lazily on first use. | Review documents for broader coverage. No extra scan for a loose file. |
| Edit or switch tabs | Update the active draft privately after a pause. Cancel superseded work. Keep the last stable result visible. | Inspect impact. Authorize a draft separately before sharing. |
| Save, rename, delete, change branches or add a new file | Recompute affected references, subjects and recorded answers. Coalesce notices while work is in progress. | Review actionable changes in the existing workspace. |
| Open a PR or revisit a checkpoint | Separate inherited issues from new, resolved and interacting changes. Preserve full diff access. | Decide, comment, submit, commit, push or open a PR through the existing actions. |
| Ask for interpretation | Prepare a small, diverse set of passages including counterevidence. Show exact scope and sampling. | Use the current provider controls and explicit sharing review. Every Explore send stays deliberate. |
| A decision reaches a team-defined review date | Mark it due on next open. Keep it usable with that qualification. | The owner verifies or amends it. No automatic expiry based on age. |

Use Apple language tools for discovery and existing Codex or Claude Code support for optional interpretation in Explore. Keep ordinary Assistant's on-device options. A cloud failure never silently switches providers. AI can rank uncertain candidates, summarize consequences, identify missing conditions, ask one useful question and propose edits. Ground each factual statement in the approved passages. Validate source identity, uniqueness, revision, quotes, quantities and allowed actions locally. Citation matching alone cannot establish entailment. Withhold unsupported claims, show the evidence, and offer a narrower check. Save user answers as proposed intent until explicitly adopted.

For team handoff reuse linked discussions and the existing decision-record draft. Suggest a reviewer when trustworthy base-branch ownership is available. Authorship, routing, verification and authority are different. Local snoozes apply to an exact issue fingerprint and expire on relevant change. A shared exception requires an explicit reviewed reason, scope and optional revisit date in ordinary team material. A changed dependency marks a past decision for recheck without erasing who decided what.

## Research behind the choices

- [Uddin and Robillard](https://www.cs.mcgill.ca/~martin/papers/ieeesw2015.pdf) identified ambiguity, incompleteness and incorrectness as especially severe in API documentation. This population does not represent every knowledge worker. [GOV.UK](https://guidance.publishing.service.gov.uk/writing-to-gov-uk-standards/plan-manage-content/identify-user-needs/) uses acceptance criteria for user needs. Evaluate whether someone can complete the task.
- [Diátaxis](https://diataxis.fr/compass/) separates learning, performing, understanding and reference. Use intent to distinguish documents with similar wording. [Google’s linking guidance](https://developers.google.com/style/cross-references) supports preserving short essential context and linking to a precise target.
- [Obsidian](https://obsidian.md/help/plugins/backlinks) separates linked and unlinked mentions. [Notion](https://www.notion.com/help/wikis-and-verified-pages) makes owners and review timing visible. [GitBook](https://www.gitbook.com/blog/audit-docs-with-gitbook-agent-and-mcp) uses evidence from real questions. Borrow those affordances with explicit local scope. Product documentation does not demonstrate a productivity gain.
- [Overlapping community research](https://www.cs.utexas.edu/~inderjit/public_papers/overlapping_commumity_cikm13.pdf) motivates local expansion from seeds. [Broder’s resemblance and containment measures](https://doi.org/10.1109/SEQUEN.1997.666900) motivate comparing a short checklist with a long manual. Both need validation on real Markdown projects.
- [ALCE](https://arxiv.org/abs/2305.14627) evaluates correctness and citations separately. [RAGTruth](https://aclanthology.org/2024.acl-long.585/) documents unsupported claims even with retrieval. Test adversarial omissions and abstentions as well as useful answers.
- [GitHub CODEOWNERS](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners) uses the base branch for PR review routing. [Apple’s AppKit guidance](https://developer.apple.com/videos/play/wwdc2025/310/) informs the existing window design. Neither requires another app mode.
