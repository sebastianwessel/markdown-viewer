# macOS interaction review

December 21, 2026 · Direct build and offline App Store rehearsal

This review compares the app’s main journeys with the [design guide](design.md) and [acceptance scenarios](acceptance.yaml). [Verification](verification.md) records completed checks.

## Keep actions with their targets

| What the reader is trying to do | What got in the way | Interaction to verify |
| --- | --- | --- |
| Comment on a passage | An empty Comments list sent the reader back to find the same words. | Offer Comment on Selection at the empty state. Recheck the passage and open an unsaved draft there. |
| Find another mention | Switching modes could leave a detached field handling search. A long label lost its ending. | Keep keyboard focus, match counts and Escape attached to the visible field and the version being read. |
| Inspect a source | The selection bar could look like a heading action. A moving canvas or editor could leave an action over different text. | Keep actions beside or just below the selection when space permits. Cancel an interrupted press, finish timeline dragging at release and dismiss the floating selection actions when the editor moves. |
| Describe a change | The suggested title looked like a branch. A single warning implied the description was required. | Give the title a permanent label, show field-specific errors and preserve the description when returning from Preview. |
| Check delivery | A failed browser launch looked like a failed submission. | Keep the outcome visible, offer a copyable destination and direct uncertain cases to GitHub without another send. |

## Keep the question and its sources in view

A reader following an instruction needs to know which words are under discussion, where their question will go and what will happen next. These checks cover transitions between those steps.

| Task | Earlier obstruction | Revised interaction |
| --- | --- | --- |
| Choose an assistant | Last Used could leave an unnamed missing provider. Returning focus could restart a stopped scan. | Identify the provider and sharing choice in the menu. Preserve cancellation and show the last dated check alongside its installation. |
| Ask about a comparison | Long source names clipped. A stored invalid model could reach permission review. | Give the source a separate row when needed. Keep the draft and require a valid model first. Escape works during preparation. |
| Inspect the evidence | At fit, page buttons could get very small. A drag on the empty desk did nothing. | Use the count, passage arrows and keyboard to reach every mark. Pan from the margins and return to the same position after reading. |
| Work on related questions | The topic box looked different from its children. Warnings could follow a changed filter. | Show a mixed checkbox and count. Keep the named actions together. Reset stale state when filtering or leaving the relevant workspace. |

## Follow an action to its destination

A heading should answer what the reader is looking at. The next control should say what it will do. In the native windows, the most confusing cases depended on what had just happened.

| Situation | What got in the way | Revised interaction |
| --- | --- | --- |
| Open a file while a folder is selected | The first menu item created a different document. | Start with opening the clicked file. Show the folder under New Document and separate Trash. |
| Explore selected text | The toolbar could land under an overlay. A delayed action could act on a different occurrence. | Fit the bar in the unobstructed area and bind both entry points to the exact selection. |
| Inspect a small diagram | A focused ellipsis covered the last label. Some previews offered window actions they could never perform. | Fit the detached canvas above the compact menu. Keep the same supported actions in the view, menu and keyboard path. |
| Find another review | Requests for different targets appeared together. A failed comparison crowded the list. | Load explicitly, filter to compatible targets, retain search on return and show the failed request with recovery in place. |
| Check a discrepancy | One excerpt could hide the other. The draft repeated a decision the reviewer had made. | Show the wording and source on each side. Let the reviewer confirm shared evidence. Propose the correction in the draft and preserve manual edits. |

