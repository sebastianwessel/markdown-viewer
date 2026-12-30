# Reader development

See the [first steps and release plan](first-steps.md) and [verification record](verification.md#first-steps-and-assistant-controls) for onboarding, optional tools, model choice and distribution checks.

Capture new feedback here while work is in progress. Use [GitHub Issues](https://github.com/sebastianwessel/markdown-viewer/issues) for the discussion and link the issue here when one exists. Keep private documents, branch names and logs out of public reports.

## Team knowledge maintenance

- [x] [Format selected words and update a checklist together](verification.md#editable-elements). Keep Markdown prefixes and authored styles independent of task state.
- [x] [Edit images and tasks in place](verification.md#editable-elements). Share image layout, source mapping and inline presentation. Use the [element matrix](rendering-quality.md#read-live-and-source) for the authoring path and expected differences.
- [ ] Check the remaining [presentation differences](rendering-quality.md#parity-check-plan) in narrow layouts, accessibility and complex Markdown combinations.

- [x] [Shared document properties](verification.md#shared-document-properties). Keep the YAML disclosure, highlighting and reading position consistent between Read and Live for saved files and drafts.

- [x] [Read and Live layout](verification.md#read-and-live-layout). Keep the reading position, separate editable YAML properties from the body and use a single editor for ordinary code.

- [x] [Document overview tabs and Live blocks](verification.md#document-overview-tabs-and-live-blocks). Keep findings beside the source and show a live preview when editing diagrams.

- [x] [From analysis to a decision](verification.md#from-analysis-to-a-decision). Use one explicit review and keep the question, evidence, optional comments, suggested wording and next action together.
- [x] [Reconcile timeline selection with an external edit](verification.md#atlas-review-and-recheck). Keep the requested historical comparison without showing outdated working text as current.

- [x] [Compare per-detail reasoning and passage references](verification.md#reasoning-and-citation-study) with the previous flow on matched multilingual questions. Track misplaced trust in real but inapplicable citations separately from unusable references.

- [x] [Trace long local generations](verification.md#local-comparison-study) and compare competing evidence, language, misleading answers and latency on two Macs.
- [x] [Compare retrieval and four-bit local models](verification.md#retrieval-and-offline-reasoning) on fresh multilingual libraries and record citation failures separately from missing evidence.
- [ ] [Evaluate optional offline models and reviewed file creation](assistant-refactor.md#optional-local-models-and-file-actions) before offering downloads. Check runtime compatibility, redistribution, offline operation and editing safety.

- [x] [Recover malformed local passage answers and preserve inline citations](verification.md#local-passage-recovery). Check new matching questions with the original and requested languages separately.

- [x] [Compare Apple Intelligence with and without a separate evidence selector](verification.md#apple-evidence-roles), including language adherence and installed translation.
- [x] [Compare the M5 Pro with the M1 Max](verification.md#m5-pro-replay) on the same passages and inspect invented gaps, language adherence and incorrect references.
- [x] [Compare structured local answers on both Apple models](verification.md#structured-local-answers) with explicit evidence per detail, partial questions and wrong-audience alternatives.
- [x] [Compare matched language pairs and move file commands below the tabs](verification.md#language-pairs-and-file-commands). Separate retrieval from answer quality and record actual model capacity.
- [ ] Verify pointer transitions, VoiceOver and Reduce Motion on the file bar.
- [ ] Reduce wrong-audience transfers and missed conditions on new documents. Check meaning against the source separately from citation validity. Test automatic selection and generation together on both variants.
- [ ] Verify a paid OpenCode Console request with a compatible account and explicit permission, including cancellation and disconnect during generation.

- [x] [Recover supporting passages for questions with several parts](verification.md#complementary-explore-sources). Check missed sources and unrelated selections separately, then grade answers against the cited passages.

- [x] [Include wider Explore evidence by default](verification.md#wider-explore-default). Keep the source list editable and let readers narrow it to the marked passage or restore their previous checks.
- [x] [Compare automatic suggestions, wider evidence and a separate filter](verification.md#explore-with-a-separate-filtering-call) on the same multilingual questions. Record coverage, missed facts, extra citations, time, tokens and sharing.

- [ ] [Follow up on the Explore benchmark](verification.md#explore-with-a-separate-filtering-call). Measure long, independently authored policies beyond the generated portfolios. Recheck paraphrases, short technical terms and wrong-audience distractors on new material. Separate retrieval failures from withheld quantities and invented sequencing. Reduce question-only references. Preserve manual exclusions and avoid citing irrelevant passages when there is no answer. Check written numbers across languages without accepting unsupported quantities.

- [x] [Verify discussion scope, delivery recovery, folder regrouping and editor performance](verification.md#review-scope-reliability-and-product-tour). Update the site, reader instructions and captioned Atlas tour together.
- [x] [Review a correction, fill in a missing detail or finish a task](verification.md#folder-actions-and-markdown-forms) beside its source. Use the shared Markdown editor across work and review. Keep related topics in Explore.
- [x] Integrate [competing edits](reader.md#resolve-competing-edits) into the PR report. Check a real conflict and a clean result, preserve both sides’ unrelated work, prepare discussion or review the combined result, verify a disposable update and recover from uncertain delivery. See [evidence and live limits](verification.md#resolve-competing-edits).
- [x] Verify the [folder report and inline decisions](reader.md#folder-review), the return path through the papers and the searchable [pull request list](reader.md#reviewing-a-pull-request) in the app. See [checks and remaining manual coverage](verification.md#folder-decisions-and-source-navigation).

- [x] [Recheck saved passages in Explore](verification.md#recheck-saved-passages-in-explore) after editing both the selection and its reference. Preserve the earlier conversation, retire outdated fixes and check for external edits when returning to a saved group.

- [x] [Keep actions with their targets](native-review.md#keep-actions-with-their-targets) during a search, a first comment, interrupted gestures and a GitHub handoff. See [the verification record](verification.md#keep-actions-with-their-targets) for limits on desktop and accessibility checks.

- [x] [Keep the question and its sources in view](native-review.md#keep-the-question-and-its-sources-in-view) through changing providers, resizing the inspector, selecting a topic and reading marked passages. Check cancellation, accessibility names and recovery. [Evidence and remaining checks](verification.md#keep-the-question-and-its-sources-in-view).

- [x] [Follow an action to its destination](native-review.md#follow-an-action-to-its-destination) through file and folder menus, selection controls, compact media inspection and checking two changes together. [Results and remaining checks](verification.md#follow-an-action-to-its-destination).

- [x] [Keep comments alongside the draft](native-review.md#keep-comments-alongside-the-draft). Check the original and edited words, unavailable passages, folder controls across resizes, link choices, review history, PR recovery, multilingual tables and download states. [Evidence and remaining checks](verification.md#keep-comments-alongside-the-draft).

- [x] [Keep the right file in view](native-review.md#keep-the-right-file-in-view) when switching between a draft, a comparison and a team review. Check the comment target, topic selection, branch corrections, Reading and update status. [Evidence and remaining checks](verification.md#keep-the-right-file-in-view).

- [x] [Review a correction](native-review.md#review-a-correction) from startup through a folder check and unsaved draft. Distinguish the sources, keep the actions close, preserve a way back after cancellation and check right-to-left history navigation.

- [x] [Follow a question](native-review.md#follow-a-question) from a saved page through local search, a private note or request, reattachment and feedback. Keep the action with the selected item. Check [coverage and remaining manual checks](verification.md#follow-a-question).

- [x] [Keep controls aligned while inspecting and acting](native-review.md#inspect-and-act). Verify Find, document properties, slash commands, insert sheets, zoom, source returns and GitHub delivery states in mounted windows. See the [remaining desktop and service checks](verification.md#inspect-and-act).

- [x] [Keep actions with their current task](native-review.md#actions-and-recovery). Check progress, stopping and resuming, changed account status, compact folder review, keyboard selection and reopening Files. [Local evidence and remaining checks](verification.md#actions-and-recovery).

- [x] [Keep review actions beside their evidence](native-review.md#reviewing-a-change-in-context). Check filtered sources, short edit previews, team replies, decision records, renamed links, stale GitHub comparisons and recovery without losing drafts.

- [x] [Clarify menu groups and keyboard actions](native-review.md#menus-previews-and-keyboard-access). Check cancellation, passage identity, mirrored comparison, comment selection and the one-file proposal. [Test evidence and manual follow-up](verification.md#menus-previews-and-keyboard-access).

- [x] [Review compact controls and recovery paths](native-review.md#compact-controls-and-recovery). Check disclosure targets, comments, comparison, Assistant, Settings, GitHub setup and update alerts. See [local checks and open desktop evidence](verification.md#compact-controls-and-recovery).

- [x] [Separate findings from actions](design.md#distinguish-reading-from-taking-action). Check compact layouts, translated controls, review status, warning cues and destructive commands. [Verification and remaining manual checks](verification.md#review-continuity-and-recovery).

- [x] [Keep results current while working](verification.md#review-continuity-and-recovery). Check repeated rules, scope, background refresh, cancellation, topic titles and publication recovery against [folder review](reader.md#folder-review) and [state consistency](design.md#state-consistency).

- [x] [Check integrity after changes](reader.md#integrity-after-a-change). Checked focused review, proposed repairs, undo, repeated saves, incomplete scope and a saved correction excluded from the outgoing selection. See [verification and limits](verification.md#integrity-after-a-change).
- [x] [Keep a question and its verified outcome together](workspace-journeys.md#following-one-decision) across Work, Comments and Pull Requests. Checked launch scope, draft selection, folder search, follow-up context, partial results, linked new pages, grouped saving and delivery recovery. See [verification and limits](verification.md#following-one-decision).
- [ ] Investigate the extra return-label match in the [retrieval survey](verification.md#review-continuity-and-recovery) with independent documents that reuse the same vocabulary for different processes. Preserve the closely related instructions a reviewer needs.
- [ ] Revisit differences with no shared subject wording. The [independent examples](verification.md#following-one-decision) still miss two differently worded return policies. Evaluate on new cases alongside equivalent durations, distinct audiences and historical controls.
- [ ] Observe first-time readers finding a rule, asking privately, sharing, correcting two pages and resuming after interruption. Check whether they can name the audience, affected pages and open work. Compare steps, changes of focus and unintended actions.

- [x] [Keep drafts while changing views](workspace-journeys.md#file-presentation-and-work-in-progress). Project Read and Compare from the current editor. Preserve the active passage, undo stack and file while visiting Comments. Retire a covered comparison after a local save. Make that save explicit before review.
- [x] [Show progress and recovery in context](workspace-journeys.md#waiting-and-recovery). Tie each pending request to its owner and keep reviewed actions separate from provisional output. Restore a stopped question, give failed operations a relevant next action and discard late results.
- [ ] [Validate with assistive technology and independent accounts](verification.md#draft-continuity-and-assistant-recovery). Repeat the draft and approval paths with VoiceOver in light and dark appearances. Check a multi-topic request and an author reply from a fresh checkout. Interrupt a real team handoff between accounts and confirm delivery before retrying.

- [x] [From an explanation to a decision](workspace-journeys.md#review-a-decision-across-files). Keep a private topic across comments, drafts and saved changes. Review separate contributions to the same file, with one public title per topic. Offer a pull request from the empty folder.

- [x] [Keep files in native tabs](verification.md#document-tabs-and-empty-folders). Show the first file’s tab, keep editors and pinned reviews available, and return to the folder after closing the final document.

- [x] [Native comment workspace](workspace-journeys.md). Move document modes beside the filename. Collect private comments from the opened folder, keep older passages, work through selected questions with Assistant and prepare independent messages for a PR. Show general messages and review summaries alongside line discussions.
- [ ] [Follow-up verification and design](workspace-journeys.md#how-to-get-there). Check live two-account handoffs, multiple PRs, recovery after relaunch, partial delivery and VoiceOver. Evaluate a durable link from each local question to confirmed team messages and revisions.

- [x] [Check the Comments workflow](verification.md#real-comments-and-responses). Inspect the real PR report with nested replies and separately verify a selected pair of Atlas questions through a live Terra proposal, Undo, Redo, Save and cited recheck.
- [ ] [Keep the question in view](workspace-journeys.md). Check complete instructions in explanations and align provider choices across Compare and Explain. Review remaining duplicate toolbar, draft and discussion actions against the [journeys](workspace-journeys.md#how-to-get-there).

- [x] Keep each [review outcome](review-journeys.md#one-review-several-decisions) visible. Support editing a linked local comment, reopening a decision and choosing which passage a comment belongs to.
- [x] [Continue a document review](review-journeys.md#one-review-several-decisions) across findings, local comments, unsaved edits and workspace visits. Keep earlier decisions tied to their source version.
- [x] [Guide the next decision](review-journeys.md) from an inline paper comparison to a local draft or review suggestion. Preserve review context across source visits, inspect multiple marks per page, verify a saved correction and advance through open findings. [Checks and limits](verification.md#review-journeys).

- [x] [Keep findings and marked pages available across file visits](verification.md#atlas-decision-and-review-tabs). Explain a standalone selection, open the paper comparison beside chat, group issues ahead of background updates and return to the same review after checking sources.

[Research](knowledge-maintenance.md) · [Plan](knowledge-refactor.md) · [Results and remaining checks](verification.md#folder-review)

- [x] [Explain a selection in one step](verification.md#selection-actions-and-source-navigation) and reveal a unique verified source when opening a review card. Keep the compass local and respect provider choices.
- [x] [Explore in the inspector](verification.md#exploring-a-phrase) without switching modes. Keep the marked words distinct from the supporting sentence and avoid flashing the sources list while checking for chat.
- [x] [Resume Explore without replacing a conversation](verification.md#explore-sharing-and-regression-checks), keep the same inspector tabs and show the question field with suggested sources. Separate sharing permission from installation status. Check behavior and evidence rather than arbitrary time or coverage targets.
- [x] [Align the inspector and sharing controls](verification.md#shared-inspector-and-connected-assistants) across modes. Check local evidence previews, provider-specific connections and a stopped question on return.
- [x] [Compare marked pages, review a unit correction and track a PR decision](verification.md#private-sessions-and-github-conversations). Keep private questions in memory, read shared replies from GitHub and exclude legacy discussions from automatic suggestions.
- [x] [Use the main pane for grouped reviews](verification.md#actionable-reviews-and-terra) with a folder tab, PR overview, evidence in chat, proposed edits, approval and recheck.
- [x] Review incoming Markdown link repairs after a rename. Check stale files before opening undoable drafts.
- [x] Recheck bounded excerpts, track review dependencies and dates, suggest new mentions and draft a shared question.
- [x] [Compare search quality and live Terra results](verification.md#explore-evidence-and-terra) on independent libraries. Retain all previous useful checks. Verify exact citations and recheck translated durations, clock times and a follow-up.
- [x] Measure warm and new queries on larger folders, cancellation and memory. Verify keyboard filter actions, narrow windows and sandbox boundaries.
- [x] [Separate controller responsibilities and narrow suggested checks](verification.md#controller-boundaries-and-passage-relevance). Repeat Atlas review, two-file editing and recheck with Terra. Keep every mandatory passage discoverable in the measured libraries.
- [x] [Exercise a live Atlas handover on GitHub](verification.md#atlas-handover-on-github) with two review rounds, approved edits, publication and independent rechecks.
- [x] [Turn a team reply into a multi-file review](verification.md#from-decision-to-drafts) without copying. Show the selected replies, speakers, files and assistant before preparing edits. Keep public replies separate from private chat.
- [x] [Verify identical quotations in different documents](verification.md#from-decision-to-drafts) by file and revision. Show missing sources and recheck saved documents.
- [x] [Recover unfinished reviews](verification.md#recovering-an-interrupted-review) across Comments, PR overview and source tabs. Find team replies in folder search, preserve compatible drafts, recheck changes and avoid repeating a push after delivery.
- [ ] Repeat the handover with two people using different accounts. Check access, notifications and whether both can reach the right decision unaided.
- [ ] Check whether Explore finds the evidence needed for a decision on unfamiliar folders. Compare missed sources, unrelated suggestions and unsupported answers with [the earlier runs](verification.md#local-evidence). Keep evaluation labels outside the search folder and get an independent judgment where relevance is unclear.
- [ ] Observe readers completing a task in a larger folder. Record where waiting, losing context or correcting a suggestion interrupts the work. Compare with the [recorded measurements](verification.md#integrated-checks) under comparable conditions.
- [ ] Complete the manual accessibility, localization, low-memory and sandbox interaction matrix in the delivery plan.

## On-device review and focused questions

Explore now uses [local discovery and optional reasoning](verification.md#explore-suggested-passages). The [paired checks](verification.md#explore-reasoning-providers) informed the retirement of on-device explanations in Explore. Ordinary Assistant keeps its local option.

[Explore context and navigation](verification.md#explore-context-and-navigation) covers local ranking, source visits, checked passages and stricter evidence checks. Keep the independent library as regression material.

**Open · Evidence quality.** Check more folders where multiple passages matter for a single decision. Keep measuring unrelated inclusions, especially overlapping operational instructions. The Terra follow-up passed after a correction. Repeat with separately authorized Claude Code material. Check native-speaker interpretation, VoiceOver, the unlocked window chrome and the sandboxed build.

The [refactor plan](assistant-refactor.md) tracks default local preparation with opt-out, citations and reduced context. [Verification](verification.md#local-review-and-focused-questions) separates live Apple results from simulated provider transport. Measure multilingual answer quality, energy use and missed exceptions on independent documents before expanding automatic retrieval. Compare provider token counts only with permission to share the evaluation material.

## High priority · Rendering quality and GitHub compatibility

Use the [rendering corpus](rendering-quality.md) to compare affected surfaces before and after a rendering change. Compare [diagram geometry](mermaid-baseline.md) when diagrams could change. Record remaining layout, accessibility, offline and fidelity gaps in the verification record.

## Local checks and remaining evidence

See [verification](verification.md) for completed checks and their limitations. Track device and account checks separately from the direct release workflow.

- [x] Inspect the six-page large-text print PDF. Paper inspection was replaced by PDF review.
- [x] Recheck [math feasibility](math-evaluation.md) and selectable TeX. Defer typesetting until supported font loading and distribution notices are available.
- [x] Create and update a live two-file draft PR. Verify a rejected push and retry of the same commit. A signed-in, read-only account is still needed for a real authenticated denial.
- [x] Compare On This Mac and Codex on a public timeout and rollback diff. Both got the facts right. Only Codex returned linked references in this run.
- [x] Exercise all three tab preferences, detachment, dirty Quit and a pinned review beside a local save.
- [x] Exercise marked text, coordinated replacement, conflict recovery and large-file fallback.
- [ ] Repeat [interaction checks](native-review.md) with a physical keyboard and an input method. Cover iCloud conflicts, divider drags, Full Keyboard Access, VoiceOver and Increase Contrast. Include spoken file statuses.
- [x] Open a folder with a fresh sandbox grant, verify the local SVG and Mermaid diagram, save a byte-identical copy with Save As and recheck both images.
- [ ] When testing the optional Store edition, verify first Documents permission and Finder Space with its signed extension on a clean installation.

## Version 0.4.0 release checks

- [x] [Verify packaging and updater behavior](verification.md#version-040-test-installation) against the release ZIP, check the tap transition, validate release notes and reject invalid publication attempts offline.
- [x] Test a Homebrew installation, upgrade and clean reinstall with the published previous version and a local candidate. Test both public download routes against fixtures.
- [ ] After merge, check Pages. Use **Test release** with **Unsigned** on main for a rehearsal without publishing. Verify the macOS warning, Quick Look, Shortcuts and existing reviews on a clean eligible Mac.
- [ ] If switching to Developer ID distribution, configure the signing secrets described in `docs/releasing.md` and rehearse a notarized release.
- [ ] After the maintainer runs **Publish release**, check both public download URLs, confirm the exact GitHub asset and checksum, install from a prior direct version and upgrade the separate Homebrew installation. Check live search access, social previews and the sitemap after deployment.

## Getting started and model choices

- [ ] Review localized terminology, typography, keyboard navigation and VoiceOver with native speakers of each new language. Include Arabic menus and mixed-direction paths.

- [x] Keep Atlas out of the installation. Offer skippable first steps, separate installed tools from account checks and expose the model and reasoning effort before sending.
- [ ] Repeat sign-in expiry, model rejection and permission checks with authorized live test accounts. Check VoiceOver, keyboard navigation and a clean Mac without developer tools.

## Recent changes

| Feedback | Outcome | Checks |
| --- | --- | --- |
| Install from a dedicated Homebrew tap. | Published the 0.3.0 cask. The Publish action updates the tap automatically once the new workflow reaches main. Confirm the first live macOS 26 upgrade after publication. | [Tap verification](verification.md#dedicated-homebrew-tap-and-release-updates), MD-UPDATE |
| Edit GitHub alerts and keep essential controls in narrow windows. | Create and change all five alerts in place. Add footnotes, details, dividers, inline math and text formats. Adapt the toolbar as space changes. | [Editor comparison](rendering-quality.md#read-live-and-source), MD-WRITE, MD-WINDOW-DESIGN |
| Keep the same passage across modes. | Track scroll and selection separately. Restore Live / Source in a single editor, separate Save and group each revision label with its rendering controls. | [Passage and toolbar checks](verification.md#passage-and-toolbar-checks) |
| Keep navigation stable while editing and show unsaved changes. | Retain the path and centered modes. Use the toolbar and menus for Undo, Redo, Save, Save As and a confirmed, undoable revert. Refresh glyphs after edits that change the font of following lines. | MD-WRITE, MD-WINDOW-DESIGN |
| Suggest affected files after analyzing a document. | Rank linked and unlinked Markdown locally in the eligible project. Let the reader choose either file or both without sending a message. | MD-REVIEW-ASSISTANT |
| Keep history navigation distinct from leaving Compare. | Remove the timeline close button. Keep the latest version and compact or expanded details accessible. | MD-GIT-COMPARISON-LAYOUT |
| Find unlinked files, retain project roots and follow notes into Edit. | Added local ranking and opt-in excerpt suggestions, per-project navigation, independent GitHub availability, direct editing of the latest local comparison, draft note tracking and responsive history and drop targets. | [Atlas project and writing checks](verification.md#project-discovery-and-editing) |
| Suggest linked files, simplify replies and let content scroll beneath the controls. | Added a single-step reply with linked settings, provisional text and edit previews, continuous prioritized findings and one floating composer. Removed the stray message background. Added file drag feedback and softened the timeline edge. | [Linked Atlas reply and floating controls](verification.md#linked-atlas-reply-and-floating-controls) |
| Make Assistant results easier to act on and verify the full Atlas flow. | Overview appears after analysis, with up to 12 entries initially. Reviewed and saved two real Codex suggestions and rechecked both files in the same conversation. | [Atlas Codex review](verification.md#atlas-codex-review) |
| Use native Liquid Glass and keep the first and last edits visible. | Raised the minimum to macOS 26, corrected SDK linkage and checked the toolbar, full-height sidebar, shared comparison controls and history ruler. Updated the site, film and guide. | [Native layout and packages](verification.md#native-layout-and-packages) |
| Inspect remaining sheets, dialogs and secondary windows and refresh public help. | Corrected clipped review text, file selection and reply visibility, simplified insert and publication sheets, and replaced tour media, captions and walkthroughs. | [Dialog and film walkthrough](verification.md#dialog-and-film-walkthrough) |
| Reduce noise across the whole app, including secondary windows. | One expanded review card, actions tied to the selection, visible failure reasons, contextual recovery and shared content inspection at consent. Simplified menus, popovers, decision and GitHub sheets. | [Surface checks and remaining manual tests](verification.md#review-cards-and-secondary-surfaces) |
| Keep Assistant still, reduce the mini timeline and align controls across the app. | Anchored navigation and draft, a 32 pt ruler, shared native controls, grouped Settings and consistent review sheets. | [Layout checks](verification.md#native-controls-and-assistant-layout-december-21-2026) |
| Browse history in Read and keep Git colors visible. | A compact ruler follows a file or selected paragraph with multiple versions. A clock marks the revision separately from colored status indicators. | MD-GIT-CHANGES, MD-GIT-COMPARISON-LAYOUT |
| See the last relevant change and ask about it immediately. | Compare opens Assistant without model use. File, paragraph and cited question history share a compact timeline. | MD-GIT-CHANGES, MD-GIT-COMPARISON-LAYOUT |
| Review documents in different languages. | Explicit AI analysis preserves original quotations. Git change highlights remain available separately. | MD-REVIEW-ASSISTANT |
| Reduce inspector controls and answer questions in place. | One primary analysis action, optional inspection of shared content, accessible native composer and per-file edit review from replies. | MD-REVIEW-ASSISTANT, MD-WRITE |
| Review a document without guessing at missing details. | Assistant combines explicit analysis, source checks, review questions and undoable corrections. The fictional `Examples/Atlas` project includes reproducible checks in `Tests/AtlasEvaluation`. | MD-REVIEW-ASSISTANT, MD-WRITE |
| Find changes in collapsed folders without a second line on each file. | Compact symbols mark changes up the tree. Type icons and filled folders distinguish Markdown and Mermaid. Open a diagram without leaving a draft. | MD-GIT-TREE-NAVIGATION |
| Switch from a PR comment to editing. | Check Out & Edit confirms a clean same-repository switch and opens the verified passage. The PR sheet offers checkout when a switch or download is needed. | MD-REVIEW-PULL |
| Find a branch or return to an open review. | Filter long branch lists by keyboard and resume the last open PR after expanding Pull Requests. Clear Menu removes the saved number. | MD-GIT-TREE-NAVIGATION |
| Opening Assistant can shrink Files. | Preserve Files and the inspector’s previous width. Float Assistant when docking it would take too much room. | MD-INTERACTION-CONTINUITY |
| Evaluate native math. | A one-font sandbox prototype drew the valid examples, preserved separate source selection and fell back on damaged resources. No app dependency added. | MD-READ |
| Improve connector routing. | The deployment diagram now has zero crossing pairs, down from four. The [benchmark](mermaid-baseline.md) retains the remaining dense and review crossings. | MD-DIAGRAMS |
| Show the end-to-end author workflow. | Updated screen captures and the product film show checkout, edits, review, one push and a new PR. See the [native interaction review](native-review.md) and [verification record](verification.md). | MD-DISTRIBUTION |
| Tables, links and code are hard to edit. | Live tables align and support Tab from the first header, even in a new blank table. ⌘K edits inline link titles and destinations. Read, Live, Source and comparison share TypeScript and TSX colors. | MD-WRITE, MD-READ, MD-GIT-MIXED-RENDERING |
| Address comments across several documents. | Open the matching passage, apply a suggestion or write changes, review the saved changes together and push one commit per selected topic or one for the checked files. Working changes refresh across tabs even after a failed push. Reply, resolve and reopen GitHub discussions. | MD-REVIEW-PULL |
| Publish new and modified files together. | Review → Create Pull Request… creates a branch from the verified current tip, commits only checked Markdown files, pushes and opens a PR. The single-file proposal and already-pushed branch remain available. | MD-WRITE, MD-REVIEW-PULL |
| Create and revise Markdown directly. | Edit a local document in place. Live keeps underlined headings styled while typing and Tab skips generated closers. Start a project draft in Files and navigate unsaved headings in either writing mode. | MD-WRITE |
| Remember a passage without sending feedback. | Save a private comment. Old highlights stay available as saved passages in Comments. | MD-REVIEW-PRIVATE |
| Switch files without losing edits. | Use native project tabs and separate windows. Selecting a sibling while editing an unsaved draft keeps the draft open. | MD-OPEN, MD-BROWSE-DOCS, MD-WRITE |
| Use existing Finder favorites. | Open the system sidebar directly from the welcome screen or via ⌘O. Project stars stay separate. | MD-OPEN, MD-FILE-SHORTCUTS |
| Launch forces a file choice. | Start in the last accessible folder or show Locations. Open a file, folder or PR directly. | MD-OPEN, MD-PROJECT-README |
| The Documents block duplicates navigation and Git crowds out files. | One scrolling outline, a folder menu and a compact filter. Keep file selection separate from comparison checkmarks. | MD-GIT-TREE-NAVIGATION, MD-FILE-SHORTCUTS |
| Expanding Git sections can leave blank groups and repeated errors. | Load on demand, omit empty groups, provide inline status and explicit retry. | MD-GIT-TREE-NAVIGATION |
| The left pane mixes notes with navigation. | Keep Outline, Notes and Assistant on the right. Assistant includes change highlights. | MD-WINDOW-DESIGN, MD-INTERACTION-CONTINUITY |
| A PR should compare its branches even with local edits. | Pin both PR revisions and allow changing either side independently. | MD-GIT-BRANCH-REVIEW, MD-REVIEW-PULL |
| Raw Markdown is hard to scan. | Preserve source text while styling emphasis, strike and underline. | MD-GIT-MIXED-RENDERING |

## Before closing a task

1. Turn accepted feedback into a testable outcome in [acceptance.yaml](acceptance.yaml). Keep one entry for the work, even if it spans several views.
2. Update the reader guide in `docs/reader-guide.md` when the steps change. Record what passed and what is still unverified in [verification.md](verification.md).
3. Move completed work out of the active list. Keep any outstanding checks or follow-up ideas visible here.

## Connected review

- [x] Offer Explore and Ask Assistant directly beside eligible selections. Keep private highlighting distinct.
- [x] Share local passage lookup across selection, draft impact and Assistant suggestions. Show source evidence in the optional map. [Compare Apple-only approaches](apple-on-device.md) on Atlas, including incorrect answers.
- [ ] Measure multilingual retrieval and multi-file recheck accuracy on larger independent examples before relying on model-generated relationships.
- [x] Find local sources from a passage or draft. Check Atlas excerpts and review selected proposals in one sheet.
- [x] Recheck linked requests across files and compare against a recoverable previous visit.
- [x] Preview two pinned changes in isolation and distinguish combination-only effects from existing evidence.
- [ ] Evaluate [connected review](connected-review-concept.md#how-to-decide-whether-to-ship) with reviewers on unfamiliar changes. Use pinned local revisions for reproducible comparisons. Use authorized GitHub or provider sessions for behavior that requires a live service. Include assistive technology and the supported interface languages.
