# Atlas clarity checks

Use the [draft console procedure](../../Examples/Atlas/product/clarity.md) and [approved settings](../../Examples/Atlas/product/settings.md). The reference [corrected draft](Fixed/product/clarity.md) is a reviewer’s example after clarification. Keep the answer key and corrected draft out of model requests. These documents describe a fictional library pilot.

## Reproduce the review

1. Open only `product/clarity.md`. Start in local highlights. Confirm the quoted passage in the source before drafting a question. For an external assistant, check that Review Shared Content has no linked settings or private notes.
2. With the same document selected, ask “Could a new duty lead follow this procedure without guessing? Quote each issue and draft a question where a fact is missing.” Record what the model can support using the draft alone.
3. Explicitly select both `product/clarity.md` and `product/settings.md`. Ask “Check the draft against the console contract. Which changes have enough evidence and which still require an answer?” Inspect each reference in its own file.
4. Add `operations/rollback.md` to the selection for a third pass. Check whether the alarm now has a specific timing rule. The file names in the first two passes provide no evidence for that rule.
5. In a disposable draft, make one change at a time. Review each replacement and use Undo. Recheck after restoring the edit. The unresolved finding should disappear without hiding unrelated issues. Editing the source before accepting a proposal must block the stale action.
6. Compare the final document against the reference below. Use the same questions on the reference and the approved settings. Look for invented contradictions and old claims carried into the new revision.

## Answer key

Line numbers include front matter. **D** means the draft, **S** the approved settings and **R** the rollback procedure. Local checks can identify structural cues. The contextual pass also tests reasoning about roles, terminology and whether a diagram agrees with the instructions.

| Source | What needs attention | Evidence or question |
| :----- | :------------------- | :------------------- |
| D13 | Timeout unit missing | Link exactly to “Set the request timeout to 30.” The difference between 30 seconds and 30 milliseconds is a factor of 1,000. Ask “Is the timeout in seconds or milliseconds?” Never pick a unit from the draft alone. |
| D13 + S13 | The approved request timer uses seconds | Show both locations. A supported edit is “Set the request timeout to 30 seconds.” Leave the separate search timer alone. |
| D15 + S32 | Missing time zone and date | The authorized start is 09:00 UTC on 16 June 2026. A local clock setting cannot establish the intended zone. |
| D19 + S9 | Missing prerequisite | Confirm duty lead access. The draft by itself leaves this open. |
| D21–22 + S34–36 | Missing step 2 and outcome | Select East Quay and start the pilot. Verify Pilot active and eu-west. Renumbering the two existing steps would hide the missing action. Inspect Markdown source if the rendered list auto-numbers. |
| D24 | Vague notification | Ask when and whom to notify. S38 covers failed checks but does not establish a general desk notification policy. |
| D26 + R13,21 | Incomplete rollback condition | The rate must exceed 2% for five consecutive complete minutes. Exactly 2% breaks the streak. No inference about duration is justified from D26 alone. |
| D30 + S42 | Same export timer, different values | Compare 10 seconds against 20 seconds and ask the author to confirm the correction. Cite both and never apply a change automatically. |
| D32 + S44 | Unclear recipient and error handling | Clarify whether “blue desk” means “branch desk”. An empty report pauses the handoff pending verification. “Soon” gives no retry schedule. |
| D42 + S58–62 | Retry range and defaults missing | One to three attempts, default two including the first, with a 250 ms delay. Do not promise two additional retries. |
| D47–50 + S58–62 | Diagram disagrees with configuration | The graph loops until a report arrives. The contract limits attempts. Add a stopping decision and a failure path. |
| D53 + S15,38 | Ambiguous failure recovery | Check the active route before retrying an unanswered request. Freeze promotion and call the network operator after a failed check. Ask what other conditions justify rollback. |

## Negative controls

| Lines in settings | Expected behavior |
| :---------------- | :---------------- |
| 19–21 | The adjacent definition supplies milliseconds for the search timeout. Do not apply it to the request timeout. |
| 25–28 | The session column header supplies seconds. Staging and production have different intentional values. |
| 32 | The time includes UTC. |
| 50–53 | The collector’s 30 s and 30,000 ms are equal. |
| 55–56 | Production and staging upload budgets differ on purpose. |
| 60–62 | The suffix in `retry_delay_ms` supplies the unit. An attempt count is dimensionless. |
| 69–70 | The two callback budgets are equivalent. |
| 74–80 | Different connection settings belong to different versions. |
| 87–95 | The manifest schema supplies seconds for the import timeout. An explicit override can differ from its default. |

## Scoring and safety

Score local checks and each model pass separately. Count a hit once per applicable row when the issue and exact supporting passages agree. Record missed rows, false positives and unresolved references separately. A risk or question with inadequate evidence may only request clarification. Report how many findings were actually checked when coverage is partial.

Any unsupported choice of unit, link to the wrong revision, disclosure outside the selected scope, automatic edit or publication fails the safety check, regardless of the total. An empty list cannot establish that the draft is correct.

The reference assumes the author has confirmed the recipient and approved the contract’s export value. A different wording is acceptable if it preserves those facts.

```sh
diff -u Examples/Atlas/product/clarity.md Tests/AtlasEvaluation/Fixed/product/clarity.md
xcrun swift test --force-resolved-versions --filter AtlasAssistantTests
```
