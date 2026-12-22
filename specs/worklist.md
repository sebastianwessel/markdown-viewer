# Reader development

See the [first steps and release plan](first-steps.md) and [verification record](verification.md#first-steps-and-assistant-controls) for onboarding, optional tools, model choice and distribution checks.

Capture new feedback here while work is in progress. Use [GitHub Issues](https://github.com/sebastianwessel/markdown-viewer/issues) for the discussion and link the issue here when one exists. Keep private documents, branch names and logs out of public reports.

## High priority · Rendering quality and GitHub compatibility

Keep [cross-surface rendering](rendering-quality.md) alongside the release and interaction checks below. Re-run the corpus and compare [diagram geometry](mermaid-baseline.md) before changing any rendering dependency. Record remaining layout, accessibility, offline and fidelity gaps in the verification record.

## Local checks and remaining evidence

See [verification](verification.md) for results from all eight checks. Keep release and hardware checks open until observed.

- [x] Inspect the six-page large-text print PDF. Paper inspection was replaced by PDF review.
- [x] Recheck [math feasibility](math-evaluation.md) and selectable TeX. Defer typesetting until supported font loading and distribution notices are available.
- [x] Create and update a live two-file draft PR. Verify a rejected push and retry of the same commit. A signed-in, read-only account is still needed for a real authenticated denial.
- [x] Compare On This Mac and Codex on a public timeout and rollback diff. Both got the facts right. Only Codex returned linked references in this run.
- [x] Exercise all three tab preferences, detachment, dirty Quit and a pinned review beside a local save.
- [x] Exercise marked text, coordinated replacement, conflict recovery and large-file fallback.
- [ ] Repeat [interaction checks](native-review.md) on a second Mac with hardware IME, iCloud conflict, physical divider drags, Full Keyboard Access, VoiceOver and Increase Contrast. Include spoken file statuses.
- [x] Open a folder with a fresh sandbox grant, verify the local SVG and Mermaid diagram, save a byte-identical copy with Save As and recheck both images.
- [ ] Verify first Documents permission and Finder Space with the signed Store extension on a clean installation.

## Version 0.4.0 release checks

- [x] [Verify packaging and updater behavior](verification.md#version-040-test-installation) against the release ZIP, check the tap transition, validate release notes and reject invalid publication attempts offline.
- [x] Test a Homebrew installation, upgrade and clean reinstall with the published previous version and a local candidate. Test both public download routes against fixtures.
- [ ] After merge, check Pages, run **Test release** with **Unsigned** on main and verify the macOS warning, Quick Look, Shortcuts and existing reviews on a clean eligible Mac.
- [ ] When Apple Developer membership becomes available, configure the signing secrets described in `docs/releasing.md` and rehearse a notarized release.
- [ ] After **Publish release**, check both public download URLs, confirm the exact GitHub asset and checksum, install from a prior direct version and upgrade the separate Homebrew installation. Check live search access, social previews and the sitemap after deployment.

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
| Address comments across several documents. | Open the matching passage, apply a suggestion or write changes, review the saved diffs together and push the checked files in one commit. Working changes refresh across tabs even after a failed push. Reply, resolve and reopen GitHub discussions. | MD-REVIEW-PULL |
| Publish new and modified files together. | Review → Create Pull Request… creates a branch from the verified current tip, commits only checked Markdown files, pushes and opens a PR. The single-file proposal and already-pushed branch remain available. | MD-WRITE, MD-REVIEW-PULL |
| Create and revise Markdown directly. | Edit a local document in place. Live keeps underlined headings styled while typing and Tab skips generated closers. Start a project draft in Files and navigate unsaved headings in either writing mode. | MD-WRITE |
| Remember a passage without sending feedback. | Highlight Privately opens Notes at the saved entry. Convert it to a review request only when needed. | MD-REVIEW-PRIVATE |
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

- [x] Offer Related Passages and Ask Assistant directly beside eligible selections.
- [x] Share local passage lookup across selection, draft impact and Assistant suggestions. Show source evidence in the optional map. [Compare Apple-only approaches](apple-on-device.md) on Atlas, including incorrect answers.
- [ ] Measure multilingual retrieval and multi-file recheck accuracy on larger independent examples before relying on model-generated relationships.
- [x] Find local sources from a passage or draft. Check Atlas excerpts and review selected proposals in one sheet.
- [x] Recheck linked requests across files and compare against a recoverable previous visit.
- [x] Preview two pinned changes in isolation and distinguish combination-only effects from existing evidence.
- [ ] Repeat [the pilot](connected-review-concept.md#how-to-decide-whether-to-ship) with independent reviewers, real parallel GitHub requests and explicitly approved provider sessions. Test all nine spoken-language workflows with assistive technology and larger projects.