See [verification](verification.md#follow-an-action-to-its-destination).

## Keep comments alongside the draft

25 December 2026 · Direct build · [Verification](verification.md#keep-comments-alongside-the-draft)

| Task | What got in the way | Revised interaction |
| --- | --- | --- |
| Find a file while comparing | The tab strip could hide the folder name and file commands after a resize. | Honor the native content boundary when the strip crosses the sidebar. |
| Search a page | A compact search field could expand while typing still went to the document. | Give both the toolbar command and keyboard shortcut the same focus behavior. Release the field on Escape. |
| Act on a comment | An edited sentence and one removed entirely looked the same. Only the original was visible. | Keep the question first. Show the changed words in context. Use an arrow only for a working jump. Retire the inspector tab after the last open comment. |
| Repair a reference | Two different pages had the same action label. | Ask where the link should go. Show the folder, destination heading and section link, then the revised text and the number of drafts. |
| Check a handoff | The only review looked like a choice and the only request had a disabled next button. | Show the date directly. Wrap each question and align its status underneath. Offer a menu and navigation when there are alternatives. |
| Resume a pull request | A generic acknowledgment left the author looking for the draft. | Identify the file and request. Return to the draft or reload the matching discussion when available. Keep a failed submission editable. Place a single progress indicator beside the operation and report partial success together with the error. |
| Read a multilingual table | A change of writing direction reversed individual rows. Short repeated headings could be cut off. | Keep columns aligned in source order. Give labels room to wrap beside their own values. |
| Download an update | A failed transfer ended at an acknowledgment. The command wrapped inside a word. | Allow a new attempt after a connection or destination problem. Stop on a failed verification. Show one selectable command with Copy. |

## Keep the right file in view

25 December 2026 · Direct build · [Verification](verification.md#keep-the-right-file-in-view)

| Task | What got in the way | Revised interaction |
| --- | --- | --- |
| Pick a file | Two tabs both said Checklist.md, even though they belonged to different teams. | Put North or South before the name. Remove the cue when only one copy remains. Follow [Apple’s tab guidance](https://developer.apple.com/design/human-interface-guidelines/tab-views) and keep ordinary titles short. |
| Return to a draft | A pull request and the editable file could look alike. | Show the request number on its comparison and Edited on the unsaved tab. Retain the folder cue in Comments. |
| Select a change | The speech bubble appeared under the pointer. Moving across a sloping band could dismiss it. | Leave the click with the change. Put Comment beside it and keep it reachable across the intervening space. |
| Move through history | Switching to a paragraph could carry over the previous scroll or drag. | Start with the paragraph’s own position. Clear obsolete pointer feedback when the layout changes. |
| Check a proposed fix | The comparison controls covered the beginning of a section. | Measure the space above both changes. Include the heading where it fits, even when it wraps. |
| Adjust a suggestion | The sheet selected the topic first and hid the supporting filename in a tooltip. | Identify the target at the top. Put the supporting filename beside the book. Start in Suggested wording when editing and Topic when adding to Comments. |
| Choose what to share | Two rows could announce the same file. A public title could run off the edge. | Name the passage for assistive technology, wrap the title and bring the selected change back into view. Flag an invalid title at the field. |
| Recover from a taken name | Editing the request looked like it had fixed the branch. | Select the conflicting name and retain the warning until the name changes. Keep the approved selection and request text. |
| Adjust reading | The available sizes were inside a menu. | Show the options beside the setting. Update the preview and View menu together. |
| Check for updates | The daily schedule remained visible after opting out. | Keep the schedule with the active checkbox. During a manual check, replace Check with progress in the same row. |

## Review a correction

25 December 2026 · Direct build · [Verification](verification.md#review-a-correction)

| Task | What got in the way | Revised interaction |
| --- | --- | --- |
| Start in a short window | Setup could sit below the fold. | Keep Optional Setup with the opening actions. Keep Skip beside the first steps. |
| Check an assistant | Waiting felt final when the scan could not be interrupted. | Cancel or press Escape. Rescan from the same place. Keep older results distinct from current access. |
| Find the right page | A filename and its parent could both match. | Show the folders that distinguish the files. Keep full paths on hover. |
| Correct a name | A second alert interrupted typing. | Explain an invalid name below the field and leave the text in place. |
| Decide between instructions | Two filenames beneath two quotes left readers to guess the mapping. | Label each quote separately. Use the same positions for Original and Suggested wording when a specific change is available. |
| Inspect or act | A small info symbol and a separate action sat at the far edge. | Put a named Details control with the next step under the evidence. A page preview only opens the comparison. |
| Choose a response | Adjust and Decline moved sideways between rows. | Align the choices in two columns. Stack them when the labels need more room. Keep Decline reversible. |
| Start the change | A single correction could say Open drafts (1). | Show Open draft for one file. Use Return on the simple draft review sheet. Keep review topics and checkpoint choices explicit. |
| Return to the source | A long Arabic label forced the history arrows over the document title. | Keep the native pair and offer the full destination as help. |
| Finish writing | The original sentence could look like new instructions. A failed save could strand the draft. | Keep the current step beside Save. Put the original topic in help. Offer a separate copy or return to editing. |

## Follow a question

25 December 2026 · Direct build · [Verification](verification.md#follow-a-question)

| Task | Where people could get stuck | Revised interaction |
| --- | --- | --- |
| Find a phrase across pages | A filename looked like an empty heading. The keyboard could select stale results. | Highlight a matching filename or a line. Keep the selected result on return. After an interruption, Check again and Return in the field both refresh. |
| Check a selection | The status could still say it was finding pages during provider discovery. | Name the current step. Stop reveals local results and retains the selection. |
| Filter related files | A selected file could move above the matches with a blank checkbox. | Show the checkmark when a file changes group. Keep it visible during verification and release the controls after Stop. |
| Ask a question | A shortened quote could join nonadjacent text. A private note looked like a request. | Show the beginning in order. Offer the full passage on hover. Pair the audience with an icon and a sentence. |
| Act on the answer | Edit was far from a short list. In a long list, the last selected question could disappear when the details opened. | Keep actions immediately under the list. Scroll the selected row into the remaining viewport. Keep handoff separate. |
| Compare an older version | The passage name was clipped. The ruler changed length under the pointer. | Measure the selector and keep the visit control in place while previewing the past. |
| Return feedback | A waiting agent looked like a general review. With no open requests, the next step was unclear. | Identify the waiting agent. Back keeps it waiting. Confirm an empty acknowledgment separately. Dismiss an obsolete preview on navigation. |

## Inspect and act

25 December 2026 · Direct build · [Verification](verification.md#inspect-and-act)

| Task | Where people could get stuck | Revised interaction |
| --- | --- | --- |
| Find a phrase | A translated search field crowded its neighbor. A late focus change could reclaim the keyboard. | Shorten the path while searching. Show the count beside the query. Escape restores the page and its path. |
| Check a deadline | The reader had to switch versions and remember the previous value. A minus sign looked like a negative number. | Pair named versions under the same field. Keep the full headers available. |
| Add to a table | New cells could land just beyond the visible edge. | Reveal the new cells, preserve alignment and warn before dropping text. |
| Inspect a small figure | The displayed percentage could clip. The pan cursor could outlive the need for it. | Give actions priority. Refresh zoom and cursor availability on resize and appearance changes. |
| Ask about a conflict | The source visit displaced the question. | Show the cited line above the editable question. Back restores the wording. Copy only when current. |
| Share a comment | An empty draft looked ready for preview. A pending review could appear to offer submission. | Offer the comment wording beside its source. Require a message for each item. Keep checking, sending and delivery outcomes distinct. |

## Actions and recovery

25 December 2026 · Direct build · [Verification](verification.md#actions-and-recovery)

| Intent | Friction observed | Revised interaction |
| --- | --- | --- |
| Start work | All welcome buttons read as equally important. | Emphasize Open File or Folder. Align the symbols for starting a document or reviewing a request beneath it. |
| Know which assistant will answer | A successful account check could belong to an installation that disappeared. | Keep status with the checked tool and show the model above secondary details. Offer sign-in help only for an account issue. |
| Stop waiting | The editor appeared empty during a request. Stop moved away from Send. | Collapse the composer to the live operation and Stop. Keep the question and the scrollable answer above it. |
| Choose sources | A button sounded like it would send a reply. Stopping a check could dismiss the choices. | Say Add to Reply. Preserve the search and selection when the reader stops the check. |
| Return to a result | The filter doubled as a back button. A collapsed group could hide the previous row. | Keep filtering beside search. Back reopens the group at the same item. Give the preview its own expand action. |
| Review changed comments | An unavailable passage could lead to two competing actions. | Describe the issue and offer work on the remaining current passages. Align the next action with its subject. |
| Find a file | A disabled star squeezed even a short folder name. | Show the star when the open file can be added to Favorites. Keep the filter and New Document stationary. |
| Move between Files and Explore | Expanding the sidebar could grow the window or leave an unusable expand control. | Account for the incoming sidebar before AppKit sizes the window. Keep the preferred layout when space returns. |

## Reviewing a change in context

25 December 2026 · Direct build · [Verification](verification.md#reviewing-a-change-in-context)

| What the reader needs | What got in the way | Interaction |
| --- | --- | --- |
| Read an edit before deciding | A checklist looked like several minus signs. A short sheet cut off the final replacement. | Show the document, then each original and suggested wording together. Size the sheet for the controls as well as the text. Leave changes unsaved until the reader saves. |
| Ask the author | Long quoted text competed with the question and could obscure actions. | Keep the exact quote read-only and the question editable. Return adds a line. Copy is explicit and a failed copy preserves the question. |
| Choose which excerpts to check | A filter could hide checked files, while a result count could omit part of a longer selection. | Show checked files above other matches. Show the scope with the check action. Keep excerpt checking separate from including the chosen files. |
| Read and discuss a decision | A long conversation pushed the current exchange out of view. A required page looked disabled. | Keep the latest message with the question and group earlier messages. Show a fixed tick on the page under discussion and checkboxes for the rest. |
| Change or withdraw a GitHub suggestion | An empty replacement could look like removal of the suggestion. | Call it Suggest Deletion and leave Remove Suggestion separate. Keep Cancel still as the primary title changes. |
| Identify a revision | A source such as T + B required remembering the letter assigned to each branch. Mixed Arabic and Latin labels reversed some line ranges. | Carry the same change numbers from the branch names to the evidence. Keep line numbers in document order. |
| Check two branches | A previous result could outlast a cancelled refresh or a closed request. | Clear obsolete questions, decisions and sources together. Ask to reopen the comparison when the revisions change. |
| Jump to a change | The popover could show only Check Together. Its list was outside the visible area. | Fit the popover to its rows, scroll longer lists and let Return follow the selection. Dismiss old evidence when its source changes. |
| Return to Files | Immediate reopening during an expanded exploration could enlarge the whole window. | Measure from the document’s leading edge in either writing direction. Contract Explore within the available space and remember the reader’s choice for when there is room again. |

## Menus, previews and keyboard access

25 December 2026 · Direct build · [Evidence and remaining checks](verification.md#menus-previews-and-keyboard-access)

| Surface | Observed problem | Revised interaction |
| --- | --- | --- |
| Comments | A pencil beside a quotation looked like the button below it. Moving focus could remove the next action. | Keep the title separate from the trailing controls. Use a neutral quote mark for wording, a link for the source and buttons for actions. Keep the active row available while tabbing. |
| Explore | Two results from the same document shared a title and an outward arrow. The count implied a number of files. | Distinguish excerpts by line. Show which passages are checked. Use the outward arrow for visiting the source. |
| Passage comparison | The action was across the window from its wording. A mirrored arrow reversed the relationship between the pages. | Keep the wording and decision together. Check the tip of the arrow against the highlighted passage in both directions. |
| File and Review | Review inserted commands by position. Opening a document detached the chooser from the draft. | Keep groups stable by purpose. Present the chooser on its originating window when available. |
| Comparison | Mirroring the panes left the change ribbon pointing the old way. | Draw and test the connection using the physical positions of the current and previous views. Include shapes in high contrast. |
| History | Reversing the interface made a fraction look larger than its total. | Localize the position and keep the time axis stable as it changes. |
| Sharing a new file | Two copies of the document competed for space. The primary alert action could receive Return. The browser fallback offered Cancel after success. | A single preview switches presentation. Use the same review footer and deliberate publication shortcut as the other GitHub sheets. A confirmed PR has a copyable link and Done. |

## Compact controls and recovery

25 December 2026 · Direct build · [Checks and limits](verification.md#compact-controls-and-recovery)

| What made the choice difficult | Interaction to check |
| --- | --- |
| A question looked like a button next to another action. | The checkbox belongs to the question. Use the separate location to visit the text and the row below to act on it. Keep replies together when filtering. |
| Topic commands hid the subject and repeated Select All. | Keep one topic checkbox. Compare the scope of Ask about topic with Ask Assistant on a single question. Check that both lines of the group remain visible after resizing. |
| A sidebar or a saved width could squeeze a comparison into fragments. | Switch from one column to two, return to reading and reopen the same comparison. Preserve the window and make room for the text. |
| In German the collapsed Work title displaced Save. | Open a long filename at minimum width. Check the visible buttons and their labels after resizing, including the unsaved state. |
| A wide Explore layout could survive after Files returned. | Reflow in place and preserve the selected passages. Show expansion only when it fits. |
| The text being removed from a table was easy to miss. | Show a warning, name the consequence on the button and restore the cells when the reader reverses the resize. |
| Setup and waiting looked like invitations to send another request. | Distinguish an installed provider from a checked account. Show progress or the reason for the interruption with a usable next action. |
| A review could publish a fallback summary in the wrong place. | Show its destination and preview only after the reviewer opts in. Keep deletion separate from updating a suggestion. |
| A failed browser launch left a long address to retype. | Let the reader copy just the help address. Use the same interaction for a Homebrew command. |

## Findings addressed in this pass

| User friction | Change | Evidence |
| --- | --- | --- |
| Analysis opened technical instructions and required another Send. | Run explicit actions once. Keep scope and destination visible. Inspect external content in the lock menu and approval sheet. Confirm sensitive sharing separately. | ReviewAssistantTests, AssistantChangeSummaryTests |
| Answering one question disrupted the rest of the review. | Preserve outstanding findings and open each approved file in a sibling draft. Validate the original text again and group edits for undo. | AssistantReplyTests, AssistantActionTests |
| Two inspector tabs competed for review. | Opening Assistant starts no review. Fold Overview into one conversation with one composer. Keep the selected question when a linked file joins the reply. | AssistantOverviewTests and the `Tests/AtlasEvaluation` rubric. |
| An instruction left readers guessing about a timeout. | Ask author opens a review question. A supported edit shows the current wording and replacement before opening a draft. | AssistantActionTests, AssistantClarityTests and AtlasAssistantTests. |
| A successful push could appear uncertain. | Recheck the branch and PR without repeating the push. | Live draft PR and delayed-head tests. |
| Finishing composition could leave a document marked clean. | Record the change when the input method unmarks text. | Marked replacement, undo and save. |
| A second line repeated the change state and collapsed folders hid edits. | Use system colors and distinct shapes on compact rows. Mark ancestors and keep full status in localized help. Distinguish document folders from source folders. | Mounted light and dark windows, narrow row reuse, keyboard and filter tests. Physical VoiceOver check remains open. |
| Long branch lists and returning to a review took repeated navigation. | Filter more than 12 alternatives inline. Move the last open PR to the top only after loading the GitHub list. Clear it with recent files. | 301 branches, mouse and keyboard, English and German |
| Responding to a current comment required a separate client. | Check Out & Edit keeps the selected line through confirmation and verifies the discussion again. Compare stays read-only. | Mounted checkout, real local Git and simulated GitHub |
| A background branch change could strand a stale reader. | Retry after AppKit detaches the sheet. Refresh working copies, preserve pinned revisions and prevent Quit during Git writes. | PullRequestFilesTests |
| Opening Assistant could shrink Files permanently. | Limit the docked width to available space. Float a new Assistant when even the minimum won’t fit. Give each sharing control a provider-specific accessibility label. | InspectorResizeTests, ReaderSettingsTests, English and German mounted controls |
| Starting a document broke the connection with Files. | New Document sits beside the star and in a folder’s context menu. It focuses Edit immediately. The breadcrumb and Save dialog use the destination folder. A blank tab is reused and a populated project gets a second tab. | German desktop, `ReviewSidebarTests`, `DraftOutlineTests` |
| The reader had a navigable outline, but Edit hid it. | The same inspector follows the unsaved buffer in Live and Source. A jump uses a caret with no selected text. Parse work runs serially per draft off the UI thread, with a longer delay in large drafts. An immediate click requests current offsets. | German desktop, `ReaderDraftOutlineTests`, `DraftOutlineTests` |
| Highlight had little visible effect outside Notes and looked like a review action. | Comment replaces the separate highlight command. Existing saved passages can still be found in Comments. |
| A clean tab could show stale text after an external save. | Check file identity, size, modification time and availability on focus or reopen. Preserve the viewport. Defer while editing, comparing, composing a comment, waiting for feedback or protecting an active question. | `IntegratedEditingTests`, `NavigationStateCoherenceTests` |
| A reload failure suggested Git even outside a checkout. | Distinguish an unavailable local path from a failed text read and a missing working copy. Disable Share and Edit for unavailable originals. | `IntegratedEditingTests`, `NavigationStateCoherenceTests` |
| An empty project displayed an empty inspector and two PR actions. | Hide the inspector until the first document and keep PR access in the toolbar and Review. Leave the initial welcome action available before choosing a project. | German desktop, `ReaderLaunchWorkspaceTests` |
| The menu could act on a different document from the one under the pointer. | Bind each command to the clicked URL. Offer New Document in the containing folder, a new tab or window, Show in Finder, Copy Pathname, Rename, Favorite and Move to Trash. Keep file operations out of the editor’s text shortcuts. | `ReviewSidebarTests`, `WorkspaceFileTests` |
| Renaming a file could strand comments or reveal another file’s notes. | Move only working notes. Stage them privately and publish after a successful exclusive rename. Refuse an occupied notes destination. Keep the original record on publication failure and report the old path. | `ReviewStoreMoveTests` |
| A slow operation could race an external replacement, pending save or new comment. | Check file identity at confirmation and again at execution. Reserve source and destination against editing. Protect open copies while moving. Never turn a Trash failure into a permanent delete. | `WorkspaceFileTests`, code review. Cloud and system interaction need desktop verification. |
| A project without a file focused a blank page. | Focus Files and reserve document tools for an active document. Loading the first page restores search and mode controls. Removing the last page returns to Files. | `NavigationStateCoherenceTests`, `WorkspaceFileTests` |
| External sharing controls depended on an open Assistant. | Settings (⌘,) centralizes reading choices. In the direct build, change provider access and scheduled checks there even without an open file. View uses the same settings. | `ReaderSettingsTests`, measured German layout |
| Changing files or returning from Edit could discard a question. | Keep just the unsent text for the last eight documents in the tab. Restore it only on a version match. Start a fresh session and leave sending to the user. | `ShortcutRoutingTests` |
| Edit could open a long document at the end. | Start at the top unless a passage was selected. Preserve native paste, marked input and undo. Add heading shortcuts and avoid pairing in code. | `IntegratedEditingTests`, `MarkdownPairingTests`, `WritingNativeTests` |
| A folder grant could be insufficient for saving if staging required its parent. | Stage in a private directory inside the chosen folder. Preserve external-change checks and clean up on failure. | `MarkdownDraftTests`. Signed sandbox grants still need verification. |
| A review could carry old feedback into delivery. | Check current evidence, invalidate stale actions, and let readers search the GitHub review preview. | Review and PR regression tests with simulated responses |
| Reading large or mixed revisions could trigger unnecessary rendering. | Avoid unused rendered sides, cancel superseded image work and bound oversized media. Save searchable PDF text with folded details and alternative text. | `ReaderImageTests`, `ReaderPrintingTests`, comparison tests |
| Quick Look shared the file loader but its manifest omitted the metadata check. | Declare the extension’s access separately. Inspect both packaged manifests, permissions, licenses and selected imports in the offline channel. | `check-store-build.sh` |

## Decisions and limits

Keep Finder Favorites in the system dialog. The project star is a separate, local shortcut. Previously highlighted passages remain in Comments. Add a comment to prepare a question about one. Keep the document at the center when switching modes. Keep independent navigation and unsaved work in separate native tabs or windows.

Use [AppKit’s native toolbar and sidebar materials](https://developer.apple.com/videos/play/wwdc2025/310/) and semantic colors for appearance changes. Follow [Apple’s alert guidance](https://developer.apple.com/design/human-interface-guidelines/alerts) by keeping progress and recoverable errors in the sheet and reserving checkout confirmation for a change to the working files.

Follow [Apple’s context menu guidance](https://developer.apple.com/design/human-interface-guidelines/context-menus) for local actions, grouping and destructive commands. File operations apply to real Markdown files. Folder creation and deletion of entire folders stay with Finder. Changing the filename does not rewrite links or stage a Git change. A filesystem rename and a review record are separate transactions. An interruption between the two can leave the record at its original path. Recover the old path before continuing a review in that case.

The current marketing screenshots and tour demonstrate the direct build with sample documents. Capture the Store edition separately. Keep the offline product description limited to features available without network access or external tools.

## Journey through the current app

**Opening and switching.** `ReaderLaunchWorkspace` restores an accessible local folder. `WorkspaceLocations` opens the system panel for [Finder Favorites](https://support.apple.com/en-gb/guide/mac-help/mchlp2803/27/mac/27). Direct enumeration is unsupported in the SDK. Stars belong to the project. `RepoFilesSidebar` groups Files, Branches and Pull Requests in one outline. Repository lists load on demand.

A tab holds a file or folder with its own history and comparison. **Read, Edit and Compare** act on one document. Finder and File reuse existing readers. Keep the native tab strip visible even for one file. Another file opens beside it or returns to a compatible tab. Closing the final file tab leaves the folder available. ⌘T starts another tab there. A file’s context menu opens its local original in a new tab or window, even while comparing another branch. Selecting another file keeps an open editor and its undo stack intact, even after saving. An unreadable destination now produces an alert. See [macOS tab controls](https://support.apple.com/en-ie/guide/mac-help/mchla4695cce/27/mac/27).

| User goal | Implemented behavior and limits |
| --- | --- |
| File dialogs and recovery | The system Open panel manages file and folder permissions. Save uses Markdown content types and the proposed folder. The selected filename stem excludes the visible extension on the tested Mac. Save As follows the copy. A cancelled panel preserves the active draft. |
| Keyboard, menus and clipboard | AppKit routes Cut, Copy, Paste and Select All to the responder. The active window supplies save, sharing, editor and review targets. Format and Insert reuse the slash commands. ⇧⌘R changes writing modes. ⇧⌘P opens PR review from Read in the direct reader. |
| Read, find and copy | `ReadingPreferences` shares Auto, Light, Dark and text size across windows. AppKit supplies toolbar grouping and [Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/310/). `DocumentFindToolbar` remembers the focused revision for ⌘F, ⌘E and ⌘G. ⇧⌘C copies a code block. Draft, review text and Assistant have local search. Only the editable draft allows ⌥⌘F. |
| Edit and save | ⇧⌘E edits the local file in place, including a ready working copy. ⌘N reuses an empty reader or starts a project tab when a file is open. The folder menu supplies a save location. Read renders even an untitled buffer. `WritingSessions` enforces one writer per path, including pending Save As. `MarkdownDraft` compares original bytes and coordinates replacement. A simultaneous non-cooperating writer can still race it. `DraftPresentation` projects an unsaved buffer for Read and Compare. The original writer retains its undo manager. A successful save retires the comparison, including behind Comments. |
| Write quickly | `MarkdownWritingTextView` inserts closing markers into the source. Tab skips a generated closer. Live and Source share text and undo. The slash chooser announces shared Format and Insert commands. `DraftOutline` maps unsaved headings to the caret. `PassagePosition` maps the visible passage and selection independently through changes of layout. Above 262,144 UTF-16 units the editor uses plain source. |
| Review Git or a PR | `DocumentReviewSession` owns revisions and layout. `ComparisonGutter` connects related edits. The change list provides keyboard navigation and text descriptions. `PullRequestWorkspace` separates comparison from comment lookup. Historical, PR and deleted snapshots stay read-only. |
| Create a PR | The file checklist shares comparison controls with Update Pull Request. Continue opens branch and PR details. Back keeps the selection. The final confirmation describes the local switch, push and PR. Git and GitHub failures retain the confirmed commit for retry. |
| Edit tables and links | Live aligns cells on the original text storage. A blank insertion starts in the first header. Tab selects the next cell. ⌘K edits an inline link from its label and preserves unchanged destination spelling. Source retains the delimiters. |
| Address feedback | Save & Review collects eligible saved Markdown changes across tabs. Highlight a path for its diff and check it to include it in one commit. `PullUpdateSheet` shows the author, destination and summary. Commit and Push requires a click or ⌘Return. A failed push keeps the local commit for Retry Push. Other tabs refresh their working changes and expanded PR lists. A confirmed push refreshes only the matching PR comparison, with replies and resolution left to the author. |
| Comment and deliver | Choose Comment on a passage, or start repeated commenting in Review. `CommentSheet` protects unsaved input. ⌘Return saves locally. `ReviewActionsView` promotes preparing, checking or previewing an agent handoff. `ReviewWorkspace` checks feedback against snapshots. `GitHubReviewSheet` shows selected comments, optional line replacements and the account before submission or saving a pending review. |
| Ask or summarize | `ReviewAssistant` separates conversations by provider and context. On This Mac requires local model availability. External providers have separate sharing policies. Generated links stay passive. `ReaderShortcuts` prepares questions or opens Outline. macOS handles Writing Tools separately. |
| Appearance and feedback | Native split views, semantic colors, SF Symbols and standard toolbars handle light and dark appearances. Check contrast and label fit in both languages. `ReviewControls` uses labeled NSProgressIndicator controls and NSAlert with a safe default for destructive actions. |
| Inspect, print, share or recover | `MediaViewport` and `MediaWindow` support zoom and full screen. Print uses a rendered snapshot. Share and Open in Editor use the local original. `ProblemReporter` previews limited diagnostics before opening an issue draft. |
| Preview in Finder or work offline | Quick Look shares the renderer without inspection or code-copy controls. Direct reading and Quick Look may fetch remote HTTPS images. The Store rehearsal excludes remote images, Git, external providers, the CLI and updater. |

## Previously verified behavior

- **Repeated mode changes across tabs.** Updating a shared toolbar in place left Edit with a Read indicator and missing actions. Separate AppKit toolbar configurations keep the reader’s search field and each active editor’s commands. The inspector callback now waits for the layout transition to settle. Check Save → Compare → Edit → Source → Live → Read in German for correct mode and visible actions.
- **Unexpected missing commands.** The first entry in both writing menus was hidden by AppKit. `WritingNativeTests` checks that Bold and Link are visible. `DocumentToolbarTests` covers the related More menu and its overflow.
- **Formatting while typing.** `MarkdownPairingTests` and `MarkdownLiveTests` cover typing the first bold letter, spaces within a phrase, nested closers, Tab, selection wrapping and unchanged source. Live still uses a text buffer. Save and use Read to inspect final table layout, images and diagrams.
- **Finder integration.** `WorkspaceLocationsTests` exercised the welcome shortcut and folder menu up to the open request. The German desktop check reached the system Open panel and its Favorites section.

## Remaining desktop checks

- **Keyboard and accessibility.** Follow a German and English editing and review pass with Full Keyboard Access and VoiceOver. Cover the minimum width, the standard window and the points where actions move or collapse. Verify focus after sheets, spoken slash choices and search counts, compact guidance actions, progress completion and non-color change cues. Repeat in both appearances with increased contrast and reduced transparency.
- **Document continuity.** Change a file externally while a question or comment is pending. Exercise iCloud conflicts, a lost folder grant, delayed Git results and a changed PR head. Compare the targets of Read, Share, Print and the delivery preview. Repeat unsaved heading jumps with a book-length document and an active input method. Toggle Live and Source in a narrow window. Verify manually hidden panes stay hidden.
- **System integration.** Exercise Finder Open With, reordered favorites, automatic tab preferences and detached windows. Repeat key paths with hardware IME and on macOS 26. Verify live GitHub, provider, Siri and Writing Tools behavior separately.
