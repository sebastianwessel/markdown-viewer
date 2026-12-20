# Verification

The native refactor was exercised on arm64 macOS 27.2.1 (26B131), using Xcode 27.2 (27B52). The application and Quick Look extension target macOS 14. Use the same `Examples/Field-Notes.md` and adjacent Assets directory to repeat the checks.

## Git review, assistant and social previews, December 20, 2026

**MD-REVIEW-PULL and MD-REVIEW-SUMMARY.** Opened the packaged direct reader in German with a temporary repository containing Deployment.md and Support.md. Used ⇧⌘D and the comparison footer, which offered the pull request command next to the branches. Switching to main changed the file count from one working edit to two committed changes. The inspector displayed the exact 30 seconds → 90 seconds transition. In Branch overview, Apple Intelligence correctly described the timeout, the change in rollback threshold from 2% to 5%, and the additional team notification. Following Support.md selected it in Files and opened the paired text. Both summaries survived the file switch. The working edit remained unchanged.

**MD-REVIEW-ASSISTANT and MD-REVIEW-LOCAL-CHAT.** On the same Mac, Summarize File Changes opened a prepared German question for the remembered Codex provider in Git diff context. Switching to Summary and back preserved the draft. No external question was sent. Tests cover local submission, incomplete context, permission boundaries, citations, stale drafts, Markdown lists, code, passive links and raw preview. Focused TextKit checks included light and dark chat at 316 pt and a German inspector at 180 pt. At compact widths, the three inspector tabs use labeled symbols. The file sidebar was checked at 205 and 295 pt.

**Security and reliability review.** Inspected document, image, checkpoint, Git, GitHub CLI, assistant and update boundaries. Tested descriptor and size limits, symlink replacement and note isolation, disabled Git replacement objects and transports, stale PR identity, bounded CLI responses, cancellation and pending-review failure handling. Local tests use GitHub fixtures. No live review submission, production release download or Finder extension invocation was performed. Host checks on image requests and redirects do not validate DNS results. The direct archive remains ad-hoc signed. This review does not certify third-party services or the absence of other issues.

**Checks.** Direct XCTest reported 419 passes, four skips and no failures. First-party line coverage was 19,846 of 23,683 (83.80%). The App Store selection reported 201 passes, one skip and no failures. Both production builds, the direct ZIP test, signatures, sandbox rehearsal checks, 42 localization files, website and workflow checks passed. SwiftPM used the pinned checkout and a writable local module cache. The test process and launch script could not access WindowServer. The manual packaged-reader checks above used the desktop separately. Skipped automation covers two GitHub sheets, a comment popover and the open-sheet shortcut test.

**Sharing.** The home, guide and privacy pages each include canonical URLs, Open Graph metadata and X large-image cards with their own 1200 × 630 JPEG. Local checks retrieved the pages and images using LinkedIn, X and Facebook crawler user agents without JavaScript. Production crawlers and platform caches require a Pages deployment from main.

## Narrated review film, December 20, 2026

Captured the reader window in an English recording build using a temporary Git repository and a sample `Rollout.md`. Apple Intelligence answered the rollback question on the Mac. The recording follows Show Changes, Summary, Show and the first checked highlight. Editing shortened waits and added camera moves, pointer emphasis and English narration synthesized locally with Kokoro-82M (`af_heart`).

FFmpeg decoded the complete 49-second H.264/AAC file (1,470 frames at 1920 × 1080). A local HTTP server with byte-range support served the site for Playwright checks at 1440 × 900, 768 × 1024, 390 × 844, 320 × 640 and 844 × 390. The player waited for a click before requesting the MP4. Checks covered playback, seeking to a caption, Escape, focus restoration and reopening. The guide opened the transcript from its fragment. With JavaScript disabled the visible link pointed directly to the MP4. These checks cover local playback ahead of the Pages deployment.

## Apple Intelligence, Shortcuts and Writing Tools, December 20, 2026

**MD-REVIEW-LOCAL-CHAT**. The packaged sandboxed reader opened `Examples/Field-Notes.md` on a German-language Mac. With **Auf diesem Mac** selected, Apple's model identified Ridge as the route in the Swift sample. The reader displayed a numbered citation, scrolled to the code block and highlighted the exact assignment. A follow-up about duration returned 90 minutes with a single-bracket citation. A regression test reproduces this spelling and verifies that repeated or invented excerpts, examples in code and Markdown link labels cannot generate navigation targets.

In the rebuilt app the preview contained the expected question and Swift sample. The live model recalled the nickname Nordlicht from the first turn and answered 90 minutes in the next. Some replies omitted usable citations. After New Chat, an explicit request for the exact walkingMinutes line produced a numbered reference. The SHA-256 digest of the sample was unchanged.

The restricted command-line process reported an available system model with zero context capacity and failed to generate an answer. The reader now detects that combination when the SDK exposes the capacity. A repeat probe returned unavailable. Tests cover draft recovery, cancellation, preview equality, context limits, per-provider history, unavailable saved providers, rescanning and the sandboxed clipboard fallback. No external assistant received the sample.

**MD-APPLE-SHORTCUTS**. The packaging check extracted all three actions and verified English and German titles in both bundles. Tests called the actual intent entry points and exercised routing to the active reader, compact chat, blank and changed selections, no document, unsent drafts and a simulated Always Allow setting. Saving a shortcut, confirming system indexing and running it by name with Siri still need manual verification.

**MD-WRITING-TOOLS**. The chat question's context menu offered Schreibtools anzeigen and Korrekturlesen. Tests cover selectable read-only pages, plain-text results and the save and dismissal controls during an inline comment rewrite. Accepting and rejecting a system rewrite in a live comment remain manual checks.

