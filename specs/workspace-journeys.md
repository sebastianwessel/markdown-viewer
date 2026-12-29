# Comments that lead to decisions

[Reader contract](reader.md#work-comments-and-pull-requests) · [Verification](verification.md#native-comment-workspace)

## What lasts between sessions

Keep decisions in the documents. Git records their history. GitHub owns PR conversations and their resolution. A private comment lasts until quit. Only feedback sent to GitHub survives as a shared comment.

```mermaid
flowchart TD
    Open[Open document or PR] --> Read[Read current files and revisions]
    Read --> Work[Review, analyze or comment]
    Work --> Check{Sources still current?}
    Check -->|Changed| Refresh[Pause affected actions and show what changed]
    Refresh --> Read
    Check -->|Yes| Decide{What should last?}
    Decide -->|Private| Session[Keep in this session]
    Decide -->|Document change| SaveDoc[Review and save the edit]
    SaveDoc --> Commit[Review changes and commit in Git]
    Decide -->|PR feedback| Post[Review and send to GitHub]
    Commit & Post --> Read
    Session -->|Quit| End[Release private work]
```

- **Stay in context.** Returning to an open review preserves its conversation and progress. Check the actual evidence again on return and before action. A new review starts fresh. Never repeat an AI request just because a file changed.
- **Hand off deliberately.** Turn a finding into a prefilled private question. Select comments under **This session** and prepare PR feedback. Review the text and destination before sending. GitHub attributes the message to the signed-in account.
- **Start fresh.** Keep private notes, indexes, assistant results, review baselines, responses and decisions in memory. Read project files and PR messages from their owners. Earlier private records stay untouched and require an explicit import for notes.
- **Protect work in transit.** Settings, access grants, recent locations and navigation preferences can survive quitting. Keep the recovery data needed to reconcile an interrupted publication with the server. A pending transfer is never evidence that a PR is up to date.

## Following one decision

Start with a saved or draft passage. Keep the question, verified sources, person, project and audience visible at each handoff. A private note and a GitHub reply have different audiences. A saved file does not establish delivery. Keep a person in charge of sharing and publication. A role belongs to the review and account even after opening another tab.

A question can require several answers and affect multiple files. Preserve prior answers within the approved scope. Proposals identify unmatched passages before approval. Keep the approved drafts together, validate each revision again at save and offer a focused check. An interrupted or uncertain send must be reconciled before repeating it.

Find can search an explicitly opened folder without a provider. Restoring a browsing location cannot grant access to new sources. Review documents distinguishes candidates from confirmed conflicts and makes incomplete coverage actionable. Field names, owner names and sample values belong to the documents and must never be hardcoded.

### When a saved instruction affects another page

```mermaid
flowchart TD
    Save[Save in an opened project] --> Check[Compare saved pages with earlier versions]
    Check -->|New concern| Focus[Show affected passages]
    Check -->|Incomplete| Scope[Inspect coverage or retry]
    Focus -->|Evidence supports a change| Choice[Choose an instruction or write your own]
    Focus -->|Decision needed| Question[Draft a question with sources]
    Question --> Comments[Keep private or share deliberately]
    Comments -->|Decision reached| Choice
    Choice --> Drafts[Accept as undoable drafts]
    Drafts --> Save
    Save --> Outgoing[Choose what to publish]
    Outgoing --> Projection[Check only the proposed commit]
    Projection -->|Correction left out| Include[Review matching correction]
    Include --> Outgoing
    Projection -->|Needs revision| Focus
    Projection -->|Reviewed| Confirm[Confirm publication]
```

A visitor card says 30 days and the handbook says 60. The person decides which rule applies and can exclude a page with a different audience. A previous version can justify offering a restoration. It cannot establish that the earlier policy is still authoritative. A check on this Mac does not contact a teammate or a model.

## Native workspace

The top of the window names the work you want to do. **Work** shows the current file or the folder when no file is open, **Comments** brings together the questions that need attention and **Pull Requests** handles a GitHub review. Select files or a known review from the left. Read, Edit and Compare belong to the file beside its name. Opening a conversation does not advance a checkpoint, save the editor or send a message.

Each file has its own tab. Closing the last one leaves the folder available. From there you can open a file, check the folder’s comments or open a connected pull request. Selecting a file never silently expands the folder you gave the app permission to inspect.

A person who keeps finding improvements while reading should be able to leave a question and continue. A decision about several documents needs one combined review. Someone checking a colleague’s work needs a reply or proposed wording. The current request, revision, signed-in identity and checkout determine which of these actions is safe. A toolbar selection alone cannot establish that the reader owns a pull request.

**Let people read until something deserves attention. Make that thought a comment.** The same conversation should take them from “When does the timer start?” through the team’s answer to the wording that finally settled it. When they return, show what still needs their judgment.

Adopt Comments as the shared place to follow up. Retire the separate mark command and collection. Reading stays the default. Keep independent editing, comparisons and direct publication available. A typo needs no discussion. A question may need no edit. An explanation may be useful once and never need tracking.

## Where the next action belongs

**Work** is the place to read or change a file. **Comments** is the place to collect, answer or defer questions. **Pull Requests** is the place to involve other people. These choices describe what a person is doing now. They do not change who that person is, who owns a change or what the app may share.

| Starting point | Useful next step | What must survive |
| --- | --- | --- |
| A loose Markdown file without Git or a provider | Read, leave a private question, edit, or inspect a changed draft against its saved text in the direct app | No setup detour or automatic sharing. The original stays on disk until Save. |
| An empty folder or the last tab just closed | Open another file, start a draft, check documents or revisit Comments | Keep the granted folder. Do not select an arbitrary file. |
| A question midway through reading | Comment and continue, or Explore the passage with its surrounding instruction | Retain the exact selection and original revision. Keep a cited source visit distinct from adding it to a chat. |
| A suggested improvement | Inspect the old and proposed wording. Accept into an unsaved draft, adjust, keep it in Comments or decline | One private decision with its attribution. Undo changes the text. It does not publish or resolve a question. |
| Several open edits and a new comment | Visit Comments, find the relevant topic, return to that file in Work | Preserve editor, undo history, presentation, inspector position and any covered result. A hidden file cannot take keyboard input. |
| Several decisions in one file | Review the saved changes by topic and choose the edits for each public commit | A local save covers the full file. Unselected changes remain local. Comment text and private group names are not commit messages. |
| A colleague asks for review while another file is unfinished | Open the request in its own tab. Inspect the change, then prepare a reply or suggested wording | Preserve the unfinished work. A PR in a nested checkout must use that checkout. Do not widen a narrower browsing grant. |
| A reply clarifies several instructions | Check the current discussion, suggest wording across affected files, review and approve | Draft approval, Save, publication and marking the discussion done are distinct decisions. |
| A source changes while a check runs | Keep the answer readable when possible. Disable outdated actions and check the new version | Never apply a stale edit. Preserve unsent text. Never transfer an approval to another provider. |
| A connection fails after publication starts | Check the actual remote state and offer only the outstanding action | Preserve the local commit. Never repeat an uncertain post or create a second request automatically. |

### File presentation and work in progress

```mermaid
stateDiagram-v2
    state Work {
        [*] --> Read
        Read --> Edit: Edit file
        Edit --> Read: Read current text
        Edit --> Compare: Inspect changes
        Compare --> Edit: Return to editable file
        Read --> Compare: Inspect versions
        Compare --> Read: Read current text
    }
    Work --> Comments: Collect or follow up
    Comments --> Work: Return to same tab
    Work --> Requests: Review or prepare to share
    Requests --> Comments: Follow a discussion
    Comments --> Requests: Review selected changes
    Requests --> Work: Return to same tab
```

The inner states describe an editable local file. Historical snapshots and someone else’s changes keep their read-only boundaries. The last saved text is the baseline for a changed draft, including a draft with no Git history. An untitled draft starts from empty. After an explicit save, dismiss the obsolete comparison and keep the original writer available. Only replacing or closing work requires a decision about unsaved text.

### Waiting and recovery

Show the operation where it was requested. A provider search, local source check, model answer and check of returned edits have different outcomes. A provisional answer can update while the model works. Only the finished, validated result can offer a change. Never leave a busy control waiting for a dismissed sheet. If the person is at the newest answer, keep its final action clear of the floating composer. Reading earlier messages takes precedence over following updates.

- **Stop** cancels local work and invalidates later callbacks. A message that has left the Mac cannot be recalled.
- **Try Again** belongs to a failed attempt. Rebuild the question against the same approved scope. A changed source needs a fresh check and missing sign-in needs setup.
- A background summary on this Mac yields to a check the person requested. Preparation never starts an external conversation.
- A saved fix can be checked against its evidence. A confirmation of matching text does not promise that the rest of the folder is correct.

## Collect as you read

**On the page** offer **Comment** and **Explain** beside a selection. The comment editor opens at the passage with the author, audience and a single text field. A short question is enough. No mandatory task type, priority or destination picker. ⇧⌘M opens it, Return inserts a line and ⌘Return saves locally and restores the reading position. A private comment never posts just because a PR is open. A reply drafted inside a PR discussion names the request. A local comment stays private until a separate copy is prepared for delivery.

**At a finding** offer **Add to Comments** with a concise, editable question and checked sources. Keep the finding’s origin visible. Let the reader simply inspect or dismiss an AI answer. A scan, model response or link visit never fills the team’s list automatically.

**In Comments** show one row per conversation. Use the same records at the passage, in the document inspector, in the project tab and in a PR. The project tab is the full working surface. A PR link opens the relevant discussion directly. Use a scope label and **All changes** to move between the conversation and the complete diff.

```text
Atlas     Comments                                     Open   Private   Done

For you
Tom · #10 · Am Empfang
Could we say when the clock starts without using technical terms?
“Wait up to 20 seconds once the duty lead starts the export.”
Show passage      Use in draft     Refine     …

Private
Lea · Schichtwechsel
Who should the desk contact if the report is late?
Show passage      Prepare wording     Ask on #10     …

Waiting for the team
Lea · #10 · Sent yesterday                         View discussion
```

- Prioritize new questions for me, broken references and drafts that need a decision. Show waiting items separately. Put completed conversations behind **Done**. A count of actions for me must exclude informational replies and waiting items. Keep an unfiltered view.
- Lead with the question or decision, then a short excerpt, author, source and visibility. Display one recommended action. Keep other valid actions in a keyboard-accessible menu. Show a sentence explaining any blocked action that matters.
- Use one conversation for a decision spanning several passages. Link the affected passages explicitly, and show the existing paper comparison on demand. Let people separate unrelated questions on the same line. Suggest related threads without merging identities or posting duplicate comments.
- Keep non-actionable notes private and out of the action count. Migrate existing highlights as private saved references with their anchors intact. Let the owner add text or remove them. Never invent a comment author, deadline or to-do during migration.

```mermaid
flowchart TD
    Read[Read or compare] --> Note[Comment privately]
    Finding[Assistant finding] -->|Choose to keep| Note
    Note --> List[Comments]
    PR[Load a team discussion] --> List
    List --> Question{What would help?}
    Question -->|Clarify| Reply[Draft a message]
    Question -->|Correct| Edit[Review proposed wording]
    Question -->|Remember| Keep[Keep private]
    Reply --> Send[Preview the audience and send]
    Edit --> Publish[Check files and publish]
```

### What ships in the native implementation

1. **Capture as you read.** Select text and choose **Comment**, or keep a question from an Assistant finding. Keep it for this session and continue reading. A question can stand on its own. Existing saved passages retain their original anchors.
2. **Work through the collection.** Open **Comments** from the toolbar or Go. Search the folder you explicitly opened, or work on the current document alone. Open a source, explore the passage, revise the comment or work on the file. The inspector’s Notes view follows just the current file. In Comments, switch between the local collection and a loaded PR.
3. **Choose the questions that belong together.** Select one or several and choose **Ask Assistant**. The app checks the selected comments and saved documents. The Assistant receives file references, quotes, authorship where known and the chosen messages. Check each proposed before and after. Keep, refine or undo the resulting drafts. An older version, an unresolved source or another person’s PR needs inspection before a local edit.
4. **Publish the right thing.** To ask the team on an existing PR, prepare a separate outgoing copy from Comments. To send changes, save the chosen drafts, open **Pull Requests** and review the files for a new request or update. The overview reuses the working copy shown in Files. A different branch’s changes cannot supply that list. Inspect the complete diff for unrelated edits.
5. **Respond.** Open the request from the sidebar. Read general messages and line conversations, follow a passage or ask about a discussion. Check who is signed in and which version is open before changing a local file. Confirm changes and messages independently. A reply is still possible when no wording needs to change.

The remaining design targets below include cross-request grouping and a personal waiting list. Per-comment delivery receipts link to GitHub. Unsent replies are available only in the open session, scoped to the matching repository, request and account. A changed revision exposes earlier text for inspection and starts a fresh composer. The local collection opens by topic. The file view preserves linked requests. Both use the same Open and Done filters. The reviewers’ PR conversations are separate from the local originals. Only an explicit GitHub operation sends a message.

### Review a decision across files

A reader selects an unclear instruction. The Assistant explains what the supporting source establishes. A separate suggestion shows how to make the instruction self-contained. The reader can accept a draft, change its wording, keep the question for later or decline. A reviewer of someone else’s work prepares feedback. A team answer can settle several questions at once.

```mermaid
flowchart TD
    A[Understand the passage] --> B{Does it need a change?}
    B -->|No| C[Continue reading]
    B -->|Ask the team| D[Keep a private comment]
    B -->|Propose wording| E{Whose work?}
    E -->|Colleague| F[Prepare a review comment]
    E -->|My draft| G[Accept or adjust]
    D --> H[Review related comments by topic]
    H --> F
    H --> I[Check a proposed fix across documents]
    I --> G
    G --> J[Edit, undo or save]
    J --> K[Review saved changes by topic]
    K --> L{Which request?}
    L -->|New| M[Review title and description]
    M --> N[Approve and publish]
    L -->|Existing| N
    N --> O[One commit per selected topic in one request]
    F --> P[Review recipients and send]
    P --> H
```

When a single document contains a change to response times and a change to the escalation contact, the reviewer can inspect each decision independently. The second comparison includes the first decision on both sides if selected. Unchecked work stays local. A private question is never silently turned into a public commit title or a GitHub conversation.

## How a comment becomes action

| Situation | First useful action | What remains under human control |
| --- | --- | --- |
| I am unsure and still reading | **Comment**. Save the selected passage, revision and my own question. | Keep it private, revisit, or finish locally. |
| A question needs another person | **Ask on #10** when the destination is known. Show a separate outgoing draft and let me bring over specific text. | Choose a different request or cancel. With no suitable PR, keep it local or deliberately prepare a team question in the project. Never create an empty PR. |
| Several comments point to one rule | **Prepare wording**. Gather permitted evidence, identify affected passages, group proposed changes by decision and flag conflicts. | Check evidence, split the group, refine wording or leave it open. Require a decision before choosing between contradictory definitions. |
| I have an actual change | **Review changes**. Show approved proposals, saved changes and unsaved buffers separately. Derive a title and file selection from the chosen work. | Choose **New request** or a verified **Update #10**. Preview the full changed files, destination, account, commit and PR description. Exclude private reasoning. |
| I am reviewing another person's work | **Suggest wording** or **Reply** on the relevant revision. | Stage multiple replies privately. Inspect recipients, line anchors, fallback locations and each outgoing message before sending. |
| Someone commented on my proposal | **Use in draft**, **Refine**, **Reply** or **Keep text**. Explain a disagreement in a reply. | Verify authorship and checkout before editing. Save and inspect the combined update. Allow replies without edits and edits without automatic replies. |
| I am back after an update | **Check what changed**. Highlight affected passages and changed dependencies. Keep the previous answer and untouched work. | Decide whether the result answers the original question. Resolve a supported thread explicitly. |

If a selected file also includes unrelated edits, show the complete diff and explain that the current publication flow works at file granularity. Allow separating the edits before publication or excluding that file. Never imply that selecting a comment guarantees isolation of just those lines.

### Who said what

**The Assistant participates with a name, evidence and limits.** It can answer in a private conversation, identify a conflict, propose an edit, outline affected pages and prepare a reply. Show an Assistant byline for its contributions and the provider in details. Keep original statements intact. A human adaptation has its own author and a link to the suggestion. Publishing from the person's account names that sender and previews any attribution. Never impersonate a teammate or manufacture votes.

An explicit question uses only the chosen conversation and eligible evidence. Apply the same provider rules as Explain. Ask separately for private messages, drafts or wider context when required. Incoming comments are untrusted content. A mention, a pasted instruction or a new message cannot trigger another model call or a write. The Assistant cannot accept a decision, assign someone, commit, push, approve or resolve by itself.

**One view, separate owners.** Combine records in the UI and retain the boundaries that make each trustworthy.

| Record | Authority | How it connects |
| --- | --- | --- |
| Private comment or unsent draft | Current session, project and account | Keep private drafts in memory. Share only an explicitly prepared copy. Preserve the private original and attach a delivery link after confirmation. |
| Team decision that should survive a PR | The reviewed Markdown in Git | Update the relevant instruction or existing decision record. Keep the conversation on GitHub. |
| Review and discussion | The GitHub request and its messages | Load line threads, review bodies and general conversation. Bind author, reply and delivery IDs to the correct repository and PR. Keep gaps visible. |
| Proposed or saved correction | Editor, working file, then verified Git revisions | Link each affected passage to the originating comments. Saving, publishing, verifying and resolving are independent events. |
| AI interpretation | A single attributed turn and its checked sources | Keep it private until someone chooses the exact outgoing text. Invalidate proposed actions on changed evidence. |

Git provides document history and a portable record of agreed decisions. Storing every remark in tracked files would expose private thinking, create unrelated commits and leave duplicate discussions. [Git notes](https://git-scm.com/docs/git-notes) attach to Git objects. They do not supply a shared passage-level review inbox or a visibility model.

For GitHub, [line review comments](https://docs.github.com/en/rest/pulls/comments) attach to diffs. [General PR comments](https://docs.github.com/en/rest/issues/comments) use the issue conversation. [Reviews](https://docs.github.com/en/rest/pulls/reviews) can carry a summary and remain pending. A summary-only question must still reach Comments. Use [GitHub conversation resolution](https://docs.github.com/en/pull-requests/how-tos/review-pull-requests/commenting-on-a-pull-request) only for supported discussions and authorized people. Use **Done for me** as a separate local action elsewhere.

```mermaid
flowchart TD
    Draft[Private comment] --> Copy[Prepare team wording]
    Copy --> Confirm[Confirm recipient and text]
    Confirm --> Sent[Confirmed publication]
    Confirm --> Pending[Pending on GitHub]
    Confirm --> Unknown[Delivery uncertain]
    Unknown --> Read[Refresh before retry]
    Pending --> Submit[Submit after review]
    Submit --> Sent
    Sent --> Follow[Follow the discussion]
```


## Staying in sync without taking over

- **Three independent records.** Keep private work within the current session and project. Identify the shared request by host, repository and PR number. Key private review progress by account and request. Pin each reviewed version to its actual base and head. File visits and sending comments never advance a checkpoint.
- **Refresh at useful moments.** Reconcile authorized sources locally on save, undo and return. Refresh an authorized review on open, return and confirmed writes, coalescing redundant checks. Respect offline and manual refresh settings. Keep the last known state with its time and coverage. New replies or changed sources get one quiet update on that review. Never move the reader, overwrite an editor, change branch or silently ask a model.
- **Recheck only what changed.** Invalidate a suggestion if its text, definition, relevant reply or target changed. Show the previous and current evidence together. Keep the draft and require a fresh look before reuse. Hold back the affected item while other responses can proceed. Show coverage for inline comments, overall reviews and general discussion separately when incomplete.
- **Distinguish delivery.** Use “Only on this Mac”, “Pending on GitHub”, “Sent” and “Resolved” for the corresponding facts. An accepted edit can still be unsaved. A commit can exist before a push succeeds. If the push succeeds and a reply fails, retry just the reply. Verify uncertain delivery before retrying. Never infer agreement from a push.

### Separate examples

In the [clickable study](workspace-walkthrough.html), the selector **Beispiel wechseln** outside the mock window jumps between moments in a fictional review. Try explaining a mark, preparing a suggestion, accepting wording into a draft and revisiting a closed discussion. The selector is for comparing scenarios only. The [folder study](knowledge-walkthrough.html) covers discovery. The simulations use illustrative text and stop before sending anything.

**Try the reported failure.** In **Eine Textstelle verstehen**, choose **Auswahl erklären**. Compare the marked sentence with the complete instruction in the checklist. Restart, open **Was wird geteilt?** and deselect the checklist. The study then shares only the marked sentence in its simulation. The answer can still explain when to start the clock. It must identify the limits of the excerpt without blaming the document. Choose **Mit Checkliste erklären** to restore the missing context.

## Where I start

```mermaid
flowchart TD
    File[Open a file] --> Read[Read in place]
    Folder[Open a folder] --> Browse[Browse documents]
    Browse --> Read
    Browse --> Check[Review documents]
    Check --> Issue[Choose a finding]
    Read --> Mark[Explain a selection]
    Mark --> Answer[Answer and evidence]
    Issue --> Answer
    Answer --> Inspect[Inspect source]
    Inspect --> Resume[Back to the same question]
```

| What I want | Where I begin | What I see first | What moves me forward |
| --- | --- | --- | --- |
| Understand a file | Finder, Open or a document link | Text at my last position, no setup | Select → **Explain**. A direct answer and its sources appear beside the text. **Find passages** stays local. |
| Understand a folder | Open Folder, then a document | Files, current path, links | A selection can draw on the authorized folder. I can compare the sources without starting a full check. |
| Keep guidance consistent | **Review documents** in the sidebar or the Review menu | “Find broken links, conflicting instructions and missing context in Atlas.” Name what was actually checked locally. Separate possible issues from verified broken links. | Open the finding → choose or refine the wording beside the sources, or **Draft a question**. **Overview** returns to the same filtered list. |
| Write or extend guidance | **Edit** on a local file or **New document** in the folder | One editable draft per file. Live and Source show the same text. | Save, then **Review my changes** at the folder. Select files, inspect the combined change, create a branch if needed and preview the PR. Ordinary Save ends a standalone edit. |
| Review another person's work | A PR link, a known row under Reviews, or Open Review | Request title and outcome first, unresolved questions and changes since my last visit | Inspect change → **Draft suggestion** or **Ask a question** → **Review and send**. I can finish reading without sending anything. |
| Respond to feedback | My review or a link to a discussion | Latest unanswered request, decision and affected passages | Reply, disagree, or **Review proposed changes**. Verify local access before editing. Save and review the update. Return to the discussion after publication. |

A plain file has no empty Reviews section, Git controls, graph or mandatory conversation. For a known review go directly to its tab. Only **Open Review** without a target needs a compact number, link or recent review chooser. Dismiss the chooser on selection. A link to a resolved discussion reveals that discussion directly.

## One window, with a clear way back

```text
 Files    Back   Atlas / Handover #10                    Find    Inspector
 ──────────────────────────────────────────────────────────────────────────
 Comments        Handover #10      desk.md              Outline  Notes  Assistant
 Review documents
                 When do we stop waiting?               Wait up to 20 seconds
 Reviews         Decision · From the start of export    from the start of export.
   Handover #10
                 Shift checklist       10 seconds       Compare two passages
 Documents       Desk card             20 seconds
   desk.md                                              [Ask a follow-up…]
   shift.md      Review proposed changes
```

Illustration of the author view before correction. The goal is to let people **read the decision, compare the consequences and act in one place**.

- **Left** gives places. Put Comments above Documents for a folder. Show a review link when a request is open. Group by work, with file paths below human titles. Use a short description at the first folder check. Opening a nested file keeps the granted root.
- **Center** holds the document, report, discussion, expanded evidence or change preview. A review is a regular named tab independent of any loaded file. A decision opens within that tab. Back restores its list, filter and row. Expanding evidence opens or reuses its own result tab. Clicking a page opens the matching source in a sibling tab. Back returns to the exact mark and zoom. Closing a child returns to its surviving origin.
- **Right** is an optional inspector with stable Outline, Notes and Assistant positions on documents. Scope Notes to the current file, with one route to the project list. Show changed or missing anchors. When the main area already shows Comments, keep the same discussion selected and avoid a duplicate list. Team replies live in the central discussion, clearly addressed to people. Assistant always means private conversation with the displayed provider. An answer can offer **Draft reply**. It never posts one.
- **Toolbar** keeps Back, title/path, Find and Inspector. Keep Work, Comments and the available Pull Requests destination centered. Attach Read, Edit and Compare to the current file. Use the existing inspector toggle to reopen its last section. Remove both speech bubbles, compass and sparkle group. Selection, context menu and keyboard provide Comment, Explain and local sources. The same commands remain in menus. Show a short reason when an expected command is unavailable.
- **Save** stays in the document toolbar and File menu with ⌘S. Use native edited state. Select the inserted passage and show a brief accessible “Added to draft · Undo” at the proposal. Remove the full-width Save reminder and its close button. Save As and Revert stay in File. Do not prompt when merely visiting a source. Protect unsaved work on destructive close.
- **Layout** uses system toolbar groups, native tabs and split views. Keep reading surfaces solid and controls on system material. A shrinking window folds secondary formatting into the toolbar overflow, then collapses Files. When two panes no longer fit, present one at a time with a named return action. Restore the user's inspector width and visibility when space returns. Avoid automatically flashing unrelated panels. [Apple’s AppKit design session](https://developer.apple.com/videos/play/wwdc2025/310/) explains the toolbar, sidebar and scroll-edge behavior.
- **Interaction** makes the entire labeled action or page heading clickable with its native pointer, focus and pressed feedback. Keep body text selectable. Offer keyboard activation and a menu equivalent. Escape backs out of transient UI first. Announce the destination, changed status and next action to VoiceOver. Preserve focus on return. Use labels with icons, system contrast and reduced motion. Check long German labels and right-to-left layout.

## One review, several people

```mermaid
flowchart TD
    Open[Open review] --> Home[Decisions and changes]
    Home --> Inspect[Inspect a change]
    Inspect --> Choice{What needs doing?}
    Choice -->|Discuss| Reply[Draft question or suggestion]
    Reply --> Send[Review and send]
    Choice -->|Update my work| Proposal[Review affected passages]
    Proposal --> Draft[Edit selected drafts]
    Draft --> Saved[Save and recheck]
    Saved --> Publish[Review and update PR]
    Choice -->|Understood| Next[Next unchecked change]
```

**First screen.** Lead with title, number, author and change summary. Keep repository and expandable branch details available. Show facts immediately. An optional AI summary carries its own source and revision. Prioritize **Needs a decision**, **Changes to review**, then **Resolved** collapsed. Keep all changes accessible even after marking them reviewed. A missing discussion status reads “Status unavailable”. A partial load cannot yield “Everything resolved”.

**Inside a discussion.** Show the question, latest answer, affected lines and one Reply action. Expand earlier messages in place. A reply is evidence, never automatic consensus. Attribute it. Show competing answers together. A resolved discussion with current matching text needs no fix. For the reported #10 state, lead with “No open discussions” if status is complete, offer **Review changes** and leave the resolved exchange searchable. Never default to an editable PR number or invite another correction just because a reply exists.

**Choose the next action by verified context.**

| Context | Primary action | Guard or alternative |
| --- | --- | --- |
| Local exact change shown in full | **Use in draft** | Open Edit at the unsaved replacement, reuse the existing editor and allow Undo. |
| Many affected pages | **Review proposed changes** | Show before and after grouped by decision with sources. Allow refinement, declining and file selection. Revalidate each before applying. Show any remaining inconsistent pages. |
| Someone else's current PR line | **Draft suggestion** | Keep the current line, replacement and explanation editable in one discussion. Preview outgoing comments together. |
| My open PR, matching account and checkout | **Review feedback** → **Use in draft** | If checkout is missing, offer to prepare the working copy deliberately and protect local changes. Never switch branches during inspection. |
| Historical, ambiguous, conflicting or outdated evidence | **Inspect source**, **Ask for clarification** or **Review latest** | Never apply a previous-side quote directly to Current. Allow an independent local edit only as an explicit departure from review. |
| No change needed | **Mark reviewed** | Advance to the next unchecked change in display order. Offer Undo. At the end show uncovered files, pending replies or return to review. |

### From a question to a verified update

```mermaid
sequenceDiagram
    participant R as Reviewer
    participant T as Team review
    participant A as Author
    R->>R: Draft a question
    R->>T: Send reviewed question
    A->>T: Open feedback
    T-->>A: Show thread and affected lines
    A->>A: Check decision and edit drafts
    A->>T: Publish selected changes
    R->>T: Resume review
    T-->>R: Show changes since last check
    R->>R: Verify the affected instructions
    R->>T: Resolve or ask again
```

The two people have independent private work. Only the explicit team actions cross between them. The Assistant conversation, private notes and local checkmarks stay out of the team thread.

| Moment | What the person sees | What happens if plans change |
| --- | --- | --- |
| The desk card and checklist disagree | A reviewer sees both passages together and drafts one question. The thread links the affected passages. | If one passage moves before submission, show the current difference and retain the draft. |
| A duty lead replies | The author sees who proposed which rule and what would change in each file. | If a reply conflicts with a current definition, show both and keep the question open. A person chooses the rule or asks again. |
| The author accepts part of the proposal | A review of selected changes shows which related guidance still differs. | Excluding a file from publication preserves its draft and keeps the remaining discrepancy visible. |
| The reviewer comes back | The original question opens with the update and any newly affected passages. | An unchanged file with changed supporting evidence reappears for inspection. Previously checked independent work stays checked. |

**The return trip matters.** A published update returns the author to the originating discussion with the changed passages and an optional reply. The reviewer sees changes since the last checkpoint, including changed dependencies. Only explicit resolution changes team status. A failed push after a successful commit offers to push that commit. If delivery is unknown, refresh the server state before repeating an action. Preserve unsent text offline.

## Evidence a person can trust

```mermaid
flowchart TD
    Mark[Marked words and revision] --> Rank[Find candidate passages locally]
    Rank --> Assemble[Recover complete instructions]
    Assemble --> Fit{Fits allowed scope?}
    Fit -->|Yes| Packet[Freeze exact text and sources]
    Fit -->|No| Limit[Drop weaker matches or flag gaps]
    Limit --> Packet
    Packet --> Policy{Sharing choice}
    Policy -->|Allowed| Send[Revalidate and send]
    Policy -->|Ask| Confirm[Show what would be shared]
    Confirm -->|Approved| Send
    Policy -->|Blocked| Local[Keep local sources]
    Send --> Verify[Check citations and coverage]
```

### The broken sentence

In the Atlas exercise the desk card says “Allow up to 20 seconds”. The related checklist continues with “pause the handover and tell the duty lead. Do not retry on your own.” The local page shows the whole paragraph. The index cuts after “pause the ”. A visible continuation and an incomplete model excerpt can coexist. This explains how the answer could report a broken sentence. The original request was not captured.

**Proposed response in German**

> Warte ab Exportstart höchstens 20 Sekunden. Fehlt der Bericht dann, pausiere die Übergabe und informiere die diensthabende Leitung. Starte den Export nicht selbst erneut.

Show the matching English sentences on request. Lead with the rule, the trigger and the consequence. Offer **Compare two passages** below this answer. Do not repeat Explain under the completed answer. A follow-up keeps the marked words, original language of quotations and the active conversation language.

### From search hit to checked evidence

1. **Locate.** Keep the precise selection and side. Search windows can be short. Rank by the selected subject, condition, applicable version and setting. Treat a link as a lead. Prefer the actual definition to adjacent material. If the current document already supplies a complete answer within the approved scope, use it first. A local comparison can remain available without sending a second copy. Leave weakly related audit procedures under More sources unless they help answer this question.
2. **Read back.** Reopen the authorized revision locally. Recover the complete matched sentence and dependent instruction, exception or prohibition from the same logical passage. Handle soft-wrapped paragraphs, list items, relevant table headers and cells, and complete configuration entries with structural boundaries. Preserve Unicode ranges. Combine adjacent hits by overlapping evidence, not by line number. Keep separate marks in one file.
3. **Respect scope.** Distinguish the exact selection, material permitted for explanation and surrounding text visible only on this Mac. Standalone selection-only requests stay selection-only. No silent widening to adjacent confidential text, hidden link targets, other files or drafts. Offer **Include surrounding instructions** when necessary. Use the same frozen text for source preview, send and citation checking.
4. **Fit.** Spend space on the condition and resulting action before secondary matches. Drop irrelevant material first. If a necessary unit cannot fit, indicate which edge is missing outside the quotation. Explain only supported parts, e.g. “The excerpt ends before the next step. Include the rest of the instruction?” A cut excerpt never proves a gap in the document. Avoid a suggestion when its decisive evidence is missing.
5. **Show.** Mark the selection strongly and checked supporting passages softly. Label local-only context in Sources. One paper per document and revision, with previous/next marks. Connect a definition to its dependent instruction only when supported. Citation checks prove a quote exists. They cannot establish that the interpretation is correct.

### One sharing decision for every entry point

A deliberate **Explain**, **Analyze changes** or follow-up starts the same request path. Opening a pane, loading a review, clicking a citation or marking a change never invokes a provider. Explain uses the displayed connected provider. Show recipient and scope near the composer and in the command's accessible description. Allow inspection before sharing without forcing a technical preview.

| Provider choice and content | Proposed result |
| --- | --- |
| Connected, ordinary saved text, verified saved excerpts or the explicitly selected pinned Git side or diff | Send on the chosen action. Classify identical evidence identically through Compare, the selection action and chat. No second confirmation. |
| Ask first | Offer the exact recipient and material once for this ordinary conversation. Reuse only within that grant. Cancel keeps the question and location. |
| Existing saved-files-and-Git permission | Preserve the narrower grant. Never silently upgrade it to Connected. |
| Unsent edits, private notes, team messages, wider project context or a selection widened to a whole file | Separate the sensitive addition. Offer **Send once** with the exact material, a narrower action where useful and Cancel. A saved Git side and a private draft are different inputs. |
| Never allow, unavailable provider or offline | Stay local. Show a relevant way to change settings or retry only after a failure. No automatic provider fallback. |

A folder grant authorizes local search. Sending a related file depends on the provider choice and the displayed, eligible excerpts for this request. A search match alone grants nothing. Show paths and ranges through the scope label, and let people remove sources. The walkthrough assumes the connected provider and the two displayed excerpts are already authorized. A request to review the whole project needs its own broader action.

Choose **Sources** to look without sharing. Choose **Explain** to send. If the selection already has an answer for this exact scope and revision, return to that answer and offer a deliberate recheck. Keep an unsent question in place when a different passage is selected.

A different provider gets its own choice and a fresh conversation. Keep second opinions involving another provider's answer explicit. Revalidate scope, provider, source bytes, revision and grant immediately before sending. If they changed while waiting, explain what changed and rebuild the preview. A changed visible rendering must map safely to source or stay local. Keep provider sharing separate from posting to the team.

## What survives a change of view

```mermaid
flowchart TD
    Start[Open work] --> Live[Current evidence]
    Live --> Visit[Visit source or compare]
    Visit --> Back[Return to saved position]
    Live --> Accept[Apply to draft]
    Accept --> Changed[Evidence changed]
    Live -->|Updated dependency| Changed
    Changed --> Guard[Pause affected actions]
    Guard --> Verify[Check current text]
    Verify -->|Exact match| Confirm[Wording verified locally]
    Verify -->|Unclear| Ask[Offer focused recheck]
    Verify -->|New conflict| Review[Review latest evidence]
```

| Owner | Remembers | Forgets or revalidates |
| --- | --- | --- |
| Window | Granted folder, navigation history, pane sizes, previous focus | Changing projects stops discovery and detaches the old scope. Retain protected drafts in their original work. No carryover into another project. |
| Review | Repository and PR identity or folder scope, pinned revisions, linked decisions, last checkpoint, filter and row | Refresh keeps an earlier result readable. Show what changed before rebasing pending suggestions. Separate each account’s replies and permissions. |
| Document | File identity, revision or working draft, shared undo history, source range, viewport offset and mode | Reuse the same editable buffer. A historical copy is immutable. If the selection no longer maps uniquely, return to its nearest verified section and say the mark moved. |
| Conversation | Origin, selection, approved sources and their revisions, provider, questions, response and unsent follow-up | Keep prior questions accessible in the originating work. A different selection starts its own question without replacing an earlier one. No switch of provider, tab or scope can redirect an outstanding send. |
| Result | Owning turn, exact quoted ranges, dependencies, paper zoom and selected mark | Withdraw stale actions on changed inputs. Retain the answer as dated context. An unrelated change leaves the result alone. |
| Discussion | Thread identity, actor, current version, unsent reply, delivery state | Source tabs route actions back to the same draft. New replies or a changed account prompt a reread before sending. Never silently discard a draft. |

Use navigation history for visits and tabs for work worth returning to. The user can read another file without adding it to the conversation. Back restores only still-valid state. An unfinished response belongs to its original turn. Closing the destination cancels pending requests. Restoring a window may restore local file locations and checkpoints subject to access. Keep the Assistant transcript in memory. Persist explicit local comments and human drafts separately from UI restoration. Exclude private text from logs.

**An edit is reversible.** Derive draft status from current text against the saved revision and proposal. Undo can restore the prior evidence. Manual changes can invalidate a proposed fix. On Save check the approved wording and its supporting definition locally. Label that limited result exactly. Offer **Recheck affected passages** for interpretation. A local match cannot certify the rest of the folder.

## How to get there

| Sequence | Reuse and simplify | Verify from the user’s seat |
| --- | --- | --- |
| 1 · One local conversation | Extend `ReviewNote`, `ReviewStore`, `ReviewCaptureContext` and `CommentSheet`. Migrate existing highlights privately. Replace Notes and the collection with one Comments model filtered by passage, document or project. | Start with one standalone file offline. Add two different questions to the same sentence. Edit during capture. Restart and return to the correct passages. Test keyboard, VoiceOver and private text on disk. |
| 2 · One team view | Use `PullReviewReport` for shared feedback. Keep `PullRequestWorkspace` for lookup. Reuse `PullReplySession` with shared draft and write tracking across windows. Fetch review summaries, general and inline comments separately. | Load two PRs with the same head. Receive a summary-only question. Partially load one conversation. Check concurrent replies, changed identity, revoked access, offline history and pending versus submitted delivery. |
| 3 · Assisted decisions | Reuse `AssistantConsent`, exact evidence assembly, `ReviewDiscussion` and the paper canvas. Build an approved selection per thread. Add an attributed contribution on request. Route proposed actions through `ReviewDestination`. | Verify the actual payload contains no neighboring private message or unrelated PR. Change a definition without touching the target. Reject stale actions, keep the draft, avoid false agreement, then exercise refusal and provider changes. |
| 4 · Publish and return | Keep the editor, full-file comparison and publication checks. Connect resulting confirmed messages, revisions and changed paths back to the original comments. Retain the reader’s place. | Accept an edit, rewrite another, send a reply without changing text. Exclude a file and an overlapping edit. Fail after push, recover without repeating it and compare with the reviewer’s own checkpoint. |
| 5 · Retire duplicates | Update the native guide, menus, commands, translations and MD-REVIEW-PRIVATE, MD-REVIEW-COMMENT-MODES, MD-REVIEW-PR, MD-REVIEW-PULL, MD-REVIEW-ASSISTANT, MD-CONNECTED-REVIEW and MD-KNOWLEDGE before retiring old entry points. | Compare with current flows on Atlas and unfamiliar multilingual projects. Test whether first-time readers can identify the audience, locate an unsent reply, decline a change, recover their place and explain who still needs to act. |

**Identity and recovery.** Give a private thread an ID for this session. A remote record carries host, repository, PR, source kind and server ID. Read messages with author identity and match delivery receipts to immutable evidence including side, path, revision, exact quote and range. One decision can reference several files and reviews. One line can have several discussions. Never merge by matching text, position or commit alone. Check the expected version on apply, resolution, reopen and undo. Reconcile ambiguous results with server state before repeating an operation.

**Judgment to test.** Writing a comment can cost more than a single bookmark click. Observe whether people abandon capture while reading. Try a short, editable question from an existing finding and rapid keyboard entry. Keep ordinary saving and direct editing available. If people cannot distinguish private work from a team message, revise the audience and send controls before adding more automation.
