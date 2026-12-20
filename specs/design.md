# Native reader design

The document is the largest and most legible surface. Readers can navigate to a document, read it, edit it and review local edits or branch changes in the same window. The reading position and selection survive entering or leaving comparison.

## Window hierarchy

| Region | Purpose |
| --- | --- |
| Unified toolbar | Group Read, Edit and Compare by the document. Show Compare in the direct build. Replace reading actions with Live / Source, Format, Insert, Preview and Save during editing. Keep one separator along the full breadcrumb row and hide unavailable change navigation when there are no changes. |
| Launch window | Restore the last available local folder with no document selected. On a fresh start, show Open Folder and Finder Favorites in the sidebar and New Document and Open File or Folder in the center. The direct build adds Home, Desktop, Documents and Downloads shortcuts to the sidebar and Open Pull Request to the center. |
| Leading sidebar | The folder button opens a file or folder or moves up to a parent. The file filter, star and New Document action share the header. In a checkout, Branches, Pull Requests and Files share one native, scrollable source list. Collapse groups independently. Mark the comparison with a checkmark and reserve row selection for the current file. The footer shows Previous above Current during comparison. |
| Reading surface | A path row spans the center pane. One centered reading column or two equal comparison columns with a 44 pt connecting gutter keep the document dominant; side by side is the initial review layout. Retain the renderer’s body typography, heading hierarchy, and adaptive table layout. |
| Trailing inspector | A resizable, independently collapsible pane groups Outline, Notes, comparison Summary and Chat. Notes follows the selected document without replacing the file tree. Selecting a heading jumps in the center pane. |
| Review controls | The layout switch, change counter, previous/next actions and list sit together. Each split revision has its own rendering switch beside its heading. Inline comparison has one rendering switch next to the layout switch. Share the breadcrumb row at sufficient width; preserve a separate path row in a smaller window. |
| Document Properties | More → Document properties and View → Document properties open a popover. Align short keys and values. Let nested content expand, and wrap multiline values. A property change opens the same popover with a version selector. |

## Component rules

