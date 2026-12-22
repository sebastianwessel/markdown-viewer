---
decision: ADR-002
status: accepted
date: 2026-05-22
---

# Act on sustained failures

## Trigger

For 2.4, route back after the western error rate exceeds **2% for five consecutive minutes**. Each minute must have a nonzero denominator and complete counters. The [recovery runbook](../operations/rollback.md) defines the population and the boundary conditions.

## Why this threshold

The [May rehearsal](../incidents/2026-05-19.md) never met the old threshold. Even so, a desk handling 100 requests per minute could see three failures every minute. Waiting for the end of a ten-minute call would leave many readers stranded.

We replayed the same counters using three rules.

| Rule | First action in replay | Reason to accept or reject |
| :--- | :--------------------- | :------------------------- |
| 2.3 rule | None | Misses the entire incident |
| Any minute above 2% | 08:43 | One short burst can cause an unnecessary route change |
| Five minutes above 2% | 08:47 | Responds while the queue is still growing |

## Consequences

The operator pauses promotion on missing buckets. A regional outage in telemetry must never look like recovery. A quiet branch might need a longer hold before the duty lead has enough information.

Keep ordering checks independent. A perfect failure rate says nothing about which edition appeared first. See the [branch checklist](../operations/rollout.md).

## Open question

Should a very low-volume branch have its own minimum sample size? No additional sample floor is approved for this pilot. Record the observed counts before proposing a change.