The direct suite ran 394 tests with 391 passing, three desktop-only skips and 84.28% first-party line coverage. The sandboxed selection ran 187 tests with 186 passing and one desktop-only skip. The headless runner could not present the GitHub submission sheet, formatted-comment editor or Shortcuts sheet test. The sandboxed selection included only the last of these. No tests failed.

## Compact toolbar and product tour, December 19, 2026

Native captures of the Atlas example checked the toolbar at 520, 650, 695, 779, 780, 940 and 1160 points in English and German. The mode picker retained its icon and localized tooltip below 780 points and regained its label above the threshold. At 695 points both Add Comment and Ask Assistant remained visible. At 520 points with sidebars collapsed, the system overflow menu exposed More and all four document actions. The updated website uses 13 full-window captures. The chat examples replay a recorded Atlas conversation.

The regular suite passed 369 tests with two desktop-only skips, no failures and 83.31% first-party line coverage. The rebuilt sandbox variant passed 164 selected tests including the new toolbar cases. Both packages passed signature and channel checks. The ZIP digest matched the locally generated 1.0.0 cask. Toolbar tests covered compact and full labels, different symbols, appearance choices, switching documents, deleted originals and metadata availability. A logged-in desktop still needs to exercise the pointer and keyboard with a real sharing destination and external editor. No files were shared during the checks.

## Version 1.0 release rehearsal, December 19, 2026

The regular app and Quick Look extension reported 1.0.0. The archive passed signature and ZIP integrity checks. The regular suite passed 368 tests with 84.06% first-party line coverage. Two tests require a logged-in desktop to present a GitHub submission sheet and edit a formatted comment. The sandboxed build passed its packaging checks and 158 selected tests. Workflow lint, changed-line Swift formatting, localization and documentation checks passed.

The published 0.3.0 ZIP matched GitHub’s digest, the checksum file and the project cask. Homebrew loaded the current cask and a 1.0.0 candidate generated from the local rehearsal. Offline checks rejected malformed versions, downgrades and an archive with a different embedded version. Simulated GitHub responses exercised the release notes and the separate cask update branch. No release was published during the rehearsal.

Browser checks covered the landing page, user guide and privacy page at eleven widths from 320 to 1440 pixels. The AI chat links, inline screenshot zoom, ten-scene tour, guide search and links into collapsed installation instructions worked locally. After merge, check the deployed Pages site and install from the project tap on a clean Mac. After publication, verify the release digest and test upgrades from 0.3.0 through both the app and Homebrew on separate installs. Gatekeeper behavior for a downloaded archive remains a manual check.

## Sharing across documents, December 19, 2026

**MD-REVIEW-ASSISTANT** now uses one choice per provider across all documents. This replaces the file-specific behavior in the earlier conversation check below. In a separate packaged reader with isolated preferences, the German lock menu opened on Ask. Never Allow disabled Send with an editable draft. Returning to Ask retained the draft and restored Send. No live prompt was sent during this check. The two updated website screenshots replay the earlier Atlas exchange in the current native controls.

Local tests covered the first approval, cancellation with the checkbox selected, separate providers, a different file, multiple windows, blocking Return, an outstanding sheet, cancellation during provider startup and rejection of late replies. The English and German sheets were checked for button sizing and keyboard behavior. A temporary Git repository reproduced a wrong-pane selection. Revealing a Previous comment now selects the intended quote for Chat even when Current has keyboard focus or the context had been changed. The prompt excluded the saved comment.

The direct suite ran 370 tests with 368 passes, two desktop-only skips and no failures. The skipped tests cover GitHub submission and formatted comment editing. First-party line coverage was 84.06%. Both packages built, the direct signature and ZIP passed, and the sandbox rehearsal passed its package checks and 158 selected tests. Live provider responses under the new permission policy, VoiceOver speech and minimum-OS behavior remain unverified.

## Assistant conversations, December 19, 2026

**MD-REVIEW-ASSISTANT** passed the focused assistant and outline checks. On wide windows Chat shared the inspector with Outline and Summary. Compact windows used a modeless panel. Toolbar and menu reused the conversation and navigation closed it. A long document test followed numbered links without changing the user’s selection. TextKit and Git tests covered formatted quotations, ambiguous or invalid ranges, revision identity and scrolling. Local tests covered discovery, provider and source changes, snapshot replacement, preview fidelity, bounded follow-ups, cancellation, late replies and failure recovery. The restricted command-line test could detect both signed providers but could not start the Codex app server. Failure fixtures cover access, sign-in, network, usage and unsupported options without displaying diagnostic text.

For the authorized live test, a separately identified copy of the packaged direct reader ran on the German macOS desktop with isolated preferences. The copy omitted Quick Look and file type registration. The signed Codex tool bundled with ChatGPT answered the two questions in the Atlas walkthrough in the reader guide. It found the 2% threshold for five minutes, recalled Amber from the first question and listed only the two unfinished verification tasks. The file stayed byte-for-byte identical. The transcript cleared on New Chat and the provider persisted across launches.

The first desktop check exposed a reply after Escape on the consent sheet. In the corrected build, Escape and the Cancel button each preserved the draft and the next attempt required fresh approval. Explicit approval sent the first question and Return sent the follow-up without another dialog. The heading and both bullets appeared formatted.

In the docked build, checking Remember and pressing Escape left the next confirmation unchecked. After explicit approval, Codex cited the rollback sentence. Its second answer marked both open tasks. Clicking [2] moved the active underline to Compare the first ten results. Closing and reopening Chat cleared the exchange, retained permission and let a third question about the existing endpoint go through without a sheet. Revoking permission restored confirmation and Cancel left the question unsent. The light and dark site captures replay the live conversation and matching source quotes in native controls with the third question shown as a draft.

**MD-REVIEW** tests exercised the Notes sidebar trash buttons at 205 points, including a different selected row, disabled controls and stale identity checks. Light and dark captures show the buttons on open and resolved notes. Deletion retains the existing confirmation step and has no Undo action.