- Use standard macOS controls and SF Symbols for immediate toolbar commands. Text labels identify destinations, choices, and menu commands. Give icons meaningful accessibility names and tooltips with the same vocabulary.
- Keep toolbar action sizes stable across hover, selection, and enabled states. Let macOS manage overflow. Keep the corresponding commands in the menu bar and preserve keyboard shortcuts. Omit commands unavailable in the installed edition. Follow [Apple’s macOS guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) for standard menus, keyboard support and window behavior.
- Readers start with Outline. Guided reviewers start with Summary in the same inspector and can switch back. Prioritize a small number of source-linked changes and show the omitted count. Keep progress private, temporary and visually separate from resolving feedback or approving changes. Prefer the active branch over an unrelated follow-up prompt. Keep identical primary actions in the guidance bar and Notes footer.
- Open Chat beside Outline, Notes and Summary in the resizable right inspector. Use a separate window when the reader is too narrow or short. Keep the question and reply visually distinct. Numbered links reveal verified quotations with temporary yellow marks and underline the focused passage. Group provider and context menus with prompt preview and New Chat. Put the question, send destination and Stop action together. Use Return to send and Shift-Return for a new line. Keep the document usable during a request. Keep each provider’s conversation and permissions separate. Show local status and Rescan for On This Mac. Place a lock menu only beside external providers. Identify the selected policy, its scope across all documents and how to unblock a draft.
- Use the existing Chat and Outline surfaces for Shortcuts. Prepare an editable question or summary draft and leave Send to the reader. Keep Writing Tools in the system text menu so readers can work on a selection or polish a draft where they are.
- Load inline comments with an explicitly opened PR comparison. Keep local edits, public replies and resolving the discussion on GitHub distinct. Show open discussion counts alongside total comments. Offer Save & Review from a comment and Update Pull Request in Review. List saved changes with independently checkable paths beside the PR comparison. Let the author browse each diff without changing inclusion, check the selected count, destination and identity, and explicitly commit and push the selection together. Keep the commit visible and reusable if delivery is uncertain.
- Keep feedback next to its passage. Show an accessible comment action when hovering over a comparable change and offer the same command from Review. Keep the remainder of the band available for navigation. Hide the action after scrolling or invalidation. Use labeled revision badges, a separate note marker and a subdued annotation background that preserves change indicators in both appearances. A jump to hidden text should make only the necessary layout and rendering changes.
- Place the breadcrumb in the document pane header. Use visible native text buttons for folders and a distinct current filename; expose the full route through tooltip and accessibility value. Collapse earlier ancestors into a native overflow menu when space decreases.
- Start with a wide three-pane window. Constrain the two side panes, protect the central width, and let either side collapse independently. Keep the outline and files accessible through the View menu and native toolbar controls.
- Use semantic system surfaces and labels in light and dark appearance. Reserve accent color for the active state and change colors for revisions. Mark additions with underlining and removals with strikethrough so the comparison remains readable without color cues.
- Use 8 pt for related controls, 12 pt for compact panel insets, 16 pt for comfortable padding, and 24 pt or more around reading content. Constrain widths before reducing type. Use compact SF Symbol segments for independent review choices, with explicit accessible segment labels and tooltips. At narrow widths use the full row for these groups and change navigation.
- Use plain language in the reading and review controls. Keep source syntax in Markdown view. Label the branch selectors Previous and Current in document order. Last Commit and Working Copy identify local edits. Keep repository selection in a sidebar footer and provide a View submenu if the sidebar is closed. Use **Previous** and **Current** to identify the two side-by-side versions, and **Previous change** for navigation. Use narrow red/green margin marks adjacent to edited content. In the split, use subdued curved connections with distinct tapered insertion/removal anchors and a blue replacement band edged in red and green. Emphasize only hovered or selected bands. Keep them within the scrollable area below the version headers. Retain textual descriptions in the change list and avoid merge-action arrows because review is read-only.
- Prefer temporary views for short contextual details. Properties and the change list close with Escape. Keep the relevant action reachable from the window and menu even if its toolbar item moves into overflow.

## Reviewing changes in context

Keep Open Pull Request beside the document modes outside Edit, in Review and on the direct build’s start screen. Ask for the local repository first if needed. Loading the file tree or expanding Branches never requests GitHub PRs. Expand Pull Requests to list them, with Number or URL available even while the list loads. Reserve the file tree footer for choosing the target and source. Use one sheet for Changes and Comments. Switching tabs preserves the reference. Give unresolved targets an explicit recovery action and require a choice when several PRs match.

Keep the narrow inspector available for deterministic highlights. File summaries open Chat. Branch summaries stay in a separate on-device list, with each answer beside the real document path. Clicking a path must follow the same navigation checks as the repository tree. Preserve the draft when the user returns to Outline, release the extra chat width, and show labeled symbols when three translated tabs no longer fit.

## Intent, frequency and placement

Reading, editing and reviewing share one file navigator. The active writer or comparison determines the selected document mode. Choosing an intent prepares the relevant sidebar and capture controls. Choosing a presentation changes how the versions appear. Each command has one owner so that the toolbar, menus and keyboard agree.

A passage has two natural entry points. A reader can drag first, then choose Comment or a mode while the selection controls are visible. A reviewer can choose a mode once, then drag each passage and type immediately. Both paths show the excerpt and an editable type above the focused input. A private note stays out of review exports. The sidebar gives an example for each review type. Keep keyboard selections available for copying and search. Require a single continuous range for passage actions. Each saved comment retains its chosen type without changing the next draft.

