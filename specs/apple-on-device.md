# What can stay on this Mac?

December 22, 2026 · [Connected review](reader.md#connected-review) · [Evaluation record](verification.md#local-discovery-and-apple-intelligence)

**Keep discovery and the review controls independent of any generative model.** Use Apple Intelligence for optional interpretation on eligible Macs. Retain the reader’s explicit choice of Codex or Claude Code for harder questions. We found no evidence that one model can replace another without a quality tradeoff.

See the [local review plan](assistant-refactor.md) for subsequent work on structured questions, answers and edits. The initial probes below record the earlier baseline.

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

Apple recommends [NLEmbedding for similarity](https://developer.apple.com/documentation/NaturalLanguage/NLContextualEmbedding). Contextual token embeddings can require [additional assets](https://developer.apple.com/videos/play/wwdc2023/10042/). The app requests no downloads. It compares available same-language sentence vectors using Accelerate, with a bounded in-memory cache keyed by language, model revision and text digest. The language recognizer can misclassify short or mixed text.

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

## Next decision

Before replacing any provider workflow, compare the same frozen examples and prompts across available models with explicit permission for each destination. Include negatives with identical numbers, multilingual paraphrases, changed files, repeated text, missing prerequisites and long documents. Report which suggested passages were useful and which required sources were missed. Record the number of results inspected. Assess missed consequences, exact citation and correction accuracy, unsupported assertions, latency and reviewer time separately. Require no stale or unapproved writes, no automatic sharing and no increase in missed critical consequences. A three-pair probe cannot establish parity or estimate real-world accuracy. An optional Core ML model, persistent storage and a full-project visualization remain deferred.
