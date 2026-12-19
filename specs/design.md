# Native reader design

The document is the largest and most legible surface. Readers can navigate to a document, read it, and review local edits or branch changes in the same window. The reading position and selection survive entering or leaving comparison.

## Window hierarchy

| Region | Purpose |
| --- | --- |
| Unified toolbar | Files visibility and history lead. The filename identifies the document. Review actions sit together, followed by Editor, Share, Document Properties and the outline toggle. |
| Leading sidebar | Files shows the repository hierarchy with named change states. All files and Changed files show the same folder structure. Selecting a changed file opens its comparison. Notes revisits comments and highlights. The comparison footer shows the reviewed branch and baseline, with full refs and commits in accessible help. |
| Reading surface | A path row spans the center pane. One centered reading column or two equal comparison columns with a 44 pt connecting gutter keep the document dominant; side by side is the initial review layout. Retain the renderer’s body typography, heading hierarchy, and adaptive table layout. |
| Trailing outline | A resizable, independently collapsible pane lists the headings of the rendered version. Selecting a heading jumps in the center pane. |
| Review controls | Two independent, icon-only segmented controls select rendering and comparison layout. The change counter, previous/next actions and list sit to their right. Share the breadcrumb row at sufficient width; preserve a separate path row in a smaller window. |
| Document Properties | The Info button and View menu open a popover. Align short keys and values. Let nested content expand, and wrap multiline values. A property change opens the same popover with a version selector. |

## Component rules

- Use standard macOS controls and SF Symbols for immediate toolbar commands. Text labels identify destinations, choices, and menu commands. Give icons meaningful accessibility names and tooltips with the same vocabulary.
- Keep toolbar action sizes stable across hover, selection, and enabled states. Let macOS manage overflow. Keep the corresponding commands in the menu bar and preserve keyboard shortcuts.
- Place the breadcrumb in the document pane header. Use visible native text buttons for folders and a distinct current filename; expose the full route through tooltip and accessibility value. Collapse earlier ancestors into a native overflow menu when space decreases.
- Start with a wide three-pane window. Constrain the two side panes, protect the central width, and let either side collapse independently. Keep the outline and files accessible through the View menu and native toolbar controls.
- Use semantic system surfaces and labels in light and dark appearance. Reserve accent color for the active state and change colors for revisions. Mark additions with underlining and removals with strikethrough so the comparison remains readable without color cues.
- Use 8 pt for related controls, 12 pt for compact panel insets, 16 pt for comfortable padding, and 24 pt or more around reading content. Constrain widths before reducing type. Use compact SF Symbol segments for independent review choices, with explicit accessible segment labels and tooltips. At narrow widths use the full row for these groups and change navigation.
- Use plain language in the reading and review controls. Keep source syntax in Markdown view. Use **Since the last commit** for local edits and **Compare with** followed by the target branch for branch review. Keep repository selection in a sidebar footer and provide a View submenu if the sidebar is closed. Use **Previous** and **Current** to identify the two side-by-side versions, and **Previous change** for navigation. Use narrow red/green margin marks adjacent to edited content. In the split, use subdued curved connections with distinct tapered insertion/removal anchors and a blue replacement band edged in red and green. Emphasize only hovered or selected bands. Keep them within the scrollable area below the version headers. Retain textual descriptions in the change list and avoid merge-action arrows because review is read-only.
- Prefer temporary views for short contextual details. Properties and the change list close with Escape. Keep the relevant action reachable from the window and menu even if its toolbar item moves into overflow.

## Intent, frequency and placement

The reader has two primary tasks: read and navigate documentation, or examine revisions. The same file navigator and outline serve both tasks. Review is an explicitly marked presentation of a document, not another document browser. Each command has one owner; its toolbar, menu and keyboard entry points must invoke the same transition and report the same availability.