| Intent | Typical frequency | Home | Rationale |
| --- | --- | --- | --- |
| Open a file or folder, reopen recent | Start of a reading session | Launch window, File menu, native chooser, Finder | Keep opening a project available before a file is selected. |
| Show Files, Back/Forward | Frequent during browsing | Native leading toolbar, Go/View menus | Navigation belongs in one familiar group. Back and Forward remain stable and communicate whether a destination exists. |
| Choose file, reveal folder | Frequent | Leading sidebar, clickable breadcrumb | Both point to the same hierarchy. The breadcrumb is persistent context, not a second file browser. |
| Navigate headings | Frequent within long documents | Trailing outline, document heading links | Keep the document dominant and make contents independently collapsible. Keep the current selection understandable even if focus is in the document. |
| Keep more than one file open | Frequent in a project | File → New Tab, file context menu, macOS tab bar | Keep file switching separate from mode changes. Reuse the current browsing root and let AppKit manage tab placement. |
| Read / Edit / Compare | Frequent in a document | Document toolbar, File and View menus | Keep the active mode visible. Use the local file and revision to determine availability. |
| Manage a file | During project work | Files context menu and File menu for the open file | Scope shortcuts to the file list. Preselect the filename stem. Keep Move to Trash last, separated and confirmed. |
| Filter changed files | Frequent during review | Changed files in the menu beside the star | Use the same control at every window size. Preserve the comparison and give clear loading and empty states. |
| Recents / Favorites | Frequent when returning to documents | File list menu, star and per-file context menu | Keep project shortcuts close to the tree. Preserve the order of Recents during keyboard navigation. Show parent paths for repeated filenames and explain how to star a file when Favorites is empty. |
| Choose review baseline | Usually once per review | Previous and Current in the sidebar footer, plus the View submenu | Keep the repository-wide selection near the affected files and available when the sidebar is hidden. |
| Side by side / Inline | Occasional in review | Document header and View menu | A layout change affects the entire comparison. Keep the chosen revisions and rendering settings. |
| Rendered / Raw | Contextual in review | Each split pane’s heading, shared control in inline layout, View menu | Local controls affect their own revision. The shared control and menu affect both. Label each local switch with its version for accessibility. |
| Previous/Next change, change list, connector | Repeated in review | Review header and directly between passages | Navigation belongs with changes. The list supplies text and an equivalent path for non-pointer input; do not expose fake merge actions. |
| Live / Source / Preview | While editing | Writing toolbar, View menu, ⇧⌘R and ⇧⌘P | Keep the same source and undo history. Use read-only Preview for the final layout. |
| Highlight Privately | Remember a passage | Selection controls, context menu and Review | Open Notes and select the local bookmark. Reuse an existing entry and keep highlights out of feedback. |
| Add comment | Repeated at a passage | Selection controls, context menu, toolbar and ⇧⌘M | Leave the file tree in place. Anchor the editor to the intended revision, focus the input and keep the excerpt visible. |
| Choose a commenting mode | Once per task | Review → Auto-open Comments | Distinguish reading from repeated notes, questions, changes and preservation. Reveal the relevant sidebar and show Done only during guided capture. |
| Ask Assistant | During reading and review | Sparkles button and Review menu | Distinguish chat from the Add Comment speech bubble. Keep the passage available for a question without sending it automatically. |
| Find text | Frequent within documents | Native toolbar search, Edit menu and keyboard | Search the focused revision, draft, Preview, Chat transcript or review preview. Keep replacement in the editable draft. |
| Copy | Frequent within examples | Edit menu, keyboard and code panel | Copy an entire sample from its own header or a selected excerpt with the standard command. |
| Appearance | Occasional across windows | More → Appearance and View → Appearance | Reflect the selected mode in every window, including Auto when following macOS. |
| Inspect media | Contextual | Hover/focus controls on that item and detached native window | Preserve the reading place and hide unused controls. |
| Open in editor, Share, Properties | Occasional document-level commands | More (…) and File/View menus | Reuse the editor list and macOS Share menu. Disable commands that lack an original file or document properties. Keep the properties popover reachable in compact windows. |
| Print, text size, full screen | Infrequent | File/View menus and macOS standard shortcuts/window controls | Keep global preferences and system actions off the reading canvas. |
| Manage an annotation | Contextual | Passage marker, Notes detail, row menu and Review menu | Open the specific comment directly. Confirm deletion and protect unsaved edits. Keep resolved comments available in Notes. |
| Prepare Review / Check Changes | At handoff and on return | Notes footer and Review menu | Promote checking when reviewed files change. While an agent waits, promote previewing feedback for that file. |
| Verify a request | Repeated after handoff | Review sheet | Group requests and other edits separately. Keep the request visible above the evidence and place decisions below it. Advance to the next unchecked item. |
| Compare File | When a passage needs context | Beside the evidence | Preserve the selected request underneath a full comparison. Show raw source first. |
| GitHub and agent delivery | Explicit, destination-specific | After selection | Preview the outgoing content. Keep decision records and local response imports separate from delivery. |
| Show/hide inspector | Frequent when changing workspace width | Native trailing inspector toggle and View menu | Directly adjacent to the pane it controls. |

