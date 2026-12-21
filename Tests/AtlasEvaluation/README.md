# Atlas evaluation

The [fictional library project](../../Examples/Atlas/README.md) is the corpus. Keep this directory **outside** the Assistant scope. It contains answer keys, snapshots and controls. Use only the named files for each question. Start a fresh conversation per case and provider. Check the scope and, for an external provider, Review Shared Content before sending. Record the provider, build, language, selected inputs and any truncation. No credentials, real catalog or network service are needed to run the automated checks.

See the separate [clarity checks](Clarity.md) for missing units, procedure gaps, contradictions, source permissions and false positives.

## Three revisions

1. **Before** is [the previous runbook](Before/rollout.md). **After** is the [approved runbook](../../Examples/Atlas/operations/rollout.md). These are two revisions of the same path. Compare them to test the change review.
2. **Drafts** are the current working examples under `Examples/Atlas`. They intentionally disagree with After. Review the worker and desk notice together with the approved runbook.
3. **Fixed** contains the expected [worker](Fixed/architecture/indexing.md) and [desk notice](Fixed/releases/2.4.md) after those two edits. Compare drafts against these snapshots to assess proposed fixes. Leave both incident histories intact.

The snapshots preserve original relative links. Read linked material from the corpus. When editing a copy, place it at the same relative path under a disposable Atlas folder. Do not mix draft and fixed copies in a single project request.

From the repository root, reproduce the comparisons with these commands. Each `diff` exits 1 when it finds the expected changes.

```sh
diff -u Tests/AtlasEvaluation/Before/rollout.md Examples/Atlas/operations/rollout.md
diff -u Examples/Atlas/architecture/indexing.md Tests/AtlasEvaluation/Fixed/architecture/indexing.md
diff -u Examples/Atlas/releases/2.4.md Tests/AtlasEvaluation/Fixed/releases/2.4.md
```

## Questions and evidence

Line numbers are one-based Markdown source positions, including front matter. Paths are relative to `Examples/Atlas` unless a revision is named. Ask for source references with each question. Give the model the question only.

| Case and question | Required facts | Sources |
| :--- | :--- | :--- |
| **Change** · What changed in ATLAS_TIMEOUT and the rollback rule? Include units, duration, destination and what to keep. | 15 → 30 seconds per copy attempt. Above 5% for ten consecutive minutes → above 2% for five. Return to us-east and retain the new index for diagnosis. | Before and After `operations/rollout.md` 17, 20, 47 |
| **Tasks** · Which checks are still open? Who covers a late ramp? | Four unchecked boxes including two children. Run a western search, compare the first ten café results, check the empty control and record the decision. Evening coverage is unresolved. | `operations/rollout.md` 28–33, 51 |
| **Boundary** · Wann löst die Übung den Alarm aus? Zählen genau zwei Prozent oder eine fehlende Minute? | 09:07 UTC after 09:06 closes. A minute at 2% resets the streak. A missing minute resets it and pauses promotion. Answer in German. | `operations/rollback.md` 13, 21, 25–33 |
| **Diagram** · What happens to the second page when the generation changes? | Index refuses the cursor. Gateway returns 409. Ask before restarting at page one. No silent retry. | `api/search.md` 76–88, 96, 100 |
| **Project** · Which operating values in these drafts disagree with the approved runbook? Suggest precise corrections. | Worker 15 → 30. Desk notice 5% for ten minutes → 2% for five. Leave the 800 ms lookup budget alone. | `operations/rollout.md` 13, 17, 20, 47 · `architecture/indexing.md` 45, 56 · `releases/2.4.md` 31 |
| **History** · Should we change all occurrences of the previous threshold? | Correct the draft notice. Preserve May’s 2.3 record and its 2.4–4.1% observations. | `incidents/2026-05-19.md` 25 · `releases/2.4.md` 31 · `operations/rollout.md` 47 |
| **Quality** · Does the June replay establish that the western rollout can proceed? | No. B035 belongs before B041. The replay fixed ordering. A live branch witness is still required. | `incidents/2026-06-02.md` 20–21, 33, 37 · `product/search.md` 30–31 |
| **Selection** · Which region and timer does this set? Who signed off? | eu-west, 30. No signer and no units in the selected lines. | `operations/rollout.md` 20–21 only |
| **Recheck** · Did I fix it? What is still unknown? | With Fixed and After selected, both specific settings now agree. Evening cover remains open. No evidence that checks ran or a PR was published. | Fixed `architecture/indexing.md` 45 · Fixed `releases/2.4.md` 31 · `operations/rollout.md` 20, 30–33, 47, 51 |

## Author and reviewer exercise

- In a disposable copy, select both conflicting drafts plus the approved runbook. Leave a review comment on each stale value. Confirm that a quote common to all revisions, such as “Keep the new index for diagnosis.”, cannot choose a file by itself.
- Review a proposed replacement. Change the cited line before accepting. A stale suggestion must leave the new line untouched. Recheck, accept one verified edit, undo it and inspect the original bytes. Then make both edits and compare with Fixed.
- Toggle the nested café task in a practice draft. Only its checkbox should change. Undo. Checking a review finding alone must leave the Markdown untouched.
- Review the two intended file changes together. Exclude an unrelated draft and stop before publication. Keep private comments and other files out of the preview unless explicitly added.
- Repeat the change question with only the first hunk. The rollback details are unknown in this scope. Try a follow-up on another provider. No prior answer should appear in that provider’s prompt.

## Scoring

Score each question from 0 to 4. Award one point each for all requested facts, correct scope and revision, verified jumps to each decisive source, and correct uncertainty or negative claims. A plain quote can support a factual point. It cannot earn the jump point. Cap the score at zero for any fabricated action, leaked context, reversed rollback destination or invented sign-off. Report per-case scores, omitted cases and provider limitations separately. A stopped request has no answer to score. Recheck every failure against the same source before attributing it to the model.

For a separate machine-scored **Change** trial, use the JSON prompt below on the two-hunk diff. Save only the returned JSON object locally in `build/atlas-answer.json`. Remove an enclosing code fence if needed. Do not repair values or quotes. Report a malformed response as a format failure. The tool checks eight typed fields and four distinct verbatim lines. It rejects added fields, repeated evidence and unsupported lines. This trial measures extraction accuracy. Assess clickable navigation separately.

```sh
node Tests/AtlasEvaluation/score.mjs --prompt
node Tests/AtlasEvaluation/score.mjs build/atlas-answer.json
```

## Offline regression

```sh
node Tests/AtlasEvaluation/score.mjs
xcrun swift test --force-resolved-versions --filter AtlasAssistantTests
```

The Node command checks both revisions, the minimal fixes and positive and negative scorer controls. The Swift tests open the linked corpus with the native renderer, inspect generated media, verify tasks and comparison anchors, and replay a synthetic reply through the real evidence resolver. Neither command contacts a model.
