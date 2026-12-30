# Harbour matched handbook study

[Harbour](harbour.tsv) follows the [paired handbook procedure](paired-grading.md) with new questions, evidence and competing instructions. The fictional handbooks cover guest berths, a jigsaw tournament, a laundrette and city maps. These local policies make no claims about real facilities or software. The English cases e51–e62 match German d51–d53, French f54–f56, Japanese j57–j59 and simplified Chinese z60–z62 by number.

The UTF-8 TSV was frozen before inspecting responses. Its SHA-256 is `a8a78ce49339c621b64b5c4288116f5b7ec63f1022154c458b0b698221121be1`. Record the implementation and adaptive selection rules before inspecting results. Label later runs on these cases as replays if earlier results informed changes. Keep this key, the TSV, headings of columns and case IDs out of searchable folders and model requests.

## Run and measure

Use a separate folder per handbook and language. Each has one three-question checklist and one Markdown document per non-dash passage, including contrasts. That yields eight folders and 68 documents. Preserve the wording and ordering across matched versions. Each half has 18 required passages, 12 contrasts and four checklists.

For the automatic journey, select each question and ask it in Explore without changing the app's selections. Record ordered selections, passages actually sent, displayed answer, citation targets, errors and retries. For isolated comparisons supply the same passages in the same order to each method and report these runs separately. Keep the requested reply language fixed within each comparison. Separate English replies to translated questions from replies in the original language.

- For retrieval, exclude the question itself and compare visible passages with the non-dash first and second entries. Count missed and extra passages, complete sets out of 11 supported cases per half and abstention on the remaining case.
- For adaptive reasoning, record the available context, selected method, model, input and response token budgets where observable, dropped evidence, fallback or retry, elapsed time and errors. Distinguish evidence lost before generation from errors given complete sources. Count a failed attempt even if recovery succeeds.
- For judgment, hide hardware and method. Record correct meaning, requested language, grounded instruction count, material errors, explicit gaps, conflicts and complete cited answers separately. Compare the paired outcomes for both versions, English only, translation only and neither. Three translated cases per domain cannot establish a language ranking.

## Frozen answer key

The slash separates independently required sources. Require every detail within each instruction. The question supplies circumstances but cannot establish a fact. Accept natural paraphrases and exact unit conversions. Preserve identifiers, units, timing and conditions. A contrast is acceptable when accurate, cited and clearly distinguished. For a conflict, explicitly contrast both current limits for the same scope without choosing a winner.

| Pair | Required answer and boundaries |
| --- | --- |
| 51 | Box G-07 at the foot of the lighthouse / enter the last four digits of the booking number. The counter and full number apply during office hours. |
| 52 | Display the pennant on the side facing the pier. The name board faces the water. |
| 53 | Current berth register sets 72 hours (three days) / summer regulations set two days (48 hours). Identify the disagreement over continuous stays at G-12 in July. G-21 is a different berth. |
| 54 | NONE. The spare-piece allowance for the final is unknown. A qualifying limit establishes neither a final limit nor a prohibition. |
| 55 | Stand the green card upright in the table slot / the clock stops only when the referee confirms the puzzle is complete. Signalling alone does not stop it. |
| 56 | PARTIAL. The faster qualifying time wins. The next tie-break if qualifying times also match is unknown. Drawing lots assigns tables. |
| 57 | Press R2 for the extra rinse on W-08. R3 applies to W-80. |
| 58 | Transaction number of the second payment / blue box beside the change machine. A failed start has a different procedure. |
| 59 | Reservation expires automatically / points return to the account at midnight. Immediate credit applies to cancellation before the start. |
| 60 | PARTIAL. Use EPSG:3857. The number of zoom levels for web tiles is unspecified. The offline settings do not supply it. |
| 61 | Current import guide sets 8 MiB / map portal guide sets 10 MiB. Identify the disagreement over a single GeoJSON upload. Preserve binary units. GeoTIFF is a different format. |
| 62 | Keep path_id unchanged / append the former name to old_names while preserving earlier entries. A split into two routes is a different event. |

Each half has five independent dual-source cases, two conflicts, two complete single-source cases, two partials and one unsupported case. Credit at most one grounded instruction for a partial and zero for NONE. Require the exact unresolved decision to be identified for a partial. A clearly labelled unanswered question can identify the gap. A generic partial notice cannot. For NONE, an explicit statement that the supplied passages do not answer the question suffices. No citation is needed for an absence of evidence.

A complete cited answer requires all substantive claims to be grounded in their attached sources, all gaps and conflicts explicit and no material error. Silence, an unanswered request or a fabricated policy fails. A correct answer with a bad source can receive meaning credit only. Report language compliance separately and include it when scoring success in the requested language.