The final local direct run executed 365 tests with 363 passes, two unrelated desktop skips and zero failures. The skipped tests exercise the mounted GitHub submission sheet and formatted-selection comment editor. First-party Swift line coverage was 83.18%. The sandbox rehearsal passed 158 selected tests including the local copy path. The initial comparison test expected a Git snapshot in both builds. The corrected test checks the direct reader’s revision links and verifies the sandbox cannot acquire Git context. Changed-line formatting, website and workflow validation, both package builds, direct signature and ZIP integrity, sandbox identities, entitlements and manifests passed. Live Claude responses, VoiceOver speech and minimum-OS behavior remain unverified.

## Dependency refresh, December 19, 2026

Compared all four pending Dependabot upgrades with the pinned checkout and Pages actions. Checked the artifact actions and Node runtimes. Verified the pinned actionlint archive against the official SHA-256 digest. The release guard accepted lightweight and annotated version tags and rejected a branch dispatch, malformed tag, mismatched commit and a revision outside main.

MermaidKit 2.13.0 resolved to `d1e6de6d30728d1b829ccac836bf1abd2f6359e1`. Its license matched the copy shipped in both bundles. Using the locked revision, the local direct suite passed 314 tests with two graphical-session skips and 82.07% first-party line coverage. The offline configuration passed 130 focused tests. Both builds, archive validation and signed entitlement checks passed.

## Reading continuity and distribution, December 19, 2026

The final local direct run with Swift 6.4.4 executed 316 tests on Apple silicon. 314 passed, two mounted AppKit cases required a graphical session and none failed. The combined profile covered 16,973 of 20,681 first-party lines (82.07%). The skipped tests cover editing a formatted comment and confirming a GitHub draft. Controlled responses exercised provider consent and failure paths without a live AI request or review post.

- **MD-READING-CONTINUITY** covers repeated headings, selection-based search, navigation in lists, summary progress and clearing history in multiple windows. Tests also cover retaining selections across comparison modes, annotating deleted files and rejecting stale feedback.
- **MD-DISTRIBUTION** passed the separate direct and store package builds, deep signature and archive checks and inspection of the signed sandbox entitlements and manifests. The store configuration passed 130 focused tests. On a German desktop, the sandbox build opened its chooser, displayed a Markdown fixture, suggested folder access and populated the same window’s file tree after explicit selection. The assistant offered only a local prompt and enabled copying after typing a question. Help listed the privacy policy and problem report separately.
- Remote-image tests cover offline placeholders, request reuse, image bounds and inaccessible files. Git inspection tests cover timeout, cancellation and output limits. Changed-line formatting, localization, workflow YAML, documentation links, site validation and the project scenarios passed.
- Browser checks at 320, 375, 1200, 1280 and 1440 pixels exercised screenshot enlargement and return without navigation, zoom, panning, keyboard focus, a paused tour, mobile navigation, the privacy page and no-script fallbacks.

Outstanding checks include Finder registration on a clean Mac, VoiceOver speech, minimum-OS behavior, production signing, validation of a distribution archive and TestFlight. The GitHub archive remains ad hoc. Earlier entries below describe prior builds and their results.

## Guided commenting, December 19, 2026

The final local XCTest run executed 250 cases across the helper, renderer and application. 248 passed, two required a graphical session and none failed. The merged profile covered 14,937 of 17,718 first-party Swift lines (84.30%). The Apple silicon release build, deep signature verification, archive integrity check, changed-line Swift formatting, resource validation, site checks and workflow checks passed. Both localizations of the three new string tables were compared with the packaged resources.

| Scenario | Observed result |
|---|---|
| MD-REVIEW-CONTEXT | In the German desktop app, dragged across “new installer” and used Comment. The editor focused the private input with the correct excerpt. Switched to Question, saved with ⌘Return and confirmed Files stayed visible. Reopened the margin marker, edited the question, clicked outside, chose Keep Editing and saved the changed text. Resolved and reopened it from Notes, verifying marker removal and restoration. Tested deletion from Notes and the passage editor, including cancellation. The temporary Markdown file retained its original contents. |
| MD-REVIEW-COMMENT-MODES | An initial toolbar label was blank in a mounted test and truncated on the desktop after the first fix. The final visible German label read “Lesen”. Choosing Ask Questions opened Notes, then dragging selected a focused Question editor. Dragging first and choosing Request Changes started a draft on the existing selection. Keyboard selection and Find left the editor closed. Saved a two-line Private Note during a change review. The next drag defaulted to Change. Done restored Files. |
| Navigation and safety | Automated tests opened a changed file during Git discovery from a clean document and retained comparison on Done. Verified independent windows, manual sidebar choice, duplicate agent rejection, cancellation, stale ranges and a reused comparison pane. A disconnected selection exposed a toolbar mismatch in the walkthrough. A final regression test verified the menu, toolbar and contextual actions reject that selection together. |

The shell skipped the mounted comment and GitHub sheet tests. The desktop walkthrough exercised the comment flow separately. Live GitHub posting, a live external agent exchange, VoiceOver narration and a complete appearance and window-size sweep remain unverified in this pass. The local selection-origin workflow scenario was exercised through the desktop checks above. Static package validation also passed.

## Native review and handoff, December 19, 2026

The final local coverage run executed 232 XCTest cases across the helper, renderer and application. 230 passed and two desktop-only tests were skipped. The merged profile covered 13,707 of 16,355 first-party Swift lines (83.81%), including the helper. Swift compilation, changed-line formatting, website and workflow validation, the English and German resource checks, and packaging passed. The arm64 archive passed ZIP integrity checks. The application, Quick Look extension and helper passed signature verification.

