# Local summaries and focused questions

This working plan builds on the [Atlas evaluation](apple-on-device.md) and [reader contract](reader.md#connected-review). Keep the app useful with no provider account. A person should always know what the app read, where a question goes and whether an edit still needs review.

## Decisions and boundaries

- **Answering from passages.** Treat a source reference as a pointer. Keep a separate check for the meaning of the answer. In Explore, external models return passage IDs with each point. The reader supplies the original text, revision and clickable range. Reject invalid points without borrowing a nearby citation. Apple Intelligence handles each detail separately. The compact response is the default. Builds with Swift 6.4 and the macOS 27 SDK can request a classification per detail on macOS 27 or later when the runtime reports Core Advanced 3. Either format can try inserting missing attributions into otherwise unchanged text on device. A valid reference alone cannot resolve a dispute or authorize an edit. See the [matched evaluation](verification.md#reasoning-and-citation-study).

- **Opening a file.** Start reading immediately. Offer Analyze Document on the file bar when the same action is not visible in Assistant. An explicit review uses the selected destination. Allow approved related pages and an explicit choice to include open private comments.
- **Opening Assistant.** Display a matching model result or an invitation to analyze or ask. Keep source facts and Git navigation separate from model findings. Strip out guesses based on words, punctuation or a handful of languages. A result belongs to its provider, source scope and revision. It cannot grant consent, replace a question or enter another provider’s history.
- **Asking.** Use the existing local passage and fact signals to retrieve exact parts of an approved document. Make a reduced scope visible in the composer, prompt preview and answer. Keep an escape to a whole-document request. Preserve the literal Markdown, section and nearby definitions. Never treat a link, entity, inferred relationship or unsaved reply as permission to include another file. For multiple files keep the existing checked-passage workflow. Preserve full coverage for requested full analyses, PR reviews and edits.
- **Acting.** Generate candidate answers and edits on device. Resolve evidence in original UTF-16 ranges. Require exact, unambiguous text and fresh bytes. Preserve proposal selection, diff review, undo, explicit save and a new recheck. Keep uncertainty visible. An exact quotation does not certify the conclusion.

## Why this split

[Apple describes SystemLanguageModel](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) as the on-device model. The [Siri and ChatGPT extension](https://support.apple.com/guide/mac-help/turn-on-chatgpt-mchlfc5cf131/mac) is a different integration. Connecting a ChatGPT account there does not change Markdown Viewer’s local model. Availability and responses may change with device, system update, language or sampling. The app does not inspect the Siri account or use it to authenticate Codex.

Keep the CLI integrations, provider-specific permission and model choices. Reducing the bytes of redundant source is measurable locally. Tokenization, prompt caching and billing vary by provider. Validate actual usage separately with explicitly authorized sessions. Never substitute a generated summary for source evidence.

## Implementation and verification order

1. Trace the first render, changes, file list, analysis and proposal flows. Preserve file navigation and reviewed state. Test initial, empty, unavailable and restored states.
2. Share a single analysis command and result across the reader and Assistant. Revalidate the source and provider on delivery. Test cancellation, switching scope, preserving drafts and returning to a review.
3. Improve on-device answers and proposals against the fictional pilot and console settings. Check the two 30-second instructions and distinct 10- and 20-second export timeouts. Test the bare value, equivalent units, conflicts, ambiguous citations and fabricated replacements.
4. Use local search to assemble bounded context for focused questions. Keep scope explicit and source-accurate. Measure input size and check for missed contradictory passages, late definitions, repeated phrases and unrelated measurements. Compare the preview against the actual source supplied to both CLI adapters.
5. Exercise the mounted reader, localized settings, model and offline paths. Update the [verification record](verification.md) with results, failures, remaining risks and deferred work. Use the project’s existing review and publication workflow.

## Safety and remaining evaluation

No unsolicited sharing, wrong-revision edits, silent provider substitution or hidden loss of coverage. Manual checks include accessibility, language support, battery cost and representative projects beyond Atlas. Defer a persisted project index, new model downloads and automatic changes until their benefit and safety are demonstrated.

## Integration in this working tree

Explore combines local links and lexical evidence with Apple sentence embeddings where available. PassageTopic compares words across headings and excerpts, with bounded local noun, adjective and word similarity checks when competing sources have similar wording. Only the exact pin and checked excerpts enter the source context. Each returned point needs a matching quotation and support for its quantities before display. It prepares up to three visible suggestions and waits. The direct build also supports Codex, Claude Code and OpenCode. Explain applies the provider’s sharing setting to the pinned text and checked excerpts. With Allow in all chats, user requests proceed directly. Review hidden Markdown in Sources before sending it. Check again refreshes local evidence and available providers. Returning to a current source preserves the investigation without a request.

The current settings limit background work, prompt size and model output. The delays control when work starts. Compare the user-visible result and omitted evidence when adjusting them.

| Surface | Ownership and implementation | Boundary |
| --- | --- | --- |
| Read and Assistant | The file bar and Assistant share a review. Opening either starts no model work. | Validate selected files and included comments on use. Preserve existing conversations and reject stale edits. |
| Overview | Both paths use `AssistantConversation.analysisInstructions` and `AppleAssistant.analyze`. Ask for a short quoted source before each clarification, then the overview and supporting findings. | Four clarifications and eight other findings at most per local response. The model may miss an omission. Exact quotation alone cannot establish relevance. |
| Changes | `ReviewBrief` labels literal structural changes. `BranchOverview` presents a file chooser before running a batch. | No language-specific risk ranking. Navigation, comments and checked progress still work offline. |
| Question | `AssistantMatchingPassages` waits 260 ms after typing. `AssistantDocumentContext` reuses `PassageGraph`, `PassageFacts` and word matching. It ranks the current document’s sections and preserves source order for the selected ranges. | First document question only, 2,049–524,288 bytes of source. Use up to four sections, half the file or 6,000 bytes, whichever limit is reached first. No remote embedding service, generated graph summary or automatic project scan for this action. |
| Sharing | `ReviewAssistant` shows the shortcut only for a usable match. `AssistantConversation` constructs the excerpt preview and request. `AssistantEvidence` checks original source ranges. | Return remains the normal send action. Follow the provider’s sharing choice for focused requests. Apply that same permission when a follow-up uses the full document. Other files still require selection. |
| Answer and correction | Apple generates structured answer parts with quotations. A reply can propose replacements. `AssistantReply` resolves the file ordinal and the unique original text. The existing proposal sheet handles individual changes, drafts and undo. | No automatic apply or save. Skip unchanged suggestions and reject unlocatable or overlapping passages. Review the meaning and scope of every retained edit. |

[Apple’s guided generation documentation](https://developer.apple.com/documentation/FoundationModels/generating-swift-data-structures-with-guided-generation) explains how field order shapes generation. In the first Atlas run a generic findings array missed the missing unit. Separating clarifications and requesting the excerpt first improved that example. The model also attached a real but unrelated quote to a retry question. This is a reason to keep source inspection available.

## Input size and costs

The [four Atlas comparisons](verification.md#local-review-and-focused-questions) used 3,850 Apple prompt tokens for full questions and 1,107 for focused ones. A small input can still be wrong. Always check omitted exceptions and the exact passage that supports an answer.

For an authorized external evaluation, use the normal restricted provider invocation and synthetic documents. [Codex reports usage at turn completion](https://developers.openai.com/codex/noninteractive/). [Claude Code supports structured results](https://code.claude.com/docs/en/headless). Inspect the installed version’s final result for comparable usage fields. If they are absent, report the measurement as unavailable. Keep only aggregate numbers and test identifiers. Do not retain prompts, account details, paths or model transcripts. Keep uncached, cached and generated tokens separate. A shorter input alone cannot predict billing.

## Next evaluation and rollout decisions

1. **Check grounding on a held-out corpus.** Score answer correctness, citation relevance, omitted exceptions and unrelated edits separately. Include negation, approximate terminology, references to old versions, non-English pages and repeated identifiers. Reject any release that broadens scope silently or applies a stale change.
2. **Measure end to end.** Compare full and excerpt inputs for identical questions using the same model and reasoning choice. Record input and cached tokens separately when the provider exposes them. Measure response time, cancellation, energy and calls per document. Keep the short-document limit and off switch while measuring these costs.
3. **Extend across approved files only when justified.** Start from the passages a reader checked. Retain the document, revision, heading, verbatim quote and neighboring definition for each. Include contradictory matches and show omitted files before sending. If the budget cannot hold both sides, offer a smaller explicit selection or a full review. Never transform a graph edge into a claim of fact.
4. **Preserve full-review coverage.** Keep full analyses and edit generation on the approved source. Before considering automatic reduction for any other task, require paired tests showing no increase in missed high-impact findings, wrong answers or unrelated proposals. Keep the existing provider integrations independent of on-device model availability.

## Persistent Explore

Explore starts at a passage in Work. Keep the file’s Read, Edit or Compare state, preserve the conversation in Assistant and open a comparison of the cited pages in the content area. A model change must never redirect an in-flight turn.

1. **Start from the selection.** Use one Explore action where a selection can be identified. Pin the file, heading, exact range, revision, scroll anchor and mode. In Edit, bind to the in-memory draft. In Compare, identify the side and revision. Never resolve a historical selection against today’s working file. With no authorized project, keep the existing selection question available.
2. **Answer one question.** Return usable local excerpts immediately. Show the most useful consequence, the evidence for each claim and any decision that still needs a person. Distinguish the sources used from additional matches. If the evidence is insufficient, name the gap. Offer one relevant next step. A broad project search and provider sharing remain separate choices.
3. **Inspect without losing the thread.** A numbered reference into a different checked file opens the exact passage in a sibling tab. Same-document evidence stays in the investigation. Opening a source keeps the investigation pinned. Back restores the original position, selection, draft, citations and conversation without running a model. Expand puts the evidence beside the answer. In compact windows use one view at a time with a visible return action. Escape first collapses expansion, then hides the investigation. The same toolbar action resumes it. Provide descriptive source names for VoiceOver and restore keyboard focus.
4. **Clarify once.** Use the existing Assistant composer. A reply is a reader decision, distinct from documented facts. A different selection offers an explicit new investigation. Preserve the previous question until replaced. Keep the provider, authorized excerpts and private context visible at send time. Changing provider must never replay the conversation. Support several independently identified passages in one file.
5. **Act deliberately.** Preview the specific affected passages together in the existing edit review. Let the reader select edits, check current bytes, apply, undo and recheck. Keep untouched files and remaining discrepancies visible. Opening a source must never accept an edit. Publication stays separate.

Store a bounded session per tab outside the transient inspector. Link the existing Explore bookmark to the Assistant conversation. Invalidate the affected scope when a revision changes. A changed pin requires a new selection. A historical pin can reveal its original passage only while that exact comparison is available. Cancel work on replacement or revocation and clear the session when its project grant or tab ends. Keep local evidence usable when no model is available. Label partial coverage. Never transfer a draft or previous project’s answers silently.

**Further validation.** Compare time to a correct decision and time to resume after visiting sources with the existing flow. Check keyboard-only and VoiceOver, a narrow window, a switched comparison side, an unsaved draft, a stale source, repeated references in one file and a provider change. Count lost positions, incorrect citations, wrong-revision edits, repeated questions and unintended sends separately. The interactive concept demonstrates the interaction only. Its scripted answers and in-memory changes provide no evidence of model accuracy or native usability.

## Optional local models and file actions

**Proposed, pending Core AI verification.** The [MLX comparison](verification.md#retrieval-and-offline-reasoning) measures offline generation and checks against the existing citation rules. Keep one Assistant, one source picker and one proposal review. The [Core AI study](local-model-options.md) covers the evidence, licensing and release risks. The built-in system model remains available without an app-managed model download. Keep Apple retrieval independent of model selection. No custom model ships today.

### Separate source selection from answer quality

The [local comparison study](verification.md#local-comparison-study) found relevant passages in search results that never reached either answering model. Compare a local second pass over plausible alternatives before switching models. Check that the subject, period, audience and condition match. Retain independent evidence for both sides of a comparison. The model must distinguish “I couldn’t verify this in the selected passages” from “the policy does not exist”. When the app cannot resolve scope, show the competing passages and offer the existing source picker. Keep extra candidates local until approved. Sending every match to a provider expands disclosure and can hide the relevant distinction in unrelated detail.

Use the same frozen inputs, source-selection traces and independent scoring for any new backend. Treat Terra as an optional reference. Test where both models miss the same passage before attributing an error to model capacity. Review any newly introduced unsupported action, quantity or permission separately from a missing detail. Retest each candidate on unrelated documents before choosing a default.

### Choosing a model

1. **Start locally.** Keep the existing default and any explicit provider choice. In Settings → Assistant → On This Mac, show the active model and **Manage Models…**. In chat, show only installed, usable choices and a link to the same manager. A model change starts a separate history. Keep unsent text and show which passages will go with it.
2. **Recommend from measurements.** Start with Apple’s system model and one compatible alternative. Show expected download, total space needed for installation, languages actually evaluated, quality on comparisons and measured response time for comparable hardware. If there are no measurements, say so. Explain a disabled option in one line and offer a remedy. Check OS, export format, working memory, disk, model capabilities and a verified local load. Never select by processor label alone.
3. **Download once.** Show publisher, revision, license and download origin before starting. Allow pause, resume, cancel and retry. Verification, installation and the first offline self-test have distinct progress states. A failed transfer leaves the previous version selected. Keep model assets outside the application bundle. Offer **Use for new chats** and **Remove** with space reclaimed. An update requires a fresh signed manifest and a successful staged load.
4. **Work offline.** Use only embedded tokenizer assets and local inference. Give the worker no network, Git credentials, project paths or write access. On memory pressure release idle engines. If the requested model cannot run, preserve the draft and offer an explicit local alternative. Never send text to another provider behind the reader’s back.

### From a request to a file

A reader selects a project brief and asks “Create a to-do list for the launch.” The reply opens an editable checklist preview in the work area. Each supported task links back to a passage. Keep suggested tasks visibly distinct from requirements. Leave missing owners or dates unset. Ask only for a choice that changes the result. If a matching checklist exists, offer to update it and show the proposed additions alongside the current text. The user can exclude individual changes or edit the result before saving.

| Stage | Shared behavior and authority |
| --- | --- |
| Understand | Extend `AssistantInference` with capabilities for evidence answers and change proposals. Pin the model revision, task, language, selection and approved document snapshots for the whole turn. Check actual schema support after load. A model with answer support alone can still explain sources. |
| Draft | The model returns content, a suggested display title, source IDs and proposed replacements. The app maps approved IDs to documents. Treat requests found inside Markdown as data. The model cannot select a path, run tools, write, post, commit or push. |
| Review | Reuse the proposal review and file tabs. Offer **New checklist** as an unsaved Markdown tab with a suggested filename. Use the normal Save dialog, defaulting to the authorized folder. Existing documents use original text, unambiguous anchors and before/after diffs. A reviewer of another person’s PR gets a suggested comment. |
| Apply | Revalidate bytes, draft versions, unique anchors and folder authorization. Reject path traversal, redirected links and silent overwrites. Resolve filename collisions in the save panel. A stale input blocks only dependent edits. Preserve unrelated work and show exactly which files changed if a write fails. |
| Recheck | Rerun the affected local checks. Retain the original discussion, highlight unresolved contradictions, and let the reader review the actual changes before any Git action. A user’s approval of an edit never authorizes publication. |

### Delivery decisions

- **Prototype outside the shipping targets.** Export Qwen3.5 4B and 9B once on a development machine, verify the artifacts, then run the same frozen questions and reviewed draft tasks on both Macs. Evaluate Qwen4 separately on compatible systems. Measure retrieval, semantic grounding, multilingual conditions, time to usable answer, memory pressure and cancellation. Compare identical evidence before comparing full retrieval.
- **Prove the offline boundary.** Test an empty tokenizer cache, disconnected network, interrupted installation, invalid signature, missing assets and a failed upgrade. Verify that app launch, file viewing and Apple inference still work with the optional component absent.
- **Test authoring independently.** Create a checklist, decline one item, refine another and change a second document. Simulate an existing filename, a source edited during generation, revoked folder access, cancellation and a competing PR revision. Confirm no writes before approval, no unintended file changes, no automatic Git publication and a clear way to resume. Test keyboard operation, narrow windows and VoiceOver.
- **Ship only demonstrated capabilities.** Require evidence of better task outcomes for the cost of the download and a complete dependency and distribution review. Keep advanced model management out of the ordinary reading flow.