These positions follow Apple’s [toolbar grouping](https://developer.apple.com/design/human-interface-guidelines/toolbars), [split-view selection](https://developer.apple.com/design/human-interface-guidelines/split-views), [pop-up selection](https://developer.apple.com/design/human-interface-guidelines/pop-up-buttons), [segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls), and [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) recommendations. The menu bar is the complete, named command surface for a first-time user; frequent controls also appear in context, with native hover help. Do not make a menu-only command inaccessible when a pane is hidden or require a user to remember a symbol.

## Updates and support

Settings (⌘,) shares appearance and size with View. In the direct build, it also exposes the starting assistant for new chats, signed tool detection and setup, sharing for each external assistant and the update schedule. The application menu retains the manual version check. Keep background failures silent. Present a newer version only when the user can act on it. The download requires a choice and Finder handles the final replacement. Help contains the reader guide and the report action. Opening an issue form is separate from filing the report, with an explicit diagnostic preview before leaving the app.

## State consistency

| When the user… | The interface must… |
| --- | --- |
| Opens a clean document | Display the reader, title/path, matching file selection, outline, properties and notes. |
| Selects a changed file | Compare at the selected baseline unless an explicit Read choice applies in an ordinary file list. Update the title, path, status, labels, outline and file selection together. |
| Chooses a clean file from All files, Recents or Favorites during review | Return to reading that file, without forgetting review preferences. |
| Opens an empty folder | Focus the file list. Keep the sidebar toggle and available PR command. Show the document toolbar once a file opens. |
| Renames or trashes a local document | Bind the sheet to a verified file version. Refresh open readers, history, sharing, notes and sidebar shortcuts together. Return to a valid destination after Trash. |
| Returns to an unsent question | Restore matching draft text in a fresh conversation in the same tab. Require a deliberate send. |
| Creates a document in Files | Start writing immediately in the selected folder’s context. Keep any open file or review in its existing tab. |
| Enters Edit | Focus the sole writer for the file. Map the source selection when available and keep the originating tab’s history. |
| Selects another file in Edit | Navigate in place when saved. While unsaved or saving, open another readable local file in a new tab and leave the draft intact. |
| Leaves Edit | Resolve unsaved changes first. Cancel restores focus to the draft. Read and Compare show saved content. |
| Changes baseline | Invalidate old file badges and the old comparison together; show progress, then update both from the same comparison or explain failure. Do not present stale changes as if from the newly selected target. |
| Opens a renamed or deleted document | Retain its identity and earlier path. Show an explicit absence state rather than a blank or fictitious empty document. Never offer an editor or share action for an unavailable local original. |
| Switches rendering or layout | Preserve the comparison versions and relevant reading position; rebuild the geometry from the mounted views; show each pane’s actual selection and the shared menu’s mixed state when needed. |
| Scrolls or navigates a change | Keep linked snapshots synchronized by their landmarks, with connectors following the actual lines. The change navigator and outline must refer to the displayed snapshot. |
| Follows a link, heading or history entry | Restore the destination and reading/review context; keep current file and path consistent; leave the preceding state intact if navigation cannot succeed. |
| Hides or shows a sidebar | Preserve the chosen tab, file-filter intent and relevant selection. Do not open a hidden sidebar just because data refreshed. |
| Switches commenting intent | Keep the current document and comparison. Seed new comments from that window’s intent. A save leaves the chosen mode and user-selected sidebar intact. |
| Starts a file review | Keep changed files visible, prefer the current changed document and otherwise choose the first change. A later selection supersedes pending navigation. |
| Receives an agent request | Protect drafts, reject overlapping requests and present the document’s feedback preview before any return. |
| Enters or leaves review | Preserve the regular reader’s position/selection; reflect the mode in its command state. Map notes to their originating revision. Do not mix the two selections. |
| Closes a review sheet | Restore the reader menus and the active comparison with its viewport. Keep decision status in sync with Notes. |
| Opens or dismisses a sheet/popover | Bind actions to their originating document and version; prevent stale modal submissions and dismiss stale metadata/action detail when the context changes. |

The window controller owns the active destination, the review session owns the pinned comparison and its presentation, and sidebar components render their current models. A data refresh is not a user selection. Each asynchronous result must match the request identity and active repository before publication. Keep hidden state and visual state in agreement; assert positive mounted frame dimensions, visibility, content and reachability after repeated transitions rather than only testing the view model.

## Review sheet

Use a native resizable sheet with a stable request list and detail pane. Start with a localized overview grouped by file. Keep IDs and instructions available in Markdown. Use paired At handoff and Now excerpts at widths of 780 points and above. Stack them below that threshold. Keep both versions selectable in reading order. Mark the differing text with strikethrough and underline as well as tint. Preserve the independent full-file comparison and history when returning to the sheet.

## Design review

Exercise the default 1200 pt window, a 940 pt window, and the 520 pt minimum. Use a long repository name, a nested file, and German labels. Check light and dark appearance and keyboard-only operation. Collapse and reopen both side panes. Check the outline against the displayed revision. Open and dismiss the review list, exercise both inline modes and all four pairs of split rendering settings, verify equal reading panes, precise connector endpoints after text reflow, empty anchors and clipping, and scroll both directions across inserted and deleted content. Click a connector and navigate with the keyboard. Resize through the shared-header threshold, verify sidebar footer access, select text to enable comments, and check that the document remains readable and the command layout remains stable. Open Document properties from both More and the View menu, then confirm the current selection and scroll position.

[Apple Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) · [Apple Path Controls](https://developer.apple.com/design/human-interface-guidelines/path-controls) · [Apple Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars) · [Apple Split Views](https://developer.apple.com/design/human-interface-guidelines/split-views) · [Apple Segmented Controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls) · [Apple Writing](https://developer.apple.com/design/human-interface-guidelines/writing) · [Apple Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

## Editing and multiple documents

A native tab has one reader and its own history. Group readers by project using AppKit’s [automatic tabbing mode](https://developer.apple.com/documentation/appkit/nswindow/tabbingmode-swift.property). Use explicit tab or window placement for the corresponding file commands. New Document reuses an empty reader or opens a project tab and focuses the draft. Keep its folder visible and use it as the initial Save location. The [macOS interaction review](native-review.md) explains the file and mode transitions.

Mount the writer in the center pane. Keep Files available. Show the unsaved outline in the inspector and put the insertion point at the selected heading. Keep editing and reading inspector state separate. Make room for Preview by temporarily hiding Outline, then Files if necessary. Restore those panes when Preview closes. Preserve the same mode control and use AppKit toolbar grouping, overflow, semantic colors and [Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/310/) on supported systems. Keep text on a solid semantic background. Use the same typography as Read for Live prose. Reveal nearby syntax for editing and keep exact source available.

Use the system Open panel for [Finder Favorites](https://support.apple.com/en-gb/guide/mac-help/mchlp2803/27/mac/27) and native save panels for destinations. Reuse [TextKit search](https://developer.apple.com/documentation/appkit/nstextfinder) in the draft and read-only previews. Keep undo local to each draft. Label progress indicators, reserve Escape for cancellation and keep destructive review actions off the default Return key.