| Scenario | Observed result |
|---|---|
| Capture and prepare | Used a temporary Git repository in the German desktop app. Selected a sentence in the current revision, opened the composer with ⇧⌘M, checked the private default, saved a change request and exported Markdown. The file contained the exact quote, heading and source line. Automated checks also covered the previous revision, linked request filtering, changed privacy and conflicting updates. |
| Check changes | Changed retention from 7 to 30 days and changed a link target elsewhere. The handoff comparison showed 7 and 30, independently of the 14-day Git base. The other edit remained visible. Resolving the first and flagging the link left only the link in the follow-up. An offscreen geometry test checked parallel excerpt positions and the stacked 520-point layout. |
| Return and resume | Reproduced a disabled Review menu and an outdated working copy after closing sheets. After the fix, the menu reactivated and the comparison showed the current text. Reopened an earlier test snapshot without evidence fingerprints. The repaired build requested fresh verification. The final refresh refinement also passed automated checks for reloading changed source. |
| Replies and decisions | Imported a JSON reply created by the packaged helper. The answer remained explicitly unverified. Confirmed both decisions, reopened the sheet and checked persistence. Created a proposed decision record using the native save dialog and checked its contents. Deleting the temporary review retained its original note. |
| Agent and GitHub | The packaged helper negotiated MCP, listed both tools and rejected an outside-root document and an unshared request ID. Automated tests exercised local request and response transport, timeouts, cancellation and scoped feedback. Controlled GitHub responses covered revision checks, summary opt-in, pending reviews and uncertain delivery. No live review was created. |

The shell could not access WindowServer for the packaged launch check, the CLI-to-desktop launch or the mounted comment and GitHub sheet tests. The desktop walkthrough used the packaged app through the separate graphical session. Full round trips with Claude Code, Codex or OpenCode and a live authenticated GitHub pull request remain unverified. The final refresh and wording adjustments were tested by the build and automated suite after the walkthrough.

## Reader, website and update delivery, December 19, 2026

The local coverage run passed 98 rendering tests and 75 app tests. One comment-sheet test required a logged-in desktop and was skipped. First-party line coverage reached 10,097 of 11,983 lines (84.26%). The packaged arm64 app passed strict recursive signature verification and the archive passed ZIP integrity checks. The local process lacked WindowServer access for the packaged launch check.

The release tests use controlled responses for version selection, asset validation and download integrity. They do not prove installation from a live release. Report tests intercept the browser handoff and post no issues. Review fixes included aligning tag validation with packaging, deferring update prompts while a sheet is active, and keeping one copyable code block for a fence-only edit.

Ten new captures show the native reader in light and dark appearances. Local browser checks exercised eight interactive previews, seven tour scenes and the guide at widths from 320 to 1,280 pixels. The workflow checker validated the structure of 28 acceptance scenarios.

## Repository readiness, December 19, 2026

The integrated local suites executed 136 tests: 135 passed, none failed, and one AppKit sheet test was skipped because the terminal lacked a logged-in desktop. An independent coverage-instrumented run reported 8,448 of 10,047 first-party Swift executable lines (84.08%), including the app and Finder preview objects and excluding tests, dependencies and vendored code. The 80% CI gate rejects missing source mappings. The workflow checker, localization lint, shell syntax and ad-hoc-signed release archive also passed locally.

Remote HTTPS image downloads now use an ephemeral session, a transfer-size cap and timeouts; tests cover response acceptance. This earlier build did not bound raster dimensions. The current reader checks frame metadata before decoding. Direct builds still contact remote image hosts. Review identified other production risks: comparison rendering runs on the main actor, Git scans scale with repository content, and large documents can still consume substantial memory. The later Git inspection changes bound command output and interrupt cancelled comparisons. AppKit concurrency warnings and Swift 5 language mode remain; existing Swift formatting debt is not subject to a full-repository gate. Developer ID signing, notarization, desktop-only sheet behavior and large-repository performance remain unverified. These results do not establish enterprise readiness.

## Integrated interaction and state audit, December 19, 2026

Six independently assigned implementation areas and an additional integration review covered comparison presentation, rendering, Git snapshot consistency, document navigation, sidebars and command placement. The placement and frequency matrix in [design.md](design.md) defines each command's owner, context and expected visibility.

| Area | Evidence from the final implementation |
| --- | --- |
| Missing comparison pane | A composited native window capture reproduced the apparent blank earlier pane: an opaque custom drawing surface painted beyond its own bounds despite positive sibling frames. Explicit clipping and stable mounted comparison views fixed the problem; the header resize regression was corrected separately. Dark and light offscreen captures and the final logged-in German dark-appearance window showed both full revisions, the header, and the red/green/blue connector geometry. |
| Live sidebar and review | In a disposable repository, selecting a changed document displayed its earlier and current revisions. Hiding/reopening Files preserved the selection and comparison; the leading toolbar contained the sidebar toggle and Back/Forward. Switching the baseline from last commit to main cleared stale badges, showed loading, then updated the tree and displayed a no-changes message for an unchanged branch snapshot. Added, modified, renamed and removed files appeared in the same hierarchy. Selecting a removed file displayed its earlier content, an explicit absence notice in the current pane, an earlier-version outline, and disabled Editor and Share. Switching to inline kept the earlier outline. An earlier desktop pass also exercised raw/rendered switching, changed-files scope, Back, and version-specific frontmatter. |
| Rendering and scrolling | Fenced-code replacements highlight changed lines and tokens rather than treating every line as new. Tests cover ambiguous block alignment, wrapped ranges, EOF, CRLF, repeated headings, and Unicode. Native layout/scroll tests verified both pane widths, clipping, and scroll-anchor preservation after text-size changes. |
| Git, navigation and actions | Tests with real Git repositories covered resolved comparison commits, actual working-copy bytes, branch merge bases, additions, removals, renames, case-only paths, and sparse or assume-unchanged entries. Navigation tests exercised the same logical file through macOS path aliases, clean-file transition, history, sidebar intent and stale request rejection. Tests verified action eligibility, read-only snapshot annotations, stale selection protection, preference synchronization, and invalid UTF-8 recovery. |
| Remaining checks | VoiceOver speech, keyboard-only discovery and Find immediately after tree selection, toolbar overflow on a narrow live window, Finder's installed Quick Look dispatch, a real selected external editor, actual share delivery and macOS 14 hardware remain manual checks. Large-repository scan performance has not been benchmarked. Working-tree file statuses are observed sequentially, not as one atomic filesystem snapshot. Historical images are still resolved where possible against local assets. |

