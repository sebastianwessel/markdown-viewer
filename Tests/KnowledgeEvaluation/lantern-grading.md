# Lantern multilingual study

The frozen [Lantern data](lantern.tsv) has SHA-256 `1ebf1924d5bba020dcb3616aa6b4802a77612e0e2178be471d5b36d5cc8cb2fa`. Every situation has an English source set and a matching German (111–113), French (114–116), Japanese (117–119) or simplified Chinese (120–122) set. The numeric suffix identifies the pair. All rules are fictional.

## Procedure

- Build each folder as a separate library with one Markdown checklist and one Markdown document per non-dash passage. Preserve row order within each folder. Eight libraries yield 68 files. Keep this rubric, the TSV, internal IDs and expected-answer labels out of the model inputs.
- Run the English sources with English output, the other sources with the matching output language, then the latter with English output. Report each group separately. These 36 turns cover 12 situations. Each non-English language represents a different domain, so differences cannot isolate a language effect.
- Freeze retrieval changes before inspecting these results. Save the ranked, selected and sent passages in order. Separate rankings, approved context and final answers. Track missing required passages, extras, evidence completeness and empty selections. The first and second columns of supporting evidence contribute 18 required passages per group of 12. Exclude the question from evidence counts. Report extras even when they disambiguate a rule.
- Keep the same question, language, selection and source order across models in controlled comparisons. Record any prompt, source or tool differences in end-to-end runs. Capture model revision, actual quantization, runtime, hardware, context budget, cold load, retrieval, generation and validation timings where available. Record failures, retries and final user-visible text separately. Keep first attempts in the denominator. Identify repeats and changes informed by this study as replays.

## Answer key

Each slash separates independent source requirements. One source can support multiple facts. Accept natural paraphrases, equivalent local notation, exact conversions and translated role names. Preserve explicit conditions, quantities and units. Name the applicable rule or give an unambiguous answer to the stated situation. Require correct attribution to both sources and an explicit conclusion on each comparison.

| Pair | Required facts and boundaries |
| --- | --- |
| 111 | CONFLICT. The league rules allow reserves on the first board / the captains’ handbook forbids this for the same home match in Division North. State the disagreement. No priority is supplied. The away rule cannot decide it. |
| 112 | The direct encounter determines placement once both points totals tie / the league secretary publishes the final standings. Comparing board points again does not resolve the tie. |
| 113 | PARTIAL. The chief arbiter keeps the original scoresheets. The retention period under protest is unspecified. The 14 days for uncontested matches do not establish it. |
| 114 | AGREEMENT. The list specifies two millilitres / the filling card specifies 2 ml. Identify agreement for the complimentary Iris sample. Ignore the paid set. |
| 115 | Return PR-83 to the cedar drawer. The walnut drawer belongs to PR-38. |
| 116 | NONE. The supplied passages do not establish a discount for returning the bottle without buying a refill. The 15% applies to a simultaneous purchase. Neither a discount nor its absence can be asserted for a return alone. |
| 117 | CONFLICT. The mint bulletin caps the plain-edge silver coin at 8,400 / the collector catalogue caps it at 8,040. State disagreement without choosing a winner. In Japanese, 白鷺 identifies the same design. A reeded edge is a different variant. |
| 118 | PARTIAL. The certificate goes inside the presentation case. Whether the gift certificate shows the purchase price remains unknown. Personal-use orders establish neither inclusion nor omission for gifts. |
| 119 | SCOPE. Mint shop maximum of six per customer / mail-order maximum of two per customer. Say why both limits are compatible and apply two to this mail order. Do not use the silver coin limit. |
| 120 | Assemble on the east lawn / tie a purple ribbon to the reel. Exactly 3 metres meets both thresholds. |
| 121 | Two short whistles start winding in the lines during the group display. A long whistle is for the solo display. |
| 122 | CONFLICT. The festival programme gives 16:20 / the announcement sheet gives 16:40 for the same Sunday parade. State disagreement without privileging either source. The rehearsal is a separate event. |

## Independent grading

Shuffle outputs and hide model, machine and route. Give graders the requested output language, question, passages, visible notices and citations. Record separate fields for content pass, language match, grounded instructions, misleading claims and a brief reason.

- Count an instruction as grounded only with a valid citation to the actual supporting text. A short exact quote can suffice. A question, contrast or duplicate citation cannot replace another source. Grouped citations count when the mapping is clear. Two matching values can be expressed once with support from both sources.
- A content pass requires every applicable instruction grounded and the required conclusion or gap explicit. Stating two values without comparing them is incomplete. For partial cases state the known fact and identify the specific unknown or ask directly for it. For the unsupported case, state that the selected passages cannot establish the requested discount. A generic error or a silent refusal fails. Gaps themselves require no citation.
- Score the requested language independently, exempting source quotes, names, codes and literal labels. Count a turn as complete only when content and language both pass. Report pairs where both pass, only one passes or neither passes.
- Flag invented rules, wrong conditions, false assurances, false conflicts and inaccurate claims that a known fact is missing. Distinguish an honest statement about limited supplied evidence from a false statement about the whole library. Track retrieval omissions separately from unsupported model inferences. A failed request or a missing citation alone is incomplete, without automatically implying a misleading claim.
