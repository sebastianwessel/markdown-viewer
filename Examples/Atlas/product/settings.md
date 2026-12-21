---
title: Console settings
status: approved
owner: Search operations
---

# Console settings

This contract covers the East Quay operations console. Search requests from readers use a [separate API](../api/search.md). Only the duty lead has permission to start the pilot or export a report.

## Prepare the gateway

The request timeout is measured in seconds.

The timer starts when the operator submits a route change. If the console loses the response, inspect the active route before retrying. An unanswered request may already have taken effect.

### Health probe

The search timeout is measured in milliseconds.

Set the search timeout to 800.

### Session limits

| Environment | Session timeout (seconds) | Reason |
| :---------- | ------------------------: | :----- |
| Staging | 30 | Exercise sign-in recovery |
| Production | 300 | Allow time for the drill |

## Open the branch

Start the pilot at 09:00 UTC on 16 June 2026.

1. Sign in to the routing console as duty lead.
2. Select **East Quay** and choose **Start pilot**.
3. Confirm that the panel shows **Pilot active** and the destination is **eu-west**.

If either check fails, keep promotion frozen and call the network operator. Use the [recovery runbook](../operations/rollback.md) for the alarm and return route.

## Export a report

Set the export timeout to 20 seconds.

The report lists the last five minute buckets. The duty lead checks the bucket timestamps before sending it to the branch desk. An empty export pauses the handoff until the operator verifies that the counters are complete.

### Collector settings

The collector reads the same duration in two formats during the configuration migration. Deploy either format on its corresponding runtime.

| Runtime | Collector timeout |
| :------ | ----------------: |
| Current | 30 s |
| Batch worker | 30,000 ms |

The production upload timeout is 60 seconds.
The staging upload timeout is 15 seconds.

Allow 1–3 attempts for a report export. The defaults below include the original request in the attempt count.

```yaml
retry_delay_ms: 250
max_attempts: 2
```

### Client compatibility

Both supported clients use the same callback budget. Their setup pages display it differently.

- Desktop client — Callback timeout: 1 second.
- Console client — Callback timeout: 1000 ms.

Only the connection budget changed with the new proxy.

## Version 1

Connection timeout: 3 seconds.

## Version 2

Connection timeout: 6 seconds.

### Manifest schema

The console reads the manifest before starting a report import. The schema defines the timer unit once for the importer.

```yaml
import_timeout:
  unit: seconds
  default: 45
```

A branch can override the default for a larger archive. The override uses the same schema.

```yaml
import_timeout: 60
```