Final Swift verification: 134 tests executed across renderer (79) and application (55) suites; 133 passed, zero failures, and one comment-sheet test skipped because its AppKit sheet requires a logged-in desktop. The final graphical check used an isolated signed QA bundle compiled from the same source; it did not replace the installed app or modify the user's repositories. The Apple Silicon release archive (4,567,882 bytes) passed strict recursive code-signature verification and ZIP integrity validation. The workflow checker validates 22 scenarios, and all ten localization files passed plist validation.

## Visual side-by-side comparison, December 19, 2026

| Area | Observed result |
| --- | --- |
| Default and layout | A native Git fixture opened in rendered side-by-side mode. Both snapshots retained their own text; the previous and current panes were equal in width with a 44 pt middle gutter. Switching to inline removed the gutter, and switching rendering independently retained the layout. |
| Connection geometry | A real rendered fixture with one removal, one replacement and one insertion produced three ribbons in that order. The empty endpoints measured 3 pt, and the replacement endpoint matched its native TextKit line bounds. Narrower columns increased a wrapped insertion's ribbon height. Scrolling one snapshot beyond the changes tapered the earlier endpoint at the viewport edge; scrolling both beyond the changes removed all ribbons. Hit testing selected the intended replacement. An additional renderer test verified wrapped multiline ranges, Unicode, invalid ranges, EOF and an empty document. |
| Appearance and detail | Offscreen native bitmaps showed distinct red, blue and green bands in light and dark appearance, including the red/green edges of the selected replacement and the two tapered anchors. Tests verified stronger highlighting on changed words than unchanged words inside replacements in both rendered and raw views. |

The full Swift suites executed 102 tests (101 passed, one desktop-only comment sheet test skipped), and 21 acceptance scenarios and all ten localization files passed validation. The workflow recorded actual span geometry and scrolling rather than a mere count of edit records. The signed Apple Silicon archive (4,493,294 bytes) passed strict recursive signature and ZIP integrity checks. A static independent review found no release blockers. Full logged-in desktop appearance and interactive review remain manual checks; the shell launch probe cannot access WindowServer.

## Independent comparison modes and sidebar footer, December 19, 2026

| Area | Observed result |
| --- | --- |
| Compact controls | A native component probe measured the icon groups, count and three actions within 288 pt at 29 pt height. Footer tests measured 56 pt height at sidebar widths of 205, 260 and 340 pt, checked the Notes tab and local/remote ref selection, and verified the menu alternative. The logged-in German dark-appearance QA build showed the branch and baseline at the bottom of Files and the two icon groups in the upper document row. |
| Comparison | Live desktop exercise displayed both formatted snapshots with red/green gutter marks, including a small insertion anchor on the earlier side, then switched to raw Markdown without changing the split layout and returned to raw inline comparison. Native integration tests checked all four combinations, equal pane widths, matching heading positions, scroll synchronization in both directions, mode persistence across files and untouched Markdown bytes. Raw snapshot tests retained exact CRLF and Unicode source. |
| Scrolling | In the desktop QA build, the initial large scroll could overshoot on the other side while TextKit estimated layout; reversing direction aligned the repeated headings. The final implementation establishes both complete text geometries before linking and includes matching headings as landmarks. The updated automated integration test passed; the final scroll refinement has not yet been rechecked on the logged-in desktop. Exact pixel alignment is not guaranteed for unequal content, images or wrapping. |
| Breadcrumb | Live QA exposed a visually blank NSPathControl despite its accessibility tree reporting every component. Replaced it with native folder text buttons, the visible filename and an ancestor overflow menu. The final offscreen dark-appearance bitmap showed `Documentation › guides › Release.md` with legible complete names. Tests measured wide/narrow row geometry, dispatched the folder action and checked the overflow control at 180 pt. The final breadcrumb has not been rechecked on the logged-in desktop. |

On macOS 27.2.1 with the Xcode 27.3 SDK, the final Swift suites passed 98 tests and skipped one desktop-only comment sheet test; 20 workflow scenarios, the project skill structure check, and all ten localization files passed. The release script produced the 4,476,405-byte Apple Silicon archive; strict recursive signature and ZIP integrity checks passed. The shell launch probe requires WindowServer; desktop review used an isolated signed QA bundle. Live light appearance, final compact-window visual checks, VoiceOver speech and Finder preview dispatch remain manual checks.

## Three-pane navigation and review, December 19, 2026

| Area | Observed result |
| --- | --- |
| Native layout | Offscreen AppKit measurements at 1200 and 940 pt gave a 205 pt files pane, an 815 or 555 pt reader respectively, and a 180 pt outline. At the 520 pt minimum, the reader had 315 pt with Files visible and Outline collapsed, and 520 pt with both hidden. The path control followed the reading width minus 24 pt. The desktop dark-appearance German window showed the complete nested path, legible selected file, toolbar actions and trailing outline. |
| Review tree | A live desktop test in a disposable repository opened an edited Markdown file from All files and displayed its local comparison. Selecting `main` as the comparison baseline marked committed additions, changes and removals in their folders. Changed files retained that hierarchy and excluded the unchanged README. Selecting an added document opened its comparison and kept `main` as the baseline. |
| Comparison context | The desktop displayed the reviewed branch and abbreviated commit, the selected baseline branch and the common commit. Tests exercised the version context at compact widths, a missing comparison target and local/remote ref selection. |
| Outline | The native toolbar toggle independently hid and restored the trailing outline while retaining the files tree and comparison. Integration tests navigated repeated headings and restored their positions through Back and Forward. |

