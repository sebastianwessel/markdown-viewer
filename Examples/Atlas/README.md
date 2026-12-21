---
title: Atlas
team: Harbor Libraries
release: "2.4"
status: Pilot review
---

# Atlas

**Harbor Libraries · Search 2.4**

A fictional project for reading, editing and reviewing a release. Every document and illustration lives in this folder.

![One search box routes East Quay searches to the west and all other searches to the east. Both indexes use the same catalog.](assets/pilot.svg)

East Quay readers sometimes wait long enough to submit the same search twice. We are moving the catalog closer to the branch while keeping reservations in one place. A faster search is useful only if it still finds the right book.

## Tuesday’s pilot

| Decision | Current position | Evidence |
| :------- | :--------------- | :------- |
| Can we start? | Waiting on a branch check | [Rollout checklist](operations/rollout.md) |
| What if searches fail? | Return to the eastern index | [Recovery drill](operations/rollback.md) |
| Can we publish? | Draft under review | [Desk notice](releases/2.4.md) |

> [!NOTE]
> The duty lead approved the procedure. The branch still has to verify results before a traffic change.

## Read by role

- **Branch coordinators** — Walk through the [reader experience](product/search.md), then review the [release tasks](tasks.md).
- **Engineers** — Follow a [request through the system](architecture/indexing.md), inspect the [API contract](api/search.md) and open the [recovery diagram](diagrams/recovery.mmd).
- **Duty leads** — Compare the [load incident](incidents/2026-05-19.md) with the [dress rehearsal](incidents/2026-06-02.md). The [regional decision](decisions/001-regions.md) and [alarm decision](decisions/002-alarm.md) explain what changed.

## Rehearse a shift change

Give the draft [East Quay pilot instructions](product/clarity.md) to a colleague who has never used the operations console. Ask them to identify where they would need to stop and call the duty lead. Then compare the draft with the [approved console settings](product/settings.md).

## Review this release

Two working documents still carry values from the previous release. Treat the approved runbook as the authority for operations and the API contract as the authority for clients. Keep the historical reports intact.

1. Check the index worker example against the approved settings. Does the public search deadline also need to change?
2. Read the branch notice as the person taking a call. Can they tell when to escalate?
3. Leave a review comment on each discrepancy. Make the smallest edits that resolve them, then review the two changes together.
4. Decide which checklist items still need a human witness. A correct document cannot prove that a live search worked.

<details>
<summary>Try a second pass in German</summary>

Wann muss der Bereitschaftsdienst zurückschalten? Was passiert bei genau zwei Prozent? Welche Frage zur Spätschicht ist noch offen?

</details>