| Intent | Typical frequency | Home | Rationale |
| --- | --- | --- | --- |
| Open a file or folder, reopen recent | Start of a reading session | File menu, native chooser, Finder | Opening is a window-level action rather than an unexplained new-document button. |
| Show Files, Back/Forward | Frequent during browsing | Native leading toolbar, Navigation/View menus | Navigation belongs in one familiar group. Back and Forward remain stable and communicate whether a destination exists. |
| Choose file, reveal folder | Frequent | Leading sidebar, clickable breadcrumb | Both point to the same hierarchy. The breadcrumb is persistent context, not a second file browser. |
| Navigate headings | Frequent within long documents | Trailing outline, document heading links | Keep the document dominant and make contents independently collapsible. Keep the current selection understandable even if focus is in the document. |
| Show/Hide Changes | Frequent when reviewing a repository | Document toolbar, View menu | A stable, labeled and visibly selected mode switch; availability depends on the active document, not on the last async result. |
| All files / Changed files | Frequent during review | At the head of Files | Filters the existing hierarchy, not the reading surface. Show the effective selection and a clear loading/empty state. |
| Choose review baseline | Infrequent relative to file selection; usually once per review | Sidebar footer and View submenu | Applies to the repository, not a single document. Keep it close to the affected file list; do not repeat it above both revisions. |
| Rendered / Raw; Side by side / Inline | Occasional but important in review | Compact independent controls in the document header and checked View commands | One choice per group. These change presentation, not what is compared. Use meaningful symbols, tooltips and accessible segment descriptions. |
| Previous/Next change, change list, connector | Repeated in review | Review header and directly between passages | Navigation belongs with changes. The list supplies text and an equivalent path for non-pointer input; do not expose fake merge actions. |
| Add comment / highlight | Contextual when reading | Add Comment toolbar icon and Review menu | One prominent entry point, enabled only for an annotatable selection; associated action tooltip explains why it is unavailable in comparison. |
| Find and copy | Frequent within documents | Native Edit menu/Find bar/keyboard; code copy on the panel | Standard system commands do not need duplicated persistent buttons; copy belongs to the code being copied. |
| Inspect media | Contextual | Hover/focus controls on that item and detached native window | Preserve the reading place and hide unused controls. |
| Open in editor, Share, Properties | Occasional document-level commands | Trailing document action group, File/View menus | Use familiar macOS symbols, native chooser and sharing picker. A metadata popover is attached to its own button. |
| Print, appearance, text size, full screen | Infrequent | File/View menus and macOS standard shortcuts/window controls | Keep global preferences and system actions off the reading canvas. |
| Edit, attach, delete annotation | Contextual | Notes detail and Review menu | Act on the selected note, not the selected file. Read-only during snapshot review; destructive commands must never target a stale selection. |
| Show/hide outline | Frequent when changing workspace width | Native trailing inspector toggle and View menu | Directly adjacent to the pane it controls. |

These positions follow Apple’s [toolbar grouping](https://developer.apple.com/design/human-interface-guidelines/toolbars), [split-view selection](https://developer.apple.com/design/human-interface-guidelines/split-views), [pop-up selection](https://developer.apple.com/design/human-interface-guidelines/pop-up-buttons), [segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls), and [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) recommendations. The menu bar is the complete, named command surface for a first-time user; frequent controls also appear in context, with native hover help. Do not make a menu-only command inaccessible when a pane is hidden or require a user to remember a symbol.

## State consistency

| When the user… | The interface must… |
| --- | --- |
| Opens a clean document | Display the reader, title/path, matching file selection, outline, properties and notes. |
| Selects a changed file | Enter review and compare that file at the selected baseline. Update the title, path, status, labels, outline and file selection together. |
| Chooses a clean file from All files during review | Return to reading that file, without forgetting review preferences. |
| Changes baseline | Invalidate old file badges and the old comparison together; show progress, then update both from the same comparison or explain failure. Do not present stale changes as if from the newly selected target. |
| Opens a renamed or deleted document | Retain its identity and earlier path. Show an explicit absence state rather than a blank or fictitious empty document. Never offer an editor or share action for an unavailable local original. |
| Switches rendering or layout | Preserve the comparison versions and relevant reading position; rebuild the geometry from the mounted views; keep both options checked accurately. |
| Scrolls or navigates a change | Keep linked snapshots synchronized by their landmarks, with connectors following the actual lines. The change navigator and outline must refer to the displayed snapshot. |
| Follows a link, heading or history entry | Restore the destination and reading/review context; keep current file and path consistent; leave the preceding state intact if navigation cannot succeed. |
| Hides or shows a sidebar | Preserve the chosen tab, file-filter intent and relevant selection. Do not open a hidden sidebar just because data refreshed. |
| Enters or leaves review | Preserve the regular reader’s position/selection; reflect the mode in its command state. Notes are not editable against historical or synthetic comparison text. |
| Opens or dismisses a sheet/popover | Bind actions to their originating document and version; prevent stale modal submissions and dismiss stale metadata/action detail when the context changes. |

The window controller owns the active destination, the review session owns the pinned comparison and its presentation, and sidebar components render their current models. A data refresh is not a user selection. Each asynchronous result must match the request identity and active repository before publication. Keep hidden state and visual state in agreement; assert positive mounted frame dimensions, visibility, content and reachability after repeated transitions rather than only testing the view model.

## Design review

Exercise the default 1200 pt window, a 940 pt window, and the 520 pt minimum. Use a long repository name, a nested file, and German labels. Check light and dark appearance and keyboard-only operation. Collapse and reopen both side panes. Check the outline against the displayed revision. Open and dismiss the review list, exercise all four combinations of rendering and comparison layout, verify equal reading panes, precise connector endpoints after text reflow, empty anchors and clipping, and scroll both directions across inserted and deleted content. Click a connector and navigate with the keyboard. Resize through the shared-header threshold, verify sidebar footer access, select text to enable comments, and check that the document remains readable and the command layout remains stable. Open Properties from both the toolbar and the View menu, then confirm the current selection and scroll position.

[Apple Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) · [Apple Path Controls](https://developer.apple.com/design/human-interface-guidelines/path-controls) · [Apple Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars) · [Apple Split Views](https://developer.apple.com/design/human-interface-guidelines/split-views) · [Apple Segmented Controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls) · [Apple Writing](https://developer.apple.com/design/human-interface-guidelines/writing) · [Apple Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
