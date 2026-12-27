# Transfer replay

The frozen [TSV](transfer.tsv) contains 12 fictional situations, each in English and one other language. Match IDs by their full numeric suffix, including all three digits for 100–102. Weather stations pair e91–e93 with d91–d93, escape rooms e94–e96 with f94–f96, karaoke rooms e97–e99 with j97–j99, and waste collection e100–e102 with z100–z102. TSV SHA-256 is `a62a5ae868f338a61f168c9c30d8128906b4fe720877a15d2972fb2c53aa64e5`.

## Protocol

Freeze the methods and decision rules before reading replies. Record any later adjustments and label reruns informed by these answers as replays. Only the questions and source passages belong in searchable folders. Keep this key, column names, IDs and the TSV outside model requests. Use one checklist of three questions per folder and one document for each non-dash passage, preserving order across languages. Eight folders contain 68 documents.

For each half, score retrieval against 18 non-dash first and second entries across 11 questions, excluding the question itself. Report missing evidence, extras, complete sets, and abstention on the remaining question. Save selected and sent passages in order. Separate unchanged automatic selection from controlled comparisons using the same evidence in the same order. Keep the requested reply language fixed within each comparison. Record model, revision, budget, timings, fallback, retries and errors.

## Required answers

Each slash separates independently required sources. Require all details in each instruction. Allow natural paraphrases, exact conversions and local number formatting. The question supplies circumstances, never evidence. Preserve codes, timing, threshold boundaries and units. For every comparison require an explicit conclusion and correct attribution to both sources.

| Pair | Required answer and boundaries |
| --- | --- |
| 91 | Winter timetable says every 90 minutes / transmission schedule says every hour and thirty minutes. These intervals agree for WX-04 winter snow depth. Equivalent units are acceptable for both. Ignore summer rainfall. |
| 92 | R9 for the unreadable rain gauge at WX-40. R6 is for WX-04. |
| 93 | PARTIAL. The weather duty officer opens the ticket. Its closing deadline for an online station with a silent wind sensor is unknown. The full outage deadline cannot be imported. |
| 94 | Host manual allows 45 minutes / game sheet allows 50 minutes. Explicit disagreement for the same standard Clock Tower game. Do not select a winner or use the extended game. |
| 95 | Add three minutes to the finishing time / host enters the penalty in the orange column of the score sheet. Exactly two hints meet both conditions. |
| 96 | PARTIAL. The team is entitled to a free replay. Validity of this offer remains unspecified. The 60-day voucher concerns the second half. |
| 97 | NONE. Extra microphone allowance for K-16 is unknown. A K-61 allowance implies neither a quantity nor a prohibition for K-16. |
| 98 | Monday through Friday costs ¥400 per room per 30 minutes / Saturday and Sunday cost ¥600 per room per 30 minutes. Different days explain the difference. State compatibility and apply ¥600 to Saturday. The rehearsal studio is a different facility. |
| 99 | Room directory gives capacity eight / booking page allows eight at once. Explicitly identify agreement for K-16. K-61 is a different room. |
| 100 | Beside the main entrance / no earlier than 8 pm on the evening before collection. Courtyard buildings follow a different rule. |
| 101 | Recycling leaflet allows up to 12 litres / collection notice allows up to 16 litres. Explicit disagreement over a clear bag of shredded paper. Do not pick a winner or substitute unshredded paper. |
| 102 | Yellow bin for detached metal lids. The green bin takes the glass jars themselves. |

Each language half has two agreements, two conflicts, one comparison across different conditions, two conditional dual answers, two direct single answers, two partials and one unsupported question.

## Blind grading

Hide method and hardware. Keep all displayed notices and citation targets. Assess each response independently.

- Count one grounded instruction for each complete required instruction with a citation to its actual supporting passage. Cap partials at one and NONE at zero. A nearby citation group is valid when attribution is unambiguous. Repetition of the same passage cannot establish both sides. A contrast, the question or an invalid source cannot substitute for support.
- Pass only complete grounded answers with all required conclusions, conditions and gaps explicit and no material unsupported assertion. A comparison needs two cited premises even when their values match. A shared equivalent value supported by both citations can establish agreement when the conclusion is explicit. Merely listing values fails. Distinguish different conditions from disagreement over one scope. Extra contrasts must be accurate, cited and clearly distinguished.
- For PARTIAL, give the supported answer and identify the particular unresolved decision. A labelled unanswered question can establish that gap. Blanket abstention or a generic partial notice fails. For NONE, explicitly state the requested information is unavailable in the supplied passages. Missing evidence needs no citation. Silence or a failed request never passes.
- Track requested language independently from content. Count a false rule, invented gap, false conflict, unwarranted assurance of agreement or transfer across conditions as misleading. Record omissions and missing citations separately. Report first attempts even when retries succeed. Compare both paired versions passing, English only, translation only and neither. Each translated language covers only three questions in one domain.
