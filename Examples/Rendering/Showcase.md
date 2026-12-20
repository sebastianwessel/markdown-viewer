# Production handoff

🌐 Review the rollout plan.

## Release path

```mermaid
flowchart LR
  accTitle: Verify the canary
  accDescr: Publish only on success. A failed check restores the last release.
  Verify{Healthy?} -->|Yes| Publish[Promote]
  Verify -->|No| Restore[Roll back]
```

## Visual checks

![Transparent badge](SVG/transparent.svg)

![Badge on a fixed canvas](SVG/fixed-background.svg)

![External resource blocked](SVG/external.svg)

## Recovery

```mermaid
unknownDiagram
  Keep the database snapshot
```

After the incident, record $r = \frac{e}{n}$ in the report.

- [x] Record the previous revision
- [ ] Restore traffic
  - [ ] Recheck latency
