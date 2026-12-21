---
title: East Quay pilot
status: draft
owner: Branch coordination
---

# East Quay pilot

Use the operations console to open the branch pilot and export a handoff report. Check the [console settings](settings.md) before the shift.

## Prepare the gateway

Set the request timeout to 30 seconds.

Start the pilot at 09:00 UTC on 16 June 2026.

## Open the branch

Only the duty lead can start the pilot.

1. Sign in to the routing console as duty lead.
2. Select **East Quay** and choose **Start pilot**.
3. Confirm that the panel shows **Pilot active** and the destination is **eu-west**.

If either check fails, keep promotion frozen and call the network operator. If the route change receives no response, check the active route before retrying.

If the error rate exceeds 2% for five consecutive complete minutes, route traffic back to us-east. Follow the [recovery runbook](../operations/rollback.md) and retain the new index for diagnosis.

## Export a report

Set the export timeout to 20 seconds.

Select **Generate**. Confirm that the report contains the last five minute buckets. Check their timestamps before sending the report to the branch desk. If the report is empty, pause the handoff and verify that the counters are complete.

## Before leaving

- [ ] Record the pilot start time
- [ ] Attach the report to the shift log
- [ ] Ask the duty lead to sign off

## Configure retries

Choose 1–3 attempts, including the first export. The default is two attempts with a delay of 250 ms. Use the same budget in the instructions next to the console.

```mermaid
flowchart TD
    accTitle: Desk export recovery
    accDescr: Repeat only within the configured budget. Pause if attempts run out. Verify the report before handing it to the branch desk.
    Send[Request export] --> Result{Report available?}
    Result -->|No| Budget{Attempts left?}
    Budget -->|Yes| Send
    Budget -->|No| Hold[Pause handoff]
    Result -->|Yes| Check[Verify the last five buckets]
    Check --> Deliver[Send to branch desk]
```
