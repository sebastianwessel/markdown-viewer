---
title: Atlas rollout
release: "2.4"
owner: Search operations
status: approved
---

# Atlas rollout

Move library searches from **us-east** to **eu-west** on Tuesday, 16 June 2026. Start with one branch. Keep the old endpoint warm until the duty lead signs off.

> [!IMPORTANT]
> This is the approved operating procedure for 2.4. It takes precedence over release notes and examples.

## Copy the index

The index worker reads `ATLAS_TIMEOUT` in **seconds per copy attempt**. Changing it has no effect on a reader’s search deadline.

```bash
export ATLAS_TIMEOUT=30
export ATLAS_REGION=eu-west
```

Compare the index generation and checksum in both regions before routing any traffic. A matching document count alone missed a bad sort key in the [dress rehearsal](../incidents/2026-06-02.md).

## Verify a branch

- [x] Copy the search index
- [x] Verify generation `g184` and the checksum
- [ ] Run a search from the new region
  - [ ] Compare the first ten results for `café`
  - [ ] Check the empty result for `zz-missing`
- [ ] Record the duty lead’s decision

## Increase traffic

| Stage | Audience | Minimum hold | Who can advance |
| :---- | :------- | -----------: | :-------------- |
| Pilot | East Quay | 10 min | Branch lead |
| Ramp | 25% of searches | 20 min | Duty lead |
| Cutover | All branches | 60 min | Duty lead |

Start a fresh observation period at each stage. A hold is a minimum. An incomplete minute, a mismatch or a missing decision pauses promotion. Follow the [rollback procedure](rollback.md) if the alarm fires during a hold.

## Rollback

If the error rate exceeds **2% for five consecutive minutes**, route traffic back to **us-east**. Keep the new index for diagnosis.

## Handoff

Attach the last five minute buckets and both generation IDs. Do not copy search text into the handoff. Which branch will cover the evening shift if the ramp runs late?