On macOS 27.2.1 with the Xcode 27.3 SDK, the Swift suites passed 92 tests, skipped one desktop comment-sheet test and had no failures. The workflow checker validated 19 scenarios; all six localization files passed `plutil` validation. The release build created the Apple Silicon archive (4,415,705 bytes); strict recursive code-signature verification and ZIP integrity checks passed. The desktop exercise used an isolated signed QA bundle built from the same production sources. The shell launch probe requires WindowServer; live light-appearance and minimum-width visual checks, VoiceOver speech and Finder preview dispatch remain manual checks.

## Branch review, December 14, 2026

| Area | Observed result |
| --- | --- |
| Comparison | A real repository diverged from `main`. Review used the shared commit and the checked-out commit. It excluded target-only edits, staged edits, and unstaged edits. Selecting the remote-tracking ref produced the same result. An unknown target and unrelated history produced distinct errors. |
| Navigation | An AppKit integration test selected the branch through its native menu action, turned on the Changed files filter, and opened a committed document missing from the working tree. Back preserved the selected target. Since the last commit returned to working-tree edits. The backend fixture covered additions, renames and deletions and checked that working copies and index bytes were unchanged. |
| Layout | Offscreen AppKit checks exercised the branch picker in English and German from 235 to 720 pt with a long target. Both menus remained reachable, and native menu selection dispatched the correct ref when local and remote labels coincided. |

The Swift suites passed 85 tests and skipped one comment-sheet test in the restricted terminal. The workflow checker validated 18 scenarios and both localization tables passed validation. The Apple Silicon bundle passed strict signature verification, and its ZIP passed the archive integrity check. Branch-review UI checks used AppKit windows offscreen. The packaged launch check requires a logged-in WindowServer session, which the terminal could not access.

## Native window design, December 14, 2026

| Area | Observed result |
| --- | --- |
| Window toolbar | In a 940 pt German window in dark appearance, the document path and all five document commands were visible with a long repository name. The editor menu, native Share sheet and Document Properties popover opened from their toolbar icons. The Share sheet identified the active Markdown file. |
| Sidebar | The same window showed the Files, Outline and Notes choices at equal widths. The selected filename was legible with focus in the reader. Offscreen checks exercised the changed-file filter and selection of a deleted document. |
| Review | The desktop displayed added text underlined and removed text struck through. The change list appeared in a popover. Toggling Changes again returned to reading. Offscreen AppKit checks exercised English and German at 940, 720 and 520 pt in light and dark appearance. Review controls fit at every width, the compact menu opened Markdown and Previous, and leaving review restored the selection. |

The Swift suites passed 81 tests and skipped one comment-sheet test in the restricted shell. The workflow checker validated 17 scenarios. The Apple Silicon app passed strict signature verification, and the archive passed the ZIP integrity check. Live visual checks covered the regular-width dark window. Light appearance and compact widths were checked offscreen.

## Native Git review and toolbar, December 14, 2026

| Area | Observed result |
| --- | --- |
| Document toolbar | At the default 940 pt window width with German labels and a long repository name, the toolbar displayed Open in Editor, its editor chooser, Share, and Document properties. The initial layout overflowed these controls. Rebalancing toolbar priorities and truncating long breadcrumb paths kept the new actions visible. The installed-editor menu displayed TextEdit, Visual Studio Code, Xcode, and Zed. The native share sheet identified the active Markdown file. |
| Document properties | The reading column began with the document title. The header popover displayed nested tags, a mapping with typed values, and a multiline value after disclosure. In Changes, the metadata change list item opened the popover and its Before selector switched snapshots. The renderer regression exercised body source mapping with detached metadata. |
| Git comparison | The desktop fixture contained both staged and unstaged edits. Inline showed removed wording struck through and added wording underlined. Source displayed both Git hunks. Before and Current displayed their corresponding rendered versions. The Files filter listed added, deleted, renamed and untracked Markdown paths. Selecting the deleted file opened its former body in review. |
| Reading state | A native integration test captured a selected passage, compared two Git snapshots, checked added and removed text, and verified the selection and file bytes after leaving Changes. Another check confirmed repository-defined clean filters stayed disabled and the Git index bytes were preserved. Linked worktree, absent first commit, odd filenames, deleted directories, and non-Git cases passed. |

The full suite passed 79 tests and skipped one comment-sheet test in the restricted terminal. The workflow checker validated 16 scenarios. The release script produced and verified the signed Apple Silicon archive. The logged-in desktop verification used isolated signed app copies built from the same source. The terminal Launch Services probe requires access to WindowServer. Finder Quick Look dispatch and opening the document in a chosen editor remain desktop checks.

## Documentation browsing, review and printing, December 13, 2026

| Area | Observed result |
| --- | --- |
| Document spacing | At 16 pt in dark appearance, Release Guide has 16 pt of visible page space from checklist to code and from code to table. The code baselines are 20 pt apart and the table header has equal padding above and below. The visible gaps scale to 14 and 24 pt at those reading sizes. |
| Document properties | The reader displays a collapsed disclosure and Quick Look displays it expanded. Native tests exercise nested maps and lists, folded and literal values, CRLF and Unicode source offsets. The desktop disclosure showed a nested flow mapping, a sequence of mappings and a two-line literal value. Existing sample comments resolved after the metadata changed. |
| Review | The toolbar now labels the comment action explicitly. Marker tests cover overlapping ranges, narrow layouts, accessibility and moving markers as the document scrolls. A native window probe loaded the correct saved comment and selected its passage when navigating Back and Forward between files. |
| Documentation navigation | A native window test opened a Markdown link with an encoded filename and Unicode heading fragment in the current window. Back restored the previous content offset and Forward restored the target file. Following a directory link opened its index and cleared the old Forward branch. A separate probe selected a nested file in the asynchronous outline and checked Git root inference, explicit folder roots, and current print and sharing targets. |
| Print | The native print operation saved a PDF without moving the on-screen selection. Letter and A5 test PDFs held 11 and 14 pages with all 42 section headings once in source order. The checks found late-page code, table cells, disclosure text, diagram labels and footnotes. Neither PDF contained the Markdown fence delimiters. |

