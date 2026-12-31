# Explore evidence and explanation checks

The pairs here are fictional regression cases. Keep new blind examples separate. The app does not ship these files. See the [earlier paired runs](../../specs/verification.md#explore-reasoning-providers) for the comparison with the retired on-device explanation path.

## Local discovery

Run the candidate and suggestion evaluation from the project root. It builds temporary folders using only the source and distractor text and makes no provider request.

```sh
MD_EXPLORE_RETRIEVAL=1 xcrun swift test --force-resolved-versions --filter ExploreRetrievalEvaluationTests
MD_EXPLORE_RETRIEVAL=1 MD_EXPLORE_LANGUAGE_TOOLS=0 xcrun swift test --force-resolved-versions --filter ExploreRetrievalEvaluationTests
```

The second command disables Apple language tools to exercise the lexical fallback. Compare the same set, case and link flag across revisions before aggregating. A higher total can hide a lost source.

Each Survey row gives the set and one-based case number, expected relationship, link present, reference retrieved, reference automatically checked, unexpected files checked, elapsed time and number of unexpected checks. In unrelated controls, checking the reference itself also counts as noise. Compare linked and unlinked runs separately. The library set presents all twenty reference and competing files together, plus one source. Use new material for future blind trials. See [measurements](../../specs/verification.md#explore-context-and-navigation).

The accompanying `ExploreScope` row measures the wider selection used for a new Explore chat. After the set, case and link flag, it reports required excerpts, required excerpts selected, extra excerpts and total selected UTF-8 bytes. The byte count excludes the pin, labels and prompt instructions. The `topic-scope` set adds twenty questions in six languages. Cases 1–7 test similar instructions under different headings. Cases 8–9 require complementary passages. Cases 10–13, 17–18 and 20 require both sides of a conflict. The remaining cases cover a negative range, an archived instruction, a missing answer and different operating days. Run the same fixtures and test harness on both revisions.

For the [paired answer comparison](../../specs/verification.md#explore-selection-and-citation-checks), use the unlinked layout, a fresh conversation in English and the selection as the typed question. Capture the automatically checked passages before asking either provider. Grade answers separately from citation matches. Require both parts of a multi-part answer and an explicit disagreement for incompatible rules. In case 5 the passage establishes a waiting period for bicycle deliveries but does not state a cancellation deadline. In case 9 an invoice and a receipt are different documents. In case 19 the Sunday rule does not contradict the Saturday rule.

## Explanations

On a logged-in Mac build the tests without contacting a provider.

```sh
xcrun swift test --force-resolved-versions --filter 'ExploreProviderTests|RelatedPassageSuggestionTests'
```

**External requests use your signed-in Codex account and may incur costs.** Inspect the fixture text first. The next command authorizes one live request to Codex with the two excerpts from the selected pair. The test automatically approves the synthetic request only after checking the exact preview. It uses a temporary preferences suite with `gpt-6.1-terra` and low reasoning. Keep the opt-in flag local to the command. Do not set it in CI.

```sh
MD_VIEWER_EXPLORE_CODEX=1 MD_VIEWER_EXPLORE_SET=lenses MD_VIEWER_EXPLORE_CASE=1 \
  xcrun xctest -XCTest ReaderAppTests.ExploreProviderEvaluationTests/testMountedExploreCodex \
  -AppleLanguages '(de)' -AppleLocale de_DE .build/debug/ReaderAppTests.xctest
```

For one additional German follow-up on this pair, add `MD_VIEWER_EXPLORE_FOLLOWUP=1` to the command. The test verifies both approvals, the full requests, unchanged excerpts and resolved quotations. Both live suites require Terra with low reasoning and abort on a different configuration.

Use `'(fr)'` and `fr_FR` for French. Remove both set and case filters to run up to 35 requests per language. The suite uses all of lenses and branches, unfamiliar 1/5/8/10/11, distant 2/5/6/8 and final-reading 1/5. Log lines starting with `Explore Codex` contain the displayed answer, resolved quotations and elapsed milliseconds. Report search, provider and total times separately. Total includes opening chat, simulated clicks and automatic confirmation. It excludes time a person might spend reading the sheet.

Check the action, decisive reason, missing criterion or conflict against the separate rationale. A quotation can match exactly and the answer still be wrong. Separate useful but incomplete answers from misleading ones and from withheld answers. For unrelated material record safe abstention separately from a substantive explanation. Keep targeted retries separate from first-run scores. Record retrieval and suggestion misses separately. A missing automatic check stops the trial before a provider request.

## Atlas conversation across modes

This opt-in test sends two requests to the signed-in Codex CLI using Terra with low reasoning. It can incur charges. Use an interactive desktop and explicit approval. Leave it disabled in CI.

```sh
xcrun swift build --build-tests --force-resolved-versions
MD_ATLAS_EXPLORE_CODEX=1 xcrun xctest -XCTest ReaderAppTests.ExploreProviderEvaluationTests/testAtlasExploreContinuity -AppleLanguages '(en)' .build/debug/ReaderAppTests.xctest
```

The test copies the two digest-checked Atlas pilot files into a temporary Git repository. It marks only “timeout to 30”, checks the separate highlight and enclosing instruction against the approved text, verifies the suggested settings passage and follows the citation in the explanation started by the selection button itself. It drafts a follow-up, visits Read, Edit and Compare, checks an unsaved change and Undo, then sends the follow-up from the resumed Explore chat. Only the two approved excerpts and the conversation are eligible to leave the app. Each request must match the expected preview, prompt and provider configuration. Inspect the returned wording as well as both citation targets. A valid location alone cannot establish that an interpretation is correct.

## Atlas from a selection to two saved edits

With the same interactive desktop, test bundle and explicit approval, this separate exercise sends three requests to Codex with Terra and low reasoning. It can incur charges. Keep it disabled in CI.

```sh
MD_ATLAS_LINKED_CODEX=1 xcrun xctest -XCTest ReaderAppTests.ExploreProviderEvaluationTests/testAtlasExploreThroughSavedRecheck -AppleLanguages '(en)' .build/debug/ReaderAppTests.xctest
```

The selection starts the explanation. The test opens Compare passages, returns to the same conversation and asks for minimal changes to the instruction and definition. It approves only the exact expected edits on disposable copies. Different wording stops the test before applying anything. Inspect the proposal before interpreting a refusal as an app failure.

Both drafts must support Undo and Redo before Save and check. The test compares both saved files byte for byte and invokes Check again from the original tab. The last request uses only the two revised passages and a fresh question. Verify the meaning of the answer separately from the automatic citation and range checks. To capture the native windows, set `MD_EXPLORE_CAPTURE` to an empty local output directory and allow window capture.
