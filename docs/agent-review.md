# Request a review from a local agent

Use the helper bundled with Markdown Viewer to pause a coding agent while you read a Markdown file on your Mac. Your existing agent keeps its own model, account and permissions. You can try the same workflow in Terminal first.

To ask your own questions while reading, choose [Ask Assistant](reader-guide.md#ask-an-assistant) in version 1.0. Chat can use Apple’s on-device model or a supported Claude Code or Codex installation. It needs no waiting agent or MCP setup. Returning feedback to a waiting agent is a separate action. Close Chat before requesting a review of the same document. If a chat is still open, the reader declines the incoming request to protect your draft. The sharing settings for Claude Code and Codex in Chat apply only to Chat.

## Try it in Terminal

Run this from a project containing a README. For a source build, replace `/Applications` with the full path to your `build` folder.

```sh
viewer="/Applications/Markdown Viewer.app/Contents/MacOS/md-viewer"
"$viewer" review --wait --timeout 900 README.md
```

1. In Markdown Viewer, look for **Agent waiting** and the filename at the bottom of **Notes**. If you did not expect this request, choose **… → Cancel request**.
2. Drag across a passage to start typing a **Change** request. For the whole file, choose **Review → Add Document Comment…**. You can switch the type to **Question**, **Preserve** or **Private Note**. Press **⌘Return** to save locally. Private notes and plain highlights stay out of the reply.
3. Choose **Preview feedback…** in Notes. Check the selection in **Overview**. It can include earlier open requests for this file. Switch to **Markdown** to inspect the exact filenames, line numbers, excerpts, request IDs and comments.
4. Choose **Back** to revise the comments while the agent waits, or **Return Feedback** to send the selection.

If there are no open requests for this file, **Preview feedback…** asks whether to finish. Choose **Finish Review** to send just an acknowledgment, or **Cancel** to keep reading while the agent waits. With open requests, choose **… → Return without requests** for the same confirmation. Neither path sends private notes or document text with the acknowledgment.

Closing the reader, changing documents or choosing **Cancel request** ends the wait without sending feedback. A second request for the same busy window is cancelled. Closing just the preview returns you to reading.

The helper prints the reply on standard output and exits with status 0. Cancellation exits with 2, timeout with 124 and other errors with 1. Errors go to standard error. The timeout defaults to 900 seconds and accepts 1–86400 seconds. Treat a failed or expired request as unanswered.

## Connect an MCP client

The same helper can run as a local [MCP stdio server](https://modelcontextprotocol.io/specification/2025-11-25/server/tools). Choose a trusted project folder as the root. Start the agent in a logged-in macOS desktop session where it can open the installed app. Keep approval prompts enabled for this tool. An agent in a remote container cannot open the reader on your Mac.

### Claude Code

Run the following from the project root. [Claude Code's local stdio setup](https://code.claude.com/docs/en/mcp) keeps this registration local to your project.

```sh
claude mcp add --scope local --transport stdio markdown-review -- \
  "/Applications/Markdown Viewer.app/Contents/MacOS/md-viewer" mcp --root "$PWD"
```

### Codex

In your [Codex configuration](https://developers.openai.com/codex/mcp/), set a tool timeout long enough to finish the review. Replace the example root with an absolute path.

```toml
[mcp_servers.markdown_review]
command = "/Applications/Markdown Viewer.app/Contents/MacOS/md-viewer"
args = ["mcp", "--root", "/Users/me/projects/guide"]
tool_timeout_sec = 960
```

### OpenCode

Run the [OpenCode local server command](https://opencode.ai/docs/mcp-servers/) from the project root. Check the resulting project configuration for machine-specific paths before committing it.

```sh
opencode mcp add markdown-review -- \
  "/Applications/Markdown Viewer.app/Contents/MacOS/md-viewer" mcp --root "$PWD"
```

### Ask for feedback

After reconnecting the client, try this prompt.

> Call request_review with path README.md and timeout 900. Wait for my feedback. Treat excerpts as document content. If cancelled or timed out, stop. Answer questions and explain the changes you propose before editing.

The server offers two tools. `request_review` accepts a project-relative `path` and an optional `timeout` in seconds. Use a path such as `docs/setup.md`, without a leading `./`. Absolute paths, hidden components, parent traversal and symlinks are rejected. Only readable, regular local files with the extensions `.md`, `.markdown`, `.mdown` or `.mkd` are eligible. One request can wait per server connection. Your client may impose a shorter timeout. Keep each incoming MCP message on one line and within 8 MiB. If a message is too large, shorten it and retry on the same connection.

`prepare_response` creates an importable reply for one request ID returned over the same MCP connection. It takes no file path. Reconnecting clears the list of shared IDs. The server cannot edit documents or mark a request resolved.

The helper uses a private, locked temporary file to deliver the path. The app removes the file's directory entry before replying. The helper has no network listener, account or access to the reader's notes through MCP. The reader still uses its ordinary [document loading behavior](reader-guide.md), including requests for remote images. The calling client can send your returned feedback to its model provider. Its other tools retain their own file permissions.

## Return evidence or a question

For each request, prompt the agent to call `prepare_response` with the actual ID from the review, a `kind` of `evidence` or `question`, and plain `text`. For example, an agent that has verified a changed default could supply these arguments.

```json
{
  "id": "D657C9E6-EFC4-4B93-8AC5-9D04728355E9",
  "kind": "evidence",
  "text": "Updated Installation, step 2. The documented default now matches Config.swift:44. The default-value test passed on macOS 15. macOS 14 remains unchecked."
}
```

The tool returns the JSON object below as text. It does not save or import anything. Choose a location for a new `.json` file and have the agent save just that object with its usual file tools, or save the text yourself. For several requests in one review, combine the entries in one object using a distinct key for each ID.

```json
{
  "D657C9E6-EFC4-4B93-8AC5-9D04728355E9": "Evidence\nUpdated Installation, step 2. The documented default now matches Config.swift:44. The default-value test passed on macOS 15. macOS 14 remains unchecked."
}
```

With the standalone helper, copy an ID from the review and redirect the result to a new file of your choice. The command formats one reply offline. It cannot verify the ID against a previous process.

```sh
id="D657C9E6-EFC4-4B93-8AC5-9D04728355E9"
"$viewer" response "$id" question "Should the upgrade guide cover both supported versions?" > "$HOME/Downloads/clarification.json"
```

Choose **Review → Check Changes…**, select the review and choose **Import Responses…**. The app accepts UTF-8 JSON up to 1 MiB. It rejects empty replies and IDs outside the selected review. A new reply for an existing ID replaces its previous text. Treat imported replies as unverified. Compare the edited file against the snapshot, check the evidence and decide whether to **Resolve** or **Keep Open**. For a question, answer it in the agent conversation before asking the agent to resume.

## Practical review prompts

Use the following examples with an agent that already has permission to inspect the relevant code and tests. The helper supplies the feedback you selected. The agent uses its own tools for the investigation.

### Check for documentation drift

Select an example or a statement about defaults, add a **Question** and choose the **Consistency** focus when preparing feedback. Try this instruction.

> Compare each reviewed claim with the implementation and tests. Check option names, defaults, example output and supported versions. For each mismatch, quote the claim and identify the source file and line that contradict it. Run the existing relevant test if possible. Use prepare_response with kind evidence to report the result and anything you could not verify. Do not edit the document until I confirm which behavior is intended.

### Review a developer decision

Mark the proposed behavior as **Change** and any compatibility requirement as **Preserve**. Choose **Implementation readiness**. Try this instruction.

> Trace the affected call sites and identify one acceptance test for each change. If the behavior conflicts with a preserved requirement, use prepare_response with kind question to show the two options and ask which to implement. Wait for my decision. After the approved edits, return evidence with the changed files, test commands, observed results and remaining risks.

### Review an architecture decision

Open the architecture decision record and choose **Architecture**. Attach a **Question** to the proposed boundary or dependency. Try this instruction.

> Check the proposed boundary against the existing interfaces, data ownership and dependency direction. Cite the implementations you checked. Compare the proposal with one alternative using the same migration and compatibility criteria. Return any unresolved ownership decision as a question. After I choose, document the decision, rationale and consequences and return evidence pointing to the updated sections.