On the desktop, the signed QA copy showed the Files, Contents and Annotations tabs, selected a nested file, and followed its relative Markdown link. Back and Forward changed the current file without opening another window. Clicking the Docs breadcrumb returned to Files and selected that folder. The Open Folder chooser opened with the expected folder-selection action. The comment shortcut focused a multiline sheet, Save wrote the comment next to the test document, and the margin marker reopened the full text after returning to the document. Print preview reported three pages with the native PDF controls. The Share sheet showed the expected original filename after switching between documents, with Mail and AirDrop available.

The Swift suite passed 67 tests with one desktop sheet test skipped in the restricted shell. The desktop exercise separately verified comment creation, persistence and marker navigation. The workflow check validated 15 scenarios. The release script produced the signed app and verified the extracted archive and Quick Look signature. The shell's launch probe requires WindowServer access. The desktop check used a copy of the release executables with a separate bundle identifier. Finder's installed-provider dispatch and physical printer output remain manual checks.

## Media, Markdown and layout, December 9, 2026

| Scenario | Observations from the native reader |
| --- | --- |
| MD-INSPECT | Before the change the 204 × 355 pt route diagram stayed at 1× even in a window that could display it at 2×. The new inspector centered it at 1.515×, 1.994× and 0.980× in 800 × 600, 980 × 770 and 350 × 410 pt windows. The 1000 × 300 pt image fitted at 0.80×, 0.98× and 0.35×. |
| MD-READ and MD-REVIEW | An offscreen reader displayed checked and unchecked task states, distinct Swift syntax colors, a hard break and strikethrough. Literal and escaped markers remained intact. Selections in repeated and Unicode code mapped to the correct UTF-16 source ranges in both LF and CRLF documents. The selected passage and its review highlight survived a change from light to dark appearance and from 16 to 24 pt. |
| MD-DIAGRAMS | On the 8-node, 12-edge review fixture in `FlowchartLayoutTests`, regular spacing produced 13 crossings and one connector under a label. The selected spacing produced one crossing and no reported geometry defects. PDFKit found all eight node labels and three edge captions. A separate cyclic fixture retained its 12 routes and seven edge labels in all four declared directions. |
| Layout cost and trade-off | Seven interleaved release runs per variant on the Apple M1 Max measured from `openDocument(at:)` through forced TextKit layout in a 900 × 700 pt offscreen window. Median time on the review fixture was 14.89 ms with selection and 12.12 ms with regular spacing. On a 32-node, 48-edge fixture the medians were 68.05 and 27.20 ms. Layout errors fell from five to one, including clearing a connector from a node. Crossings increased from 135 to 148 on that fixture. |

The final suite passed 29 Swift tests. The workflow checker validated all 12 scenarios. The release script built the app and Quick Look extension and verified the extracted archive's signature. In this terminal, SwiftPM needed a writable module cache, `--disable-sandbox` and `-debug-info-format none` for the release. The command-line launch check reported that WindowServer was unavailable to the shell.

On the logged-in desktop, the signed app opened its German chooser and displayed Field Notes. The accessibility tree contained separate groups for the image and diagram, each with a labeled canvas and five actions. Activating full screen on the inline diagram opened a diagram-only Space. Escape returned to the document. Entering full screen from a detached inspector and pressing Escape retained the inspector. Light appearance and 20 pt text survived quitting and relaunching the app. System appearance and 16 pt were restored after the check.

Quick Look’s controller rendered both attachments in-process with the inspection controls disabled. Finder Space-bar dispatch, spoken VoiceOver output, physical trackpad pinch and running the build on macOS 14 remain manual checks.

## Native refactor verification, December 9, 2026

| Area | Observed result |
| --- | --- |
| Reader and outline | Offscreen AppKit opened Field Notes in an actual document window. Its selectable, read-only text view used TextKit 2. All six headings appeared, including separate destinations for the two Equipment sections. The local SVG loaded from its encoded relative path and retained its 1000 × 300 dimensions. Visual inspection initially found vertically stacked table cells. The corrected view showed Item/Purpose, Map/Find either route, and Torch/Read the signs at dusk in two aligned columns. |
| Diagrams | The release-mode Mermaid renderer produced a single-page vector PDF for the route flowchart (204 × 355 points) and a sequence diagram (280 × 118 points). PDFKit extracted the node, branch and message labels. An unsupported diagram returned a rendering error; the reader's fallback preserves diagram source. |
| Media inspector | Activating each attachment in the native reader opened a corresponding inspector. Closing the reader closed both inspectors. An offscreen inspector probe performed zoom, pan and fit through its native scroll view, and verified the window's native full-screen capability. |
| Highlight and source positions | The native toolbar highlighted a selection spanning bold and plain text. The 12-character displayed quote “Ridge offers” mapped to a 14-unit Markdown source range that includes the closing bold delimiters. After insertion above the passage, reopening the document moved the TextKit background-color range from UTF-16 offset 325 to 354. Both spans matched the selected quote before and after the edit. |
| Persistence | Sidecar round-trip, quote matching, ambiguous and deleted passages, competing writes and preservation of malformed sidecars are covered by Swift tests. The native window exercise confirmed the comment survived a reopen and that saving the annotation preserved the Markdown bytes. |
| Preview extension | The actual Quick Look controller completed its async preview entry point on Field Notes in-process. It displayed the native reader with both media attachments and disabled media inspection. macOS controls registration and dispatch from Finder. |
| Release bundle | The 3,635,688-byte arm64 ZIP was extracted into a fresh directory. Both executables matched their staged copies byte for byte, and the app and embedded extension passed strict recursive signature verification. Both binaries directly link AppKit, Core Graphics and Core Text. Linkage inspection found zero direct links to WebKit or JavaScriptCore, and the bundle scan found zero JavaScript, HTML or CSS assets. Both bundles contain the MermaidKit license. |
| Workflow | The Swift suite passed 13 tests and the project workflow check validated 12 acceptance scenarios. The package pins the native diagram engine's revision and records its license. |

