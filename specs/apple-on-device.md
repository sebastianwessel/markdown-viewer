# What can stay on this Mac?

December 22, 2026 · [Connected review](reader.md#connected-review) · [Evaluation record](verification.md#local-discovery-and-apple-intelligence)

**Keep discovery and the review controls independent of any generative model.** Use Apple Intelligence for optional interpretation on eligible Macs. Retain the reader’s explicit choice of Codex, Claude Code or OpenCode Console for harder questions in direct builds. We found no evidence that one model can replace another without a quality tradeoff.

See the [local review plan](assistant-refactor.md) for subsequent work on structured questions, answers and edits. The initial probes below record the earlier baseline.

## On-device evidence study

27 December 2026 · The [follow-up study](verification.md#structured-local-answers) compared a structured answer against a planning pass on two Macs. The reader now uses one structured call for local Explore questions. Local generation is also available for a standalone selection. No model is needed for discovery.

The original evidence selector probe below remains separate from the reader.

**Start with the exact evidence.** A reader asking how to report a missing item should see the instruction and its source immediately. If two documents apply, show both passages in the existing Sources view. An optional local explanation can name the action and what remains uncertain. If it cannot establish the rule for the right audience, show the closest text as a related passage and let the reader narrow the question. A precise quotation can still support the wrong decision.

### What the Mac actually offers

- **One available local model.** Check [Apple’s model availability matrix](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models) at runtime. On this M1 Max with macOS 27.2.1 the default system model reported AFM 3 Core and a 4,096-token context. On macOS 27, Apple lists AFM 3 Core Advanced (20 billion parameters, 8K context) for M3 and later Macs with at least 12 GB of unified memory. The [paired M5 Pro run](verification.md#m5-pro-replay) confirmed AFM 3 Core Advanced with 8,192 tokens. Core has 3 billion parameters. The OS selects the variant. Enabled languages and model readiness matter. The app supports macOS 26, so avoid requiring 27-only features for the baseline. Handle disabled, preparing and unsupported states with local search and the appropriate system settings link.
- **No account in the local path.** A session explicitly using [SystemLanguageModel](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) uses the system model. Connecting ChatGPT to Siri does not route these calls through ChatGPT. [Private Cloud Compute](https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute) is a separate network service with entitlement and usage requirements. Leave it out of an offline workflow. No Codex or Claude fallback without a deliberate change of destination.
- **Budget the whole turn.** Count instructions, schema, transcript, tools and sources, leaving space for the reply. Follow [Apple’s context guidance](https://developer.apple.com/documentation/foundationmodels/managing-the-context-window) where runtime token counting is available. Drop whole low-priority passages before splitting an instruction from its condition. Show partial coverage and preserve the original ranges. Prefer a fresh session per scoped request with approved prior facts over replaying a growing chat.
- **Language is a separate capability.** [Check supported locales](https://developer.apple.com/documentation/foundationmodels/supporting-languages-and-locales-with-foundation-models) for sources, question and response. This device reported English, German, French, Spanish, Italian, Japanese and Simplified Chinese supported, Arabic and Greek unsupported. Its [installed translation pairs](https://developer.apple.com/documentation/translation/translationsession/canrequestdownloads) to English included Arabic but excluded Greek. These checks are independent. Use installed packs only, keep originals as the evidence, and label a translation. Do not silently download a model.

### One writer or several roles

Apple describes [dynamic profiles and agent workflows](https://developer.apple.com/videos/play/wwdc2026/242/) on macOS 27. Separate sessions can isolate an evidence selector from a writer. Both still use the same local model. They can repeat the same mistake. A fixed sequence is easier to cancel, audit and reproduce than a conversation among autonomous agents. A reader should see one answer, with immediate access to the underlying passages.

1. Retrieve in the existing allowed folder. Resolve links, exact matches and available local vectors. Keep the selected words distinct from their containing sentence. Preserve manual exclusions and mark limited coverage.
2. Use an optional local selector to **rank** evidence. Keep alternatives available. A rejected supporting passage cannot be recovered by the writer if the selector drops it. Never treat a relevance prediction as permission to share.
3. For each requested detail, extract a source ID and exact passage. Resolve the ID against the immutable approved snapshot before display. Validate quotes, numbers, units and revision locally. Keep a member rule separate from a guest rule, even when the quoted value is genuine. Show unresolved scope as a question. Empty results do not prove the policy is absent.
4. Only offer a local explanation where it adds value. Keep generated interpretation visually distinct from document text. Check the reply language. Withhold unverified claims and use the original evidence when the explanation cannot be shown safely. Keep answers and edits separate. A proposed edit needs a fresh source check, a diff and explicit human approval.
5. For follow-ups, refresh the current selection and evidence. Cancel stale work on document, provider or access changes and reject late results. Preserve the reader’s question. Offer retry on a recoverable failure or show the closest passages when the model is unavailable.

If [tool calling](https://developer.apple.com/documentation/foundationmodels/expanding-generation-with-tool-calling) is evaluated later, let it choose only among opaque IDs for the already approved evidence. No arbitrary paths, shell, network or repository writes. Deduplicate calls, use cancellation and end a search when no new evidence is found. Enforce access and resource limits outside model instructions. Treat source text as untrusted data. Review [Apple’s safety guidance](https://developer.apple.com/documentation/foundationmodels/improving-the-safety-of-generative-model-output) before exposing any generated action.

### Reproduce the comparison

The standalone experiment requires a macOS 27 SDK and a ready local model. From the repository root run

```sh
bash scripts/run-apple-evidence.sh --check
bash scripts/run-apple-evidence.sh
```

The results ZIP in `build/` contains hardware and software versions, model, input order, generated answers, errors and timings. It stays local. For a paired run on another Mac, copy the first run’s `answers/input.json` into the study root as `study-order.json`. The script verifies it against the fixtures. The portable kit already contains that file. For optional translation add `--translate` with German, French, Spanish, Italian and Japanese to English packs installed.

This reads only the two fictional checklist tables. It shuffles sources and records the order locally. Each candidate set contains all required instructions plus one near miss. A negative contains only the near miss. This isolates reasoning from search. The model receives no answer labels. Review each statement against the original numbered passage, including after translation. Count wrong audience, unqualified distractors, invented gaps and missing conditions as failures. Count language separately. See [measurements and limitations](verification.md#apple-evidence-roles).

## Responsibilities

| Reader task | Local path | Limit or decision |
| --- | --- | --- |
| Find dependencies, including unlinked prose | Resolve local links, match words, names, identifiers and exact values, then compare prose with Apple sentence vectors where available. | Works without a provider account. A shared percentage alone makes a poor link. |
| Explore a decision | A temporary map connects the selected passage to files and displays the reason, shared literal and actual source. | One hop. Neighborhoods can include obsolete decisions and unrelated mentions. No automatic edits or permanent vault. |
| Check a link, quotation, revision, proposed replacement or draft | Resolve exact source ranges, validate file identity and bytes, and reject ambiguous or stale edits. | Checks the location. The reader decides whether the interpretation follows. |
| Read, annotate, compare and selectively apply changes | Existing AppKit controls, renderer, comparison and undo stack. | No AI required for these controls. Source history still depends on Git and remote reviews on GitHub access. |
| Summarize, answer a question or draft a correction | Choose On This Mac for a fresh local Foundation Models session on supported systems. | Apple Intelligence must be ready. Check the visible scope, especially an excerpt. Never retry with an external provider automatically. |
| Establish authority, diagnose a contradiction or certify a fix across files | Inspect the actual decision, check both revisions and ask the author. A model can suggest questions. | Neither tags nor similarity prove a policy. Keep every suggested edit subject to human review. |

## Why these APIs

Apple documents [contextual embeddings](https://developer.apple.com/documentation/NaturalLanguage/NLContextualEmbedding). Contextual token embeddings can require [additional assets](https://developer.apple.com/videos/play/wwdc2023/10042/). The app requests no downloads. It compares available same-language sentence vectors using Accelerate, with a bounded in-memory cache keyed by language, model revision and text digest. The language recognizer can misclassify short or mixed text.

[NLTagger](https://developer.apple.com/documentation/naturallanguage/identifying-people-places-and-organizations) targets people, places and organizations. The app combines possible names with exact occurrences of project-specific phrases, setting names, times and measurements. It preserves their spelling and source offsets. A name match boosts supported evidence. It cannot confer authority. The graph exists for the search, with no background crawl of unrelated folders. The semantic pass samples up to 96 candidates across files. The list discloses limited coverage and retains lexical and link matches even when no sentence model exists.

[Content tagging](https://developer.apple.com/documentation/foundationmodels/categorizing-and-organizing-data-with-content-tags) is useful for categorization. Its output can paraphrase or translate a subject. [Guided generation](https://developer.apple.com/documentation/FoundationModels/generating-swift-data-structures-with-guided-generation) constrains the response shape. A schema cannot guarantee accurate facts or offsets. Keep generated text out of the trusted graph. The [context budget](https://developer.apple.com/documentation/FoundationModels/generating-content-and-performing-tasks-with-foundation-models) covers instructions, input and output together. A long document or conversation can exceed it. Users can narrow the source to checked passages.

## What we tried

On this Mac, English, German, French, Spanish and Italian had sentence vectors. The local generative model also reported Japanese and Simplified Chinese support. Neither API reported Greek or Arabic support here. These are availability observations on one system. The fallback keeps link, name and literal search available. It makes no promise of multilingual semantic equivalence.

The fictional Atlas exercise checks an alarm, a missing timeout unit and an unrelated battery rule. To repeat the optional on-device comparison from the repository root on a Mac with the current SDK, use these standalone probes. They use only embedded examples and fresh local sessions. Neither ships in the app or runs in CI.

```sh
probe_dir="$(mktemp -d)"
xcrun swiftc -parse-as-library scripts/probe-apple-relationships.swift -o "$probe_dir/probe"
"$probe_dir/probe"
xcrun swiftc -parse-as-library scripts/probe-apple-timeouts.swift -o "$probe_dir/timeouts"
"$probe_dir/timeouts"
```

First, we compared a short alarm sentence with a correct paraphrase and a battery instruction that repeats the percentage and duration. Higher cosine similarity means the sentence vectors are closer. The same-language negative control ranked higher in four of five trials. This compares the sentence model alone, before the app checks other evidence.

| Sentence model, revision 1 | Alarm paraphrase | Battery distractor |
| --- | ---: | ---: |
| English | 0.497 | 0.681 |
| German | 0.563 | 0.644 |
| French | 0.920 | 0.934 |
| Spanish | 0.711 | 0.783 |
| Italian | 0.791 | 0.771 |

We then tried structured relationship extraction with Apple Intelligence. Neither model reliably separated different contexts.

| Three pairs on one Mac | Correct relation | Exact supporting quote | Main failure |
| --- | ---: | ---: | --- |
| Foundation Models default | 1/3 | 2/3 | Treated the battery as the same rule and the clarification as a duplicate. |
| Content tagging with the same relation schema | 0/3 | 0/3 | Invented a region and returned incomplete structured data once. |

The relationship task stretches content tagging beyond its intended use. A second, tags-only trial returned German labels for English text on a German Mac. Only one of six decoded tags appeared literally. A separate local experiment asked for relevant IDs among three candidates. Free-form JSON included the battery and the correct rule. A guided schema returned only the battery. Neither variant should decide the reader’s scope.

### Focused questions and editing

The second probe asked about five small passages. A free-form response got the decision right for the explicit definition and the actual conflict. It assumed seconds for a bare 30, borrowed milliseconds from a different setting and called 30 s and 30,000 ms conflicting. Structured extraction kept the missing unit blank and preserved both equivalent values. In the definition case it moved seconds to the value sentence, losing the true source of the unit. This suggests a narrower role for local generation. Extract candidate facts, require literal spans, and use typed conversions only when parameter, unit and scope are established. Keep the question open if grounding fails.

On a disposable copy of Atlas, the installed on-device model could propose two correct, independently reviewable replacements after a human specified seconds. Its recheck confused the export and collector settings. Extracting exact lines per file before answering recovered both request lines and both export values in one trial. Further runs still produced contradictions, duplicated quotes or omissions. In a previous authorized Codex session with the same recheck question and two revised files, the answer identified all four settings correctly. Provider instructions and generation settings differ. This is a case study. We kept the extra local model pass experimental. The app now recognizes the local model’s alternative excerpt markers, with the same unique-quote checks as other citations.

## Implementation and remaining questions

Use one local destination. Let the system supply Advanced where available and Core elsewhere. Read the actual context size when supported, keep the same checks for both, and preserve explicit provider and sharing preferences. The [M5 Pro replay](verification.md#m5-pro-replay) finished faster but produced more spurious gaps. A larger context does not justify sending more material or skipping verification. Assistant and Explore both use the system default for On This Mac. Local analysis and proposed changes keep their own response formats. The inference boundary fixes the destination before generation. The separate embedding provider keeps ranking independent of the model used to answer.

The local question path binds each requested detail to approved source IDs or an unsupported state. The extra planner reduced complete answers on new material on both Macs, so it remains in the study only. Keep the source identity in the app, and show missing information only for details the reader asked for. A selector may prioritize evidence, but dropping a source requires a recovery path. Before replacing any provider workflow, compare the same frozen examples and prompts across available models with explicit permission for each destination. Include negatives with identical numbers, multilingual paraphrases, changed files, repeated text, missing prerequisites and long documents. Report which suggested passages were useful and which required sources were missed. Record the number of results inspected. Assess missed consequences, exact citation and correction accuracy, unsupported assertions, latency and reviewer time separately. Require no stale or unapproved writes, no automatic sharing and no increase in missed critical consequences. A three-pair probe cannot establish parity or estimate real-world accuracy. An optional Core ML model, persistent storage and a full-project visualization remain deferred.
