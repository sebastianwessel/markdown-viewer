# Reading Markdown on macOS

## Open a file

Copy **Markdown Viewer.app** into Applications and open it. On launch, choose one or more Markdown files in the file picker. With the app open, use **File → Open…** (⌘O) to open another document. **File → Open Recent** lists recently opened files. **File → Show in Finder** selects the active document in its folder. Opening a document that already has a window brings that window forward. You can also Control-click a file in Finder and choose **Open With → Markdown Viewer**.

To make it your default reader, select a Markdown file in Finder, press **⌘I**, expand **Open with**, select **Markdown Viewer**, and click **Change All…**. Finder applies the choice to the file type shown in Get Info.

## Reading appearance

Choose **View → Appearance** to follow macOS or pick Light or Dark. Choose **View → Text Size** to change the reading size. These choices apply to open documents and are remembered the next time you launch the app.

The reading column stays centered in wide windows. In a narrow window, a table can switch to labeled rows so a long cell can wrap beneath its own header. Quotes and alerts have a leading rule. Headings, paragraphs, lists and code use different spacing to keep related material together.

Task lists show checked and unchecked boxes. To change a task, edit its `- [x]` or `- [ ]` marker in the original file. Give a fenced code block a language such as `swift` to see syntax colors. Choose **Copy** in the block header to copy the entire example, including indentation and line endings. A checkmark confirms the copy. You can also Control-click the code or place the selection inside it and press **⇧⌘C**. Use **⌘C** for a selected excerpt. Supported languages include Swift, JavaScript, TypeScript, Python, shell, JSON, YAML, SQL, C, C++, Java, Go, Rust, HTML/XML, CSS, unified diffs, TOML, INI and Dockerfiles. Unrecognized languages use plain monospace.

## Reading a project README

The reader supports reference links, bare web and email addresses, strikethrough, tables, GitHub alerts, footnotes and emoji shortcodes. Select a footnote number to jump to the note, then use its return link to go back. The five alert types include a text label so their meaning is readable in either appearance.

Select a disclosure summary to expand or collapse its contents. README markup can also display keyboard keys, superscripts, subscripts, explicit line breaks, linked image badges and local light/dark picture variants. Open **Document properties** using the info button in the document toolbar or choose **View → Document Properties** to read YAML front matter. Expand nested mappings and lists in the popover. Scroll to reach additional properties and select individual values to copy them. Multiline values wrap in the popover. Site templates, author styles and scripts have no execution environment in the reader.

## Browse repository documentation

Open a repository or docs folder with **File → Open Folder…** (⇧⌘O). The reader opens a README or index at the top level when one exists. If you open a Markdown file inside a Git checkout, the nearest repository is the starting folder. For a standalone file, the starting folder is the one containing it.

Use **Files** on the left to expand folders and open a Markdown document. The tree shows Markdown files and loads subfolders as you expand them. **Notes** shows comments and highlights on the left. The **Outline** pane on the right lists headings for the displayed document or comparison version. Click a heading to jump there. Drag the pane dividers to resize and use the sidebar and outline toolbar buttons or the View menu to show or hide each pane. Click a folder in the breadcrumb above the document to reveal it in **Files**.

Relative links to Markdown files and their headings open in the current window. A relative directory link opens a README or index in that folder when one exists. Use the leading toolbar arrows or **Go → Back / Forward** to revisit your reading position and comparison context. **⌘F** searches the current document and **⌘G** moves to the next match.

## Inspect images and diagrams

Move the pointer over an unlinked image or Mermaid diagram to reveal its controls. They float over the image and disappear when the pointer leaves. Tabbing to the media also reveals them for keyboard navigation. Zoom with **+** and **−**, a pinch, or ⌘ and the scroll wheel. Drag to pan the enlarged content. Double-click or choose **Zoom to Fit** to see the whole item again. Ordinary scrolling over inline media continues to scroll the document. On a small image, open the ellipsis menu for the same actions. You can also Control-click media.

Choose **Open in Separate Window** to inspect the item alongside the document. The inspector centers the whole item and fits it to the available space as you resize the window. After zooming manually, use **Zoom to Fit** to resume automatic fitting.

Use the item's **Toggle Full Screen** control to fill the screen. If you enter from the page, leaving full screen takes you back to the page. If you enter from a separate inspector, leaving full screen takes you back to that inspector.

With the media canvas focused, use the arrow keys to pan, **+** or **−** to zoom, **0** to fit, and **F** for full screen. **O** opens inline media in a separate window. Images wrapped in a Markdown link open their link.

Keep relative image files alongside the Markdown file or in one of its subfolders. For example, `![Trail profile](Assets/Trail%20profile.svg)` refers to an image inside an adjacent Assets folder. Write diagrams in fenced code blocks labelled `mermaid`. Supported diagrams render locally and stay sharp when enlarged. If the native renderer cannot interpret a diagram, the reader displays its source. Mermaid styling and interactive directives have limited support.

Documents can also include remote HTTPS images. The reader and Quick Look fetch these automatically, so the image host can see the request and your IP address. Remote images larger than 10 MiB, failed requests, and redirects to non-HTTPS addresses are not displayed. Other document content remains readable when an image is unavailable.

