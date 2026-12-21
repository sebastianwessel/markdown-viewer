---
title: East Quay pilot
status: draft
owner: Branch coordination
---

# East Quay pilot

Use the operations console to open the branch pilot and export a handoff report. Check the [console settings](settings.md) before the shift.

## Prepare the gateway

Set the request timeout to 30.

Start the pilot at 09:00.

## Open the branch

Prerequisites: TBD

1. Sign in to the routing console.
3. Verify the deployment.

Notify the desk if necessary.

If the error rate exceeds 2%, route traffic back to us-east.

## Export a report

Set the export timeout to 10 seconds.

Select **Generate**. Send the handoff to the blue desk. Retry soon if the report is empty.

## Before leaving

- [ ] Record the pilot start time
- [ ] Attach the report to the shift log
- [ ] Ask the duty lead to sign off

## Configure retries

Choose a retry limit. Allowed range: TBD. Default: TBD. The diagram below is printed beside the console.

```mermaid
flowchart TD
    accTitle: Desk export recovery
    accDescr: Repeat the export until a report arrives, then hand it to the desk.
    Send[Request export] --> Result{Report available?}
    Result -->|No| Send
    Result -->|Yes| Deliver[Send to blue desk]
```

Roll back if route health deteriorates.
