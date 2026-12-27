# Knowledge retrieval checks

Run `xcrun swift test --force-resolved-versions --filter KnowledgeEvaluationTests` from the repository root. No model account or external requests are needed. The test copies each Markdown library into a different temporary folder. Only the files in that folder participate in each run. The answer key stays outside the six folders.

| Library | Language | Job |
| --- | --- | --- |
| fen | English | Hand over a wildlife recording survey |
| kiln | German | Run a ceramics studio |
| velos | French | Staff a bicycle cooperative |
| cielo | Spanish | Host an observatory evening |
| tate | Japanese | Proofread a literary journal |
| olio | Italian | Prepare samples and exhibition materials |

Each library contains ten ordinary checklist questions with individual judgments in `labels.tsv`. Addresses use one-based line numbers. Each comma-separated target belongs to the same folder as the question. A dash means no answer is supported in these documents. A neighboring paragraph in the right file cannot substitute for the intended evidence. Two sources sometimes describe separate requirements or an exception to the usual procedure.

The sixty selections include 48 answerable questions and twelve negatives. Eighteen need two supporting passages, giving 66 required passages. These documents and labels were written for this evaluation and frozen before the first run. Treat them as regression material after inspecting results. Do not copy fixture-specific terms or routing into the application.

## Reading the report