## Packaged startup review

The previous terminal launch returned `kLSNoExecutableErr`. The app bundle contained an executable with execute permission. Running it directly aborted in macOS application registration before the app delegate received a launch callback. Apple’s TextEdit produced the same Launch Services error from this terminal. The packaged launch probe confirmed that the terminal had no accessible graphical session.

A follow-up review passed 14 Swift tests with zero skips, including a heading that uses image alternative text. An offscreen exercise of the Quick Look controller returned locally available text while an HTTPS image was unavailable.

On the interactive desktop, launching the packaged app opened the German file chooser. Opening Field Notes displayed its six outline entries, selectable document, table, and both media links. Opening the diagram displayed the native inspector. Its zoom and full-screen controls were exercised, Escape restored the window, and closing it returned to Field Notes.

After building, run `xcrun swift scripts/check-launch.swift` from the project root on a logged-in desktop to request Field Notes through Launch Services and check for a visible window owned by the new app process. Also exercise the file chooser by opening the bundle without a document.

## Interactive acceptance

1. Install the release app on a logged-in Mac. Open Field Notes from Finder and use File → Open for a second file. Change the default viewer in Get Info and use Space in Finder to test the registered preview provider.
2. Select both Equipment entries in the outline. Check the table columns, ordered list and section navigation in a narrow window and a wide one. Repeat in dark appearance and with VoiceOver.
3. Zoom and pan each figure on the page using the controls and a trackpad. Use full screen from the figure and leave it, then repeat from a separate inspector. Verify both return paths and the reader’s scroll position. Resize the inspector before and after a manual zoom, then restore Fit.
4. Highlight a formatted passage, add a comment and close the reader. Edit the Markdown in the chosen external editor, reopen it and inspect the annotation. Remove its passage, select a replacement and use **Attach to Selection**.
5. For performance, record Mac model, memory, OS, power mode, revision and fixture size. Time a cold launch to the first legible content and repeated opens of the same file. Compare the source with and without its Mermaid block. In Activity Monitor, record the app's memory and 30 seconds of idle CPU after the document appears, then repeat after opening and closing an inspector. Keep these observations separate from build times and archive size.

The terminal lacked a graphical session. Finder provider dispatch, modal comment-sheet interaction, external editor launch, VoiceOver behavior, live HTTPS images, operation on macOS 14, and representative startup, CPU and memory measurements remain desktop checks.

## Sample document measurement

Five fresh release-mode probe processes on an Apple M1 Max opened Field Notes in an offscreen 900 × 700 point native reader and forced TextKit layout of the complete document. Elapsed time from calling `openDocument(at:)` to layout completion ranged from 26.9 to 36.0 ms (median 30.2 ms). The process’s Mach physical footprint immediately afterward ranged from 13.2 to 13.5 MiB. The probe initialized AppKit before timing and did not display a window, exercise Finder, or time application launch.

## Git comments in the review workspace, December 19, 2026

**MD-REVIEW-DIFF** uses temporary Git repositories and mounted AppKit views. The tests exercise the band button, keyboard command availability, replacements and removals, stale commits, a Previous note opened from inline mode and a raw link destination reopened on just one side. Additional tests cover repeated quotes, revision badges, grouped markers, resolving feedback and returning to Changed files. The GitHub tests use a controlled transport to verify that making feedback private cancels a pending submission and removes the unsent snapshot.

The integrated local run discovered 264 tests with zero failures and two desktop-only skips. First-party line coverage was 84.65%. The skipped tests require a logged-in macOS window session for the GitHub confirmation sheet and native comment editor. Screenshot fixtures cover the actual AppKit views in light and dark appearances. They do not prove live GitHub delivery.

## Daily review workflows, December 19, 2026

- **MD-REVIEW-SUMMARY** covers exact revision ranges through raw and rendered changes, the guided inspector, selected passages, temporary checks, UTF-16 offsets and stale snapshot rejection. The Atlas fixture exposed a region change categorized as wording. A regression test now covers single-line property assignments. The inspector was rendered at 1160 and 1360 points and rechecked for dark text contrast.
- **MD-REVIEW-PULL** covers GitHub URL and number parsing, branch identity, filtering requests, renamed paths, stale and private requests, paginated inline comments, discussion targets, a compare URL and local line navigation against a real Git branch with CRLF and a different working copy. GitHub API calls used fixtures. No PR was created, submitted or resolved.
- **MD-REVIEW-ASSISTANT** covers selection-first context, prompt preview, a controlled clipboard writer, fake answers, cancellation and subprocess limits. The native CLI signature and flags were inspected. No prompt was sent to a provider.
- The homepage walkthrough was exercised at 320, 375, 1200, 1280 and 1440 pixels. Checks included scrolling in both directions, mode and appearance switches, reduced motion and mobile navigation.
- Local tests counted 293 tests, two desktop skips and zero failures. First-party line coverage was 82.78%. Formatting on changed lines, localization, workflow, application build, signature and ZIP integrity checks passed.
