---
title: Return to the east
release: "2.4"
owner: Duty lead
---

# Return to the east

Use this runbook during any stage of the [regional rollout](rollout.md). One person changes the route, a second reads the counters aloud, and the duty lead records the decision. The branch desk can continue using its cached title list while routing converges.

## Decide whether to turn back

The alarm fires after **five consecutive complete minutes above 2%** in eu-west. Count failed user searches once, after all internal retries. Exclude health checks and rejected inputs. A failure is an eligible search that times out or returns a 5xx code.

For minute $i$, let $n_i$ be eligible searches and $e_i$ the failures. The alarm for the latest five minutes ending at $t$ is

$$
\min_{i=t-4}^{t} \frac{e_i}{n_i} > 0.02
$$

Evaluate this expression only for five adjacent, complete buckets with $n_i > 0$. A minute at exactly 2% breaks the streak. A missing or empty minute also breaks it and pauses promotion. Never treat missing telemetry as a clean minute.

| Minute (UTC) | Failed | Eligible | Rate | Current streak |
| :----------- | -----: | -------: | ---: | -------------: |
| 09:00 | 18 | 600 | 3.0% | 1 |
| 09:01 | 12 | 600 | 2.0% | 0 |
| 09:02 | 15 | 600 | 2.5% | 1 |
| 09:03 | 16 | 500 | 3.2% | 2 |
| 09:04 | 18 | 600 | 3.0% | 3 |
| 09:05 | 21 | 700 | 3.0% | 4 |
| 09:06 | 16 | 500 | 3.2% | 5 |

In this drill, send the route change at **09:07 UTC**, after the 09:06 bucket closes. One five-minute average would have sounded the alarm too early. Use these numbers for the exercise only.

## Restore service

1. Freeze promotion in the routing console. Read the current generation IDs to the observer.
2. Select **us-east** and check that the preview says **100% east**. Ask the observer to repeat the destination before applying.
3. Switch traffic. Confirm the west request count drains to zero after the route has propagated.
4. Run `café` and `zz-missing` against the normal entry point. Confirm that the response names the eastern generation and the order matches the [acceptance sample](../product/search.md).
5. Pin the west index for diagnosis. Record both generations and counter buckets in the incident record.

> [!CAUTION]
> Deleting the western index destroys the sort keys needed to reproduce a ranking error. Only the incident lead may release the pin.

## If the route fails

Keep promotion frozen. Ask the network operator to restore the previous routing revision. If both regions are unhealthy, show the cached list with a visible timestamp. Book reservations remain in the circulation service. Do not replay a reservation as part of search recovery.

## Close the incident

- [ ] Verify two complete, healthy minutes on the restored route
- [ ] Record the incident number and the first stable minute
- [ ] Hand the pinned generation to the index team

Restoring service ends the incident response. A fresh rollout requires a new duty lead decision. The [state diagram](../diagrams/recovery.mmd) shows the separate restart path.

## Appendix · Audit the counter export

When the route console and a desk report disagree, check which minute each one describes. The console groups by the time the gateway **finished** a request. The desk records when a visitor reported a problem, often several minutes later. Convert both to UTC before comparing.

### Read the stream contract

The observer receives one final outcome per accepted search. The gateway also emits a closed-minute record after all its partitions have caught up. During recovery the observer needs both feeds.

```yaml
stream: atlas.search.final
schema: 3
partition: gateway
clock: finished_at
resolution: minute
dimensions:
  - region
  - branch
outcomes:
  success: [200]
  failure: [503, 504, timeout]
  excluded: [400, 409, probe]
privacy:
  retain_query: false
  retain_reader_id: false
```

An outcome can arrive late when the gateway restarts. An absent partition leaves a minute open even when the visible rows look healthy. If a collector replays a batch, deduplicate it by gateway and sequence number before counting. A timeout followed by an automatic retry that succeeds has one final success. A visitor submitting the same words twice produces two searches.

### Reconcile the last five minutes

The query below uses a deduplicated audit table and a separate minute calendar. Run the exercise with the clock stopped at a minute boundary. The calendar preserves a visible gap when no counters arrive. Use the reporting database’s UTC session.

```sql
SELECT m.minute_utc,
       m.is_complete,
       COUNT(s.sequence_no) AS eligible,
       COUNT(*) FILTER (WHERE s.outcome = 'failure') AS failed
FROM minute_calendar AS m
LEFT JOIN search_outcomes AS s
  ON s.minute_utc = m.minute_utc
 AND s.region = m.region
 AND s.outcome IN ('success', 'failure')
WHERE m.region = 'eu-west'
  AND m.minute_utc >= TIMESTAMP '2026-06-16 09:02:00'
  AND m.minute_utc <  TIMESTAMP '2026-06-16 09:07:00'
GROUP BY m.minute_utc, m.is_complete
ORDER BY m.minute_utc;
```

For the drill, the first row should have 600 eligible searches and 15 failures. The last row should have 500 and 16. If the query yields fewer than five rows, inspect the calendar before trusting the dashboard. A ratio computed from the sum of all five rows loses the streak information.

### Two checks for the next rehearsal

1. **Remove one partition at 09:04.** The observer should call a hold. Restoring the partition at 09:05 starts a fresh sequence. Both earlier breaches fall out of the streak.
2. **Replay a successful retry.** Include a timed-out first attempt in the internal trace. The final-outcome export should still contain one success. If the dashboard counts both attempts, keep promotion frozen and raise a telemetry incident.

Attach the calendar and the aggregate outcomes to the handoff. A screenshot of an individual request can contain a title, an account label or both. The incident record only needs the bucket values and generation IDs.
