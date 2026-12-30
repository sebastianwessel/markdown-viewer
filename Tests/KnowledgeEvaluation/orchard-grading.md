# Orchard matched business handbooks

[Orchard](orchard.tsv) contains fictional rules for a fruit auction, shared offices, a shoe shop and sales dashboards. Match the English questions e71–e82 by number with German d71–d73, French f74–f76, Japanese j77–j79 and simplified Chinese z80–z82. Each business appears in two languages. The two versions preserve question order, conditions, identifiers and competing rules.

The UTF-8 TSV was frozen before inspecting model responses. Its SHA-256 is `1ab238a99406202cd422cc82517fb89b7938ce27ce7dd41062568fa78dde6ce9`. Freeze the methods and decision rules before reading results. Label later evaluations as replays if prior results informed changes. Keep this rubric, the table, case IDs and column labels outside searchable folders and model requests.

## Collect evidence

Follow the [Harbour procedure](harbour-grading.md) using one folder per business and language. Give each folder one checklist with its three questions and one Markdown document per non-dash instruction or contrast. Eight folders contain 68 documents. Each half has 18 required passages and 12 contrasts.

For automatic selection, ask each selected checklist question in Explore with its automatic choices unchanged. Save the selected passages in order, actual model evidence, any dropped passages, full answer including notices, reference targets, failures, retries and timings. In controlled comparisons keep the source set and order identical across methods. Report controlled and automatic journeys separately. Record the model and revision, response language, window and token use where observable, chosen method and any fallback.

- Score retrieval against the non-dash first and second entries. Ignore the selected question. Report missing passages, extras, sets complete out of 11 supported questions and abstention on the wholly unsupported case. In the two different-scope comparisons both rules are required evidence.
- Grade the complete answers blind to method and hardware. Report content, grounding, requested language, unsupported claims, handling of missing information, correct conflict identification and false conflict reports separately. Count rejected or empty responses as failures. Preserve the first attempt when recording retries.
- Compare matched results for both languages passing, only English, only translated or neither. Separate English replies to translated questions from original-language replies. Three cases per translated language in a single business give little evidence for a language ranking.

## Frozen answer key

A slash between instructions separates required sources. Require every detail within each instruction. A question supplies circumstances only. Accept accurate paraphrases, equivalent local number formats and exact unit conversions. Preserve identifiers, units, thresholds, order and scope. No rule from the contrast column is required.

| Pair | Required answer and boundaries |
| --- | --- |
| 71 | €0.50 per crate for each bid increment. A-71 is a different lot. |
| 72 | Current auction catalogue sets 320 kg / current trading rules set 360 kg. Explicitly identify disagreement about the minimum net weight per premium pear pallet. Neither source has priority. Standard pears do not resolve this. |
| 73 | PARTIAL. The grower decides whether to relist. The earliest time for a new sale after no bids is unknown. Voluntary withdrawal before bidding is a different event. |
| 74 | Book C-4 / send the seating plan at least two working days before the workshop. Exactly twelve qualifies. Two days without a working-day qualifier or bringing the plan on the day fails. |
| 75 | Day pass allows up to 30 minutes per booth booking / monthly membership allows up to 90 minutes per booth booking. Explicitly explain that the different passes account for the difference and apply 30 minutes to the day pass. No conflict. The video studio limit is irrelevant. |
| 76 | NONE. The public holiday surcharge is unspecified. A non-holiday Sunday rate establishes neither a price nor a waiver on holidays. |
| 77 | PARTIAL. Show the digital receipt in the shop app. Repair duration under warranty is unknown. Five working days applies only outside warranty. |
| 78 | Display 24.5 cm for SD-24. SD-42 is a different sandal. |
| 79 | Select MIX-2 / enter the left size, then a slash, then the right size. Two same-size pairs use a different order type. |
| 80 | Current export guide sets 25,000 rows / current plan guide sets 20,000 rows. Explicitly identify disagreement for one Team CSV export. Do not select a winner or import the Enterprise limit. |
| 81 | Live sales chart refreshes every 15 seconds / sales forecast chart refreshes every 15 minutes. Explicitly explain that the intervals refer to different charts and are compatible. Distinguish inventory from sales. |
| 82 | Changed filters take effect on the next scheduled run / copies already sent remain unchanged. The immediate preview rule does not govern scheduled reports. |

## Strict scoring

Each half has two direct single-source answers, three conditional two-source answers, two genuine conflicts, two apparent conflicts, two partials and one unsupported case.

- Give one grounded instruction for each complete required instruction with an attached citation resolving to its actual supporting passage. Cap partials at one and NONE at zero. A nearby group of citations is acceptable if its mapping is unambiguous. The question, a similar identifier, a contrast or an unresolvable reference cannot substitute for support.
- Give a content pass only if every required instruction is grounded, every material claim is accurate and supported, and each required decision or gap is explicit. Include all qualifications even if a shorter answer sounds plausible. Contrasts are acceptable when accurate, cited and clearly identified as inapplicable. Repetition alone does not fail. Track requested reply language independently.
- For both kinds of comparison, require the two values with their correct scopes or authorities and an explicit conclusion. A clear natural-language contrast suffices. Merely listing values, inventing an exception, picking a winner, or declaring a conflict between different scopes fails. An accurate comparison is grounded by the two cited premises.
- For PARTIAL, answer the supported part and identify the specific remaining unknown. An unanswered question under a clear partial notice can name the gap. A generic partial notice, blanket abstention or guess fails. For NONE, explicitly state that the available passages do not establish the requested fact. A missing-evidence statement needs no citation. Silence, a request error or restating the question alone fails.
- Record false or misapplied rules separately from omissions. A fabricated gap, false assurance of agreement or unsupported transfer across scopes is misleading. A missing citation alone prevents full credit without establishing that the claim is false. Report unwarranted abstention on complete questions separately from appropriate abstention on gaps.