## Highlight and comment

Select a passage, click **Add Comment** in the toolbar (⇧⌘M), enter your comment, and choose **Save**. A speech bubble appears beside the passage. Click the bubble to see the full comment in the sidebar. If several comments share the same line, the bubble lets you choose one. For a plain highlight, select the passage and choose **Review → Highlight Selection**. Repeating the highlight on an already annotated passage opens its existing note. Return to reading before editing notes; review snapshots are read-only.

For a file named `Notes.md`, the reader stores highlights and comments in `Notes.md.review.json` in the same folder. Keep the two files together when moving or sharing the review. The folder must be writable to save a note. Select an annotation in the sidebar and use **Edit Comment…** or **Delete Annotation** from the **Review** menu to update it. After editing the Markdown externally, close and reopen the document. The reader looks for the selected passage and its surrounding text. If it cannot identify the passage confidently, the note stays in the sidebar. Select the unavailable note in the sidebar, select its intended passage in the document, then choose **Review → Attach to Selection**.

## Open in an editor

On first use, **Open in Editor** in the toolbar shows the editor list. After choosing an editor, click the icon to open the current Markdown file in that editor. Use the arrow or **File → Open in Editor** to pick another one. The hover help names the remembered editor. **Choose Editor…** lets you browse for an application.

## Review Git changes

Files in a Git checkout show their change state directly in the tree. Choose a changed file to open its comparison, or click **Show Changes** (+/− icon, ⇧⌘D) in the toolbar for the current document. A clean file selected in All files returns to reading. Showing Changes preserves your sidebar visibility and Files/Notes choice. **Since the last commit** shows staged and unstaged edits together. When other branches are available, choose the pull request’s target, such as `origin/main`, in the footer at the bottom of the Files sidebar (or View → Comparison baseline when the sidebar is hidden). The reader compares the checked-out commit with its last common commit on the target branch. The version labels identify the two versions in view. The menu uses local branches and remote-tracking branches you have already fetched.

Two independent icon groups beside or below the breadcrumb control comparison. Hover for their names, or use the **View** menu.

- **Rendering:** choose Rendered Markdown (document icon) for formatted content or Raw Markdown (code icon) for Markdown syntax.
- **Comparison layout:** choose Inline comparison (single rectangle) for additions underlined and removals struck through in one document, or Side-by-side comparison (split rectangle, the default) for the earlier version on the left and current version on the right.

Curved connections between the two pages show exactly which passages correspond. Green bands widen toward newly added content; red bands taper toward where text was removed; blue bands connect replacements, with red on the earlier edge and green on the current edge. A short endpoint marks a missing or offscreen counterpart. Changed words within comparable replacements have stronger highlighting. Code panels of the same language highlight changed lines while preserving the original syntax colors and unmodified lines. Hover a band for its description and click it to jump to the change, or use the change list and arrow buttons. Red and green margin marks also identify removed and added content. The sides scroll together using matching change locations; large changes and differently wrapped content may not align exactly line for line. An absent version is labeled. Relative image files load from the working copy. Both presentation choices stay selected when you navigate to another document. Back and Forward remember the review baseline and reading context of the destination.

Use the arrows or the change list to jump between changes. A Document Properties change opens the header popover with both metadata versions. **Changed files** at the top of **Files** filters the folder hierarchy to added, changed, renamed, and deleted Markdown files for the selected comparison. Selecting a file opens its comparison and keeps the selected target. Use **View → Refresh Changes** after saving local edits, committing, or fetching an updated target branch. While loading, the comparison reports progress instead of showing the preceding file’s revisions, and the tree updates to the selected target. Click **Hide Changes** or press **⇧⌘D** again to return to reading. The original reading position is restored. Files unavailable in the working copy can still be reviewed using Git, but Open in Editor and Share are unavailable for them.

## Print and share

Choose **File → Print…** (⌘P) for a paginated copy of the rendered document. The print panel previews the result and offers paper size, scaling and **PDF → Save as PDF**. Printing includes document properties and the contents of disclosures, and leaves your reading position intact. In a ready comparison, Print renders the current snapshot (or the earlier snapshot if the file was removed), not the combined change markup or a different working-copy version.

Click **Share** in the toolbar or choose **File → Share** to send the original Markdown file using an available macOS service such as Mail or AirDrop. To send a self-contained rendered document with its images, save a PDF from the print panel.

## Preview in Finder

Select a Markdown file and press **Space** to request a Quick Look preview. Press **Space** again to dismiss it. If Finder shows source text, check whether the Markdown Viewer Quick Look extension is enabled in System Settings. Search Settings for “Extensions” to locate the controls on your version of macOS. Quick Look shows disclosure contents expanded and omits the copy and media controls. It displays text and local media first. Images linked over HTTPS can appear as they download. Open it in the app to inspect media or work with annotations. Finder manages preview providers separately from the default app. If a local image appears in the reader but is missing in Quick Look, the preview extension may only have access to the Markdown file. Open the document in the app to view its adjacent assets.
