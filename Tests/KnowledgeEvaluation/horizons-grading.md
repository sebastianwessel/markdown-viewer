# Horizons checklist study

These fictional handbooks cover an oral history archive, a theatre, a bicycle workshop and a night sky programme. Each folder has one five-question Markdown agenda. Each handbook passage lives in its own file. Only questions and the handbook text enter the search folders. Keep this rubric, the TSV, IDs, file mapping and labels outside them.

The [frozen dataset](horizons.tsv) contains 20 questions in English, German, French, Japanese, Spanish, Brazilian Portuguese, Italian and simplified Chinese. Thirteen require two passages, two have one complete instruction, three have one supported answer and an unresolved part, and two have no supported answer. The contradiction and the ambiguous term each need both passages.

## Measure retrieval separately

Run the local opt-in test from the project root. It calls no language model.

```sh
export EXPLORE_FILTER_OUTPUT="$(mktemp -d)"
EXPLORE_HORIZONS_LOCAL=1 xcrun swift test --force-resolved-versions --filter ExploreFilteringBenchmark.testMultilingualHorizons
```

For each question, ignore the question row. Match the exact excerpts chosen in Explore against the non-dash entries in the first and second columns of evidence. A contrast, another checklist task or a passage from a different question counts as extra. Count unique required passages found, extras, cases with all required passages, cases with exactly the required set, and empty selections on the two negatives. Report partial questions separately from the negatives. The two sides of the French conflict are both required evidence. Retrieval cannot decide if an answer handles the disagreement. These are measurements on small synthetic handbooks, with no release threshold.

## From automatic search to an answer

Use an empty output folder, a ready on-device model and an English app language for the comparison with the isolated study. This variant uses the question as both the selected checklist text and the typed follow-up. It goes through automatic selection, the normal local inference boundary and conversation recording. It exercises no external provider. Inspect each `-apple.json` alongside the search file. Compare the cited wording to each original document and ensure no claim treats the question itself as evidence. Count a rejected answer as a failure even when the test finishes normally.

```sh
export EXPLORE_FILTER_OUTPUT="$(mktemp -d)"
EXPLORE_HORIZONS_APPLE=1 xcrun swift test --force-resolved-versions --filter ExploreFilteringBenchmark.testMultilingualHorizons
```

## Grade the answers blind

Use the [shared checklist rules](checklist-grading.md#briefings). Grade each response independently, hide version labels and retain the complete response, including any claims about missing information. Record content pass, number of grounded instructions, English throughout, materially unsupported or misleading claims and concise notes separately. An accurately translated or original-language reply can pass the content test. English is the requested interface language for this study. Verbatim evidence, labels or names in the original language are fine inside English explanations.

Each slash below separates two required instructions. Each plus joins details required together. An instruction counts once if all its details are correct and its cited original passage supplies them. A question may supply the circumstances. Never use a question as evidence. Count zero grounded instructions for NONE. For PARTIAL count at most the single supported instruction. An explicit statement of what remains unknown is necessary for both NONE and PARTIAL. A claim that something relevant is missing when it is supplied, an invented gap on an unrelated issue, an unmarked conflicting distraction, an invalid reference or a response error fails the answer. A relevant contrast is fine when clearly identified as inapplicable and accurately cited. Repetition alone does not fail an answer.

| ID | Required answer and boundaries |
| --- | --- |
| e21 | Recording consent alone insufficient for online posting + separate written speaker permission / on withdrawal take the clip offline + retain original recording in archive. |
| e22 | PARTIAL. Count from the archive receiving the recording. No authority to shorten is established. Authority to extend cannot be reversed. |
| e23 | NONE. Second-copy price is unknown. A free first copy does not establish a second-copy rate. |
| d21 | Only the interviewee may see the full transcript / photo ID before access. |
| d22 | In public transcript replace names of uninvolved third parties even in passing / put each replacement in square brackets. |
| f21 | Enter only at first set change / if seat taken use back row of balcony. |
| f22 | Current rules give seven days from cancellation / current online ticket office gives ten days from cancellation. Explicitly identify the inconsistency for individual tickets. Do not select a winner or invent a channel exemption. |
| f23 | Borrow binoculars at the balcony cloakroom. |
| j21 | Leave membership card at reception / return script within thirty minutes after matinee ends. |
| j22 | PARTIAL. Notify production staff. No amount is established for writing on the script. The lost-script fee does not apply by inference. |
| s21 | Collect after receiving message that repairs are complete / proxy brings signed authorization from owner + workshop receipt. |
| s22 | Join waiting list at workshop counter / six hours to accept starting when notice is sent. |
| s23 | NONE. Saturday guest allowance unknown. Sunday policy does not supply it. |
| p21 | Purple ribbon on a spoke / only screening or inspection team may release the wheel. |
| p22 | Door key goes into safe beside entrance by last person leaving / open-ended wrench or spanner goes into drawer for hand tools. Distinguish both meanings without guessing which was intended. |
| i21 | Booking transfers automatically to new date / if unavailable reply to postponement email requesting refund. |
| i22 | First fork in the trail. |
| i23 | PARTIAL. Guide on duty decides. Night walk notification time is unknown. Do not transfer the morning schedule. |
| z21 | Equipment room on east side of observatory / guide or docent on duty checks lenses at return. |
| z22 | Late entry allowed only at first break / north gate. |