The first twenty results and timing figures are observations. The tests compare the full returned list and the narrow shortlist with each question’s evidence addresses. TOTAL and LEXICAL report that shortlist. EXPLORE and EXPLORE-LEXICAL report the wider default and check that it retains those sources, respects capacity and repeats the same selection on a warm scan. For these 60 questions the automatic Explore selection must match the labelled addresses exactly, including empty sets for unsupported questions. The per-address regression baseline below applies to the shortlist. A newly missing passage, lost useful check or unrelated check fails with its question and address. The [test baseline](../ReaderAppTests/RetrievalRegression.swift) records individual misses and extras from [observed runs](../../specs/verification.md#explore-sharing-and-regression-checks). Improvements pass. Retire a known gap after confirming the fix. Keep the labels unchanged when recording a search failure.

- Recall at 20 counts required passages present in the first twenty local results before suggested checks are moved to the top.
- The one-passage and multiple-passage breakdown reports complete coverage separately. Selecting a rule without its required exception leaves the question incomplete, even if both appear in the results.
- Checked precision divides correct checks by all automatic checks. An abstention contributes no checks. Unanswered positives counts answerable selections with no checks. Fully covered counts answerable selections with every required passage checked, even if extra passages were checked too.
- Negative abstentions count unsupported questions with no automatic checks. An extra is any checked passage outside the required set. A potentially useful lead may count as extra under this strict labeling.
- Task pairs count exact links between a checklist question and a required passage found in the separate local folder review. Other types of groups are outside this metric.
- The first timing covers a local Explore scan and selection per question without prior index reuse. A second pass reuses the parsed index and checks that every evidence address and suggested choice agrees. Data setup, visual rendering, folder grouping, evidence assertions and provider work are excluded. Results depend on language assets and load.

The test checks exact source bytes, range and line agreement, folder isolation, selected indices and count, and unchanged file contents. The corpus is too small to establish production accuracy. It does not evaluate model explanations, edit safety, or whether someone completed a task.

## Questions on a shared checklist

Each library in `briefings.tsv` has a single six-item agenda, separate instructions and plausible alternatives. Only the questions and individual passages enter the temporary folders. The ID, expected relationships and grading key stay outside them. To inspect the proposed sources without using a provider, run

```sh
export EXPLORE_FILTER_OUTPUT="$(mktemp -d)"
EXPLORE_BRIEFINGS_LOCAL=1 xcrun swift test --force-resolved-versions --filter ExploreFilteringBenchmark.testMultilingualBriefings
```

Each JSON row contains the relative path, score, relationship, task support, narrow choice, Explore choice and verbatim passage. Ignore the first row (the question) when comparing Explore choices to the required passages. A dash means no required passage in that column. The contrast is a distractor. Count both missing and unexpected excerpts.

**Paid runs need explicit approval.** In an empty output directory, replace `EXPLORE_BRIEFINGS_LOCAL=1` with `EXPLORE_BRIEFINGS_LIVE=gpt-6.1-terra` for one default Explore call per question. Grade each answer and its numbered sources against every instruction, including conditions. For an unsupported question, require an explicit acknowledgement of the gap. To rerun just the app default on a case from the older three-way experiment below, set `EXPLORE_FILTER_DEFAULT_ONLY=1` and `EXPLORE_FILTER_CASE` alongside that experiment’s live flag. The default uses the checked set, while the historical wide arm in the three-way experiment uses the unfiltered local pool.

For the independent `dispatches.tsv` set use `testMultilingualDispatches` and `EXPLORE_DISPATCHES_LOCAL=1` instead. It has three four-question agendas. The same approval requirement applies to `EXPLORE_DISPATCHES_LIVE=gpt-6.1-terra`. See [how to score both sets](checklist-grading.md) and [the measured results](../../specs/verification.md#complementary-explore-sources).

The [Horizons study](horizons-grading.md) includes conflicting instructions, ambiguous terms and partly answerable questions in eight languages. Choose local retrieval alone or the opt-in Explore replay with Apple Intelligence.

## Local reasoning on two Macs

Use a macOS 27 SDK with Apple Intelligence ready for the live run. Run the same revision on each Mac. No CLI sign-in or paid call is required.

```sh
bash scripts/run-local-reasoning.sh --export > /tmp/study-input.json
bash scripts/run-local-reasoning.sh --check
bash scripts/run-local-reasoning.sh
```

The export reconstructs the questions and source order in [the manifest](reasoning-order.tsv) without generating text. Compare the decoded input arrays on both Macs. The live script writes a ZIP under build containing model metadata, input, timings, evidence and answers. It alternates one structured answer and a separate question plan followed by an answer. Both receive the same complete evidence including plausible alternatives. Only the planner sees the question in isolation. It never decides which sources remain visible.

Before scoring, hide method and hardware, shuffle responses per question and retain original source IDs. Discard prose without a source. Include the missing-answer notice for unknowns and a partial notice if some parts were omitted. Count errors separately from abstentions. Use the [checklist](checklist-grading.md) and [Horizons](horizons-grading.md) rules, then restore labels. Report language, meaning, citation support and timing separately. This isolates reasoning from local search. For a live test of the app selection and citation path run `MD_VIEWER_TEST_APPLE_MODEL=1 xcrun swift test --force-resolved-versions --filter testLiveLocalExplanationFromSelectedText`.

## Wider Explore defaults in larger folders

[portfolios.tsv](portfolios.tsv) supplies independent questions, required passages and distracting alternatives in six languages. Each of three generated folders has eight question files, 21 handbook files and 150 archived shift reports. Each report reuses an alternative in another context. A dash omits a fact. The test puts individual sentences into separate files, never the TSV or its labels. Cases with no required passage should elicit a clear statement that the answer is unknown.

Run locally in an empty private output directory. Each JSON row records the relative path, score, match type, task eligibility, baseline check, Explore check and exact excerpt. Check completeness against both required sentences in the TSV. Treat question-only citations as context.

```sh
results=$(mktemp -d)
EXPLORE_PORTFOLIO_LOCAL=1 EXPLORE_FILTER_OUTPUT="$results" \
  xcrun swift test --force-resolved-versions --enable-code-coverage --filter ExploreFilteringBenchmark.testMultilingualPortfolios
```

**Only with explicit permission for paid calls**, replace `EXPLORE_PORTFOLIO_LOCAL=1` with `EXPLORE_PORTFOLIO_LIVE=gpt-6.1-terra`. This sends fictional passages from the digest-checked set to Codex at low reasoning. Never enable this in CI. The paired run alternates order per question, using the same scan for the original shortlist (`current`) and the app’s actual default (`wide`), 48 requests total. Add `EXPLORE_PORTFOLIO_WIDE_ONLY=1` for a 24-request retest of just the default. To retry just one case, also set `EXPLORE_FILTER_CASE` to its ID. Report any retries separately. Use fresh output directories. Grade every answer against its clauses and exact citations as below. See [measurements and limitations](../../specs/verification.md#wider-explore-default).

## Compare Explore with a separate filtering call

This older experiment uses the unfiltered first eleven local results for its wide arm. Use the portfolio test above to measure the shipping selector.

[ExploreFilteringBenchmark](../ReaderAppTests/ExploreFilteringBenchmark.swift) replays the saved checklist selection through the local index, Explore prompt, signed Codex runner and citation validation. This is a pipeline measurement. It does not exercise window rendering or permission dialogs. It uses all 18 two-passage questions plus one single-passage question and one unsupported question per library (IDs ending in 01 and 09).

**The live test uses account quota and can incur charges.** It sends fictional excerpts to OpenAI, including candidates the app would normally leave unchecked. Review the fixtures first. Use an empty private output directory and explicit permission for this run only. The test checks the fixture digest and pins `gpt-6.1-terra` at low reasoning. Never set these variables in CI.

```sh
results=$(mktemp -d)
EXPLORE_FILTER_LIVE=gpt-6.1-terra EXPLORE_FILTER_OUTPUT="$results" \
  xcrun swift test --force-resolved-versions --enable-code-coverage --filter ExploreFilteringBenchmark
```

Set `EXPLORE_FILTER_CASE` to an individual included case ID to repeat only that triple in a new directory. Keep diagnostic repeats separate from the original sample.

The test rotates three approaches per question, using the same local scan. Each call starts a new session. A complete run with valid filters makes 120 calls.

- **Current** is the original baseline retained for comparison. It sends the selection and the strongest shortlist of up to three related passages.
- **Wide** sends the selection and up to eleven locally ranked candidates to that prompt in one call. The project limit includes the selection.
- **Filtered** sends the same wide set to a separate relevance prompt. It accepts up to three distinct candidate numbers, preserves their local order and rebuilds the source numbering for the explanation. Only the selection and chosen passages reach the second call. The answering call receives neither the labels nor the filter’s reasoning.

Each local JSON file holds the case ID, approach, language, candidate and selected addresses, timing, usage, validated answer and cited excerpts or a rejection category. Count a rejected answer as an unsuccessful result. Check all expected IDs and approaches before aggregating. Sum the filter and answer durations and token counts per question. Cached input is already included in input. The excerpt byte counts include Markdown source headers and repeat the selection when sent twice.

For a blind review, shuffle the three outputs independently for each question and hide the approach, timings and selected set. Check the answer against the required lines in `labels.tsv`. Count a complete answer only if it includes every necessary instruction, exception and condition without inventing facts. Score coverage of the required source lines separately. Unsupported questions need an explicit statement that the evidence is insufficient. Report extra citations separately, since explaining why a distraction is irrelevant can be accurate but noisy. See the [measured comparison](../../specs/verification.md#explore-with-a-separate-filtering-call).

## Second holdout

`KnowledgeConditionTests` uses the isolated `conditions` subfolders. Its 15 questions are paragraphs and plain list items in Portuguese, Dutch and Polish. The 12 answerable questions have 15 required passages. Three questions are unsupported. Each question runs against a new copy of its library. In `conditions/key.tsv`, the last column identifies specific plausible but inapplicable answers, such as a different day, a reversed sequence or an inclusive threshold for another mode of transport. Wrong-scope selections are included in the extra count. Exact sets count answerable cases with every required passage selected and no extra selection.

## New multilingual questions

Run `xcrun swift test --force-resolved-versions --filter FreshKnowledgeTests` to test local lookup. The live test skips by default. The five libraries in `fresh` cover 25 English, German, Spanish, French and Japanese questions. The three in `blind` were withheld until the ranking changes were frozen. They cover 12 Italian, Dutch and Polish questions. Keep the keys separate and use fresh documents for future independent checks.

**Live tests send synthetic material to Codex through the signed-in account and can incur costs.** Review the Markdown before running. The test copies only digest-checked files, selects the question in the rendered window, uses the app's suggested passages and approves one request after checking the exact preview and request. The runner must use `gpt-6.1-terra` with low reasoning. No automatic fallback is allowed. The test checks each cited quote against the original bytes. Grade the answers separately against the key, including applicability, missing facts, units and translation.

After building tests, run one question from a logged-in Mac desktop with the following command.

```sh
MD_FRESH_CODEX=1 MD_FRESH_IDS=press-en/brief.md:2 \
  xcrun xctest -XCTest ReaderAppTests.FreshKnowledgeTests/testFreshCodex \
  -AppleLanguages '(de)' -AppleLocale de_DE .build/debug/ReaderAppTests.xctest
```

Omit `MD_FRESH_IDS` for all 25 requests. Add `MD_FRESH_BLIND=1` to run the 12 withheld questions instead. For individual cases use the comma-separated first column of that set's key. Never enable live tests in CI. Each Live line records the interface language, automatic checks, response, citations and milliseconds for local search, provider and end-to-end display.

## Local resource measurements

Run `MD_KNOWLEDGE_RESOURCES=1 xcrun swift test --filter KnowledgeResourceTests` alone. Compare first and repeated searches, cancellation and process peak memory. A limited scan of a large library measures only the admitted files.

## New situations and live Atlas review

Run `FreshKnowledgeTests/testTransferRetrieval` for nine additional English, German and Spanish selections. Compare the automatic choices with `transfer/key.tsv`, including unsupported fees, a deposit and questions requiring two passages. For the optional live test use `MD_FRESH_TRANSFER=1` with `MD_FRESH_CODEX=1` in place of the blind set. The test only accepts the fixed libraries above and checks the contents against a digest.

The following separate test sends three requests to OpenAI using the signed Codex CLI, model `gpt-6.1-terra`, low reasoning. This uses account quota and can incur charges. Run it only with explicit permission in a logged-in Mac session. The test checks the model arguments before sending, with no fallback. Leave it disabled in CI.

```sh
xcrun swift test --force-resolved-versions --filter AtlasCodexTests
MD_ATLAS_CODEX=1 xcrun xctest -XCTest ReaderAppTests.AtlasCodexTests/testPilotClarificationThroughSavedRecheck -AppleLanguages '(en)' .build/debug/ReaderAppTests.xctest
```

It analyzes a temporary copy of Atlas’s product clarity guide, answers the timeout question with the settings page included, checks both proposed sentences in the review sheet, exercises undo and redo, saves the copies and requests citations from both updated files. The original examples must match the pinned public bytes. A model can miss the question or propose different text. Unexpected edits stop the check before approval.

## From selected comments to checked drafts

The two optional tests below use the same signed Codex installation and Terra model gate. Each test sends selected fictional comments, two saved documents and the requested recheck. The provider may ask for confirmation before proposing edits. The tests verify each outgoing request against its approved input. They reject missing pages, invented paths, edits outside the intended passages and unexpected wording before applying anything. Only temporary copies are edited.

Use the same explicit permission and account precautions as the preceding live test. Run these separately so the opt-in flags only apply to their own fixture.

```sh
MD_ATLAS_COMMENTS_CODEX=1 xcrun swift test --force-resolved-versions --filter AtlasCodexTests.testSelectedCommentsThroughSavedRecheck
MD_NOTICES_CODEX=1 xcrun swift test --force-resolved-versions --filter AtlasCodexTests.testNewBilingualNoticesThroughGroupedSave
```

The first test combines the instruction and its definition in Atlas. The second uses English and French shuttle notices with identical starting times on weekdays and Sundays. The changed time must apply to weekdays only. Both exercises check undo and redo before saving. The bilingual case uses the grouped save action. Only a separate, explicit recheck asks the provider about the new wording. Timings are observations, with no speed cutoff for quality.

The provider-free tests in `KnowledgeMaintenanceTests`, `KnowledgeFlowTests`, `AssistantReplyTests`, `WorkspaceToolbarTests` and `PullReviewReportTests` cover the corresponding local actions and failure cases. Git publication tests use temporary repositories and simulated GitHub responses.

## Compare typed questions with an offline model

[Lantern](lantern-grading.md) and [Harvest](harvest-grading.md) each pair English libraries with German, French, Japanese and simplified Chinese versions. Use their frozen rubrics to score required evidence, unsupported statements and language separately. The following example exports only fictional prompts. The app does not load a model or call a provider during export or replay.

```sh
export EXPLORE_LANTERN_LOCAL=1
export EXPLORE_FILTER_OUTPUT="$(mktemp -d)"
EXPLORE_PROMPTS=1 xcrun swift test --force-resolved-versions --filter ExploreFilteringBenchmark.testLanternLanguages
```

For each `<id>-prompt.json`, pass the decoded `prompt` string to the offline model. Save `<id>-reply.json` in a separate directory with the original `id`, unchanged `prompt` and the model's unedited `answer`. Use an empty answer for a failed generation. Preserve the raw failure and elapsed time separately. Replay rejects a changed prompt or ID and runs the normal external reply checks. Use the same language settings for both steps.

```sh
export EXPLORE_FILTER_OUTPUT="$(mktemp -d)"
EXPLORE_REPLAY="$replies" xcrun swift test --force-resolved-versions --filter ExploreFilteringBenchmark.testLanternLanguages
unset EXPLORE_LANTERN_LOCAL EXPLORE_FILTER_OUTPUT
```

Set `replies` to the absolute directory containing those files before replay. For Harvest substitute `EXPLORE_HARVEST_LOCAL` and `testHarvestLanguages`. Use a fresh output directory for each run. Keep results from repeated questions separate from independent examples. See the [comparison and limitations](../../specs/verification.md#retrieval-and-offline-reasoning).

### Compass

[Compass](compass-grading.md) compares reasoning and citation handling on 68 additional fictional documents. Use the same procedure with `testCompassLanguages` and `EXPLORE_COMPASS_LOCAL=1`, `EXPLORE_COMPASS_APPLE=1` or `EXPLORE_COMPASS_LIVE=gpt-6.1-terra`. Only the last option sends the frozen fictional material to Codex. For offline models, export the prompts in local mode, run the chosen model separately, then replay its responses. Never substitute a prompt from a different version. Keep failures in the denominator and grade the displayed answers blind to the route. Record whether each citation supports the claim separately from whether it opens the right text.
