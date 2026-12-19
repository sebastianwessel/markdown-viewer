# Atlas rollout

Move the search service from **us-east** to **eu-west** on Tuesday. Keep the existing endpoint available until the new region passes its health checks.

## Release settings

```bash
export ATLAS_REGION=eu-west
export ATLAS_TIMEOUT=30
```

## Verification

- [x] Copy the search index
- [ ] Run a search from the new region
- [ ] Compare the first ten results

## Rollback

If the error rate exceeds **2% for five minutes**, route traffic back to **us-east**. Keep the new index for diagnosis.
