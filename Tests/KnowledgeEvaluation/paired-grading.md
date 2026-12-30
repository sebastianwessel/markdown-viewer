# Matched multilingual handbooks

[Paired](paired.tsv) contains 12 fictional situations, each written once in English and once in German, French, Japanese or simplified Chinese. Match by the numeric part of the ID. Keep the two versions in different folders. Each folder has a three-question checklist and one Markdown document per instruction or contrast. The corresponding versions have the same ordering and document structure. All eight folders together contain 68 documents.

The [Horizons study](horizons-grading.md) used different tasks in different languages. These pairs hold the underlying question, answer and competing policy constant. Each language other than English still has only three tasks in one domain. A difference between two such languages could just be a difference between the jobs.

The UTF-8 TSV was frozen before the first run with SHA-256 `f081ff76cbd409f97ebb4aa61d37c117bb505ac9eab74002cfcd89cd4ca3bac2`. Keep the table, case IDs, column labels and this rubric out of the searchable folders and model requests. If a team inspects outputs and revises the implementation, label subsequent evaluations on this set as replays.

## Measure the full journey

Select the checklist question and ask it in Explore. Use the app's automatic choices unchanged. Record the selected passages in order, the final passages available to the model, the visible answer, exact citation targets and any errors. Keep the answer language fixed at English for the primary comparison. If testing target language effects, replay the translated questions in their own language on the same passages and report that separately. Original quotes need no translation.

For each Mac and language group report the following separately.

- Search. Match visible text against the non-dash entries in the first two evidence columns. Ignore the selected question. There are 18 required passages in each half. Count missing passages and extra choices, including the contrast column. Count complete sets for the 11 questions with some support. For the remaining question record whether search abstained.
- Capacity. Record actual model, window size, prompt, instruction and schema token counts, response allowance, evidence dropped and overflow or output-limit failures where observable. A missing automatic check before generation is a retrieval miss. A wrong answer given complete evidence is a separate failure. Character count alone does not measure token pressure.
- Answers. Hide hardware and method, keep the full answer including any partial notice and score all 12 per half. Give a case credit only when every required fact is grounded in the right passage, gaps and conflicts are explicit, and no material claim misleads. Track meaning, instructions supported, requested language, extra unsupported claims, abstention and request failure separately. Count an error even when the test runner recovers. Record paired outcomes where both, only English, only translated or neither passed.
- Timing. Separate search, model work and elapsed time to recorded answer. Include run order and cache conditions. These examples supply no release threshold.

## Answer key

Each numbered row applies to both versions. A slash separates required sources. All details within an instruction must be correct for that source to earn credit. The question can supply circumstances, never evidence. Equivalents in natural language are fine. Mentioning a contrast is acceptable if grounded and clearly marked as inapplicable.

| Pair | What the answer needs to establish |
| --- | --- |
| 31 | Locked cabinet beside the mailroom / only the reception supervisor can release the parcel. The open shelf and general reception staff apply to named parcels. |
| 32 | PARTIAL. The office sending the collection notice starts the clock. Who can extend it remains unknown. Authority to shorten during a move does not answer this. |
| 33 | Square dispatch stamp on the courier receipt. The round stamp is for incoming deliveries. |
| 34 | Fresh colour proof required despite reprinting / art director approves the new cover before printing. Permission to reuse applies only to unchanged covers. |
| 35 | Layout guide sets 14 mm / printer specifies 18 mm. Identify incompatible stated minima for the same binding. Do not select one as authoritative or substitute the glued version. |
| 36 | NONE. The bicycle delivery price is unknown. A van fee establishes neither a price nor a waiver for bicycle delivery. |
| 37 | Sample code alone on each coffee bag / producer list in the head roaster’s desk drawer. Public tasting rules cannot be used. |
| 38 | Put the roasting date on the jar. The tasting date is for the folder. |
| 39 | PARTIAL. The tasting coordinator issues the new code. No time or condition for resuming scoring after duplicate codes is established. Replacing the spoon addresses another event. |
| 40 | Record accepted changes in the client’s terminology register / translators receive them when they next open the project. Proposed changes and reviewers have a different process. |
| 41 | Draft automatically moves to the private archive / send the invoice to accounts for review. Cancelling it would apply only before work started. |
| 42 | Records policy says 3 years after delivery / translation handbook says 2 years after delivery. Identify the disagreement over internal newsletters. Do not choose a winner or import the public retention period. |

The two conflicts, five other dual-source cases, two single-source answers, two partials and one unsupported question occur in each half. A generic partial notice without naming the missing decision is insufficient for a partial. A scoped, explicit absence of support for the entire question passes the unsupported case. Silence or a failed request does not.
