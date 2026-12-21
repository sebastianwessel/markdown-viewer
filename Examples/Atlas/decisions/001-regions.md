---
decision: ADR-001
status: accepted
date: 2026-05-08
---

# Regional reads, one circulation service

## Context

The East Quay desk sees a long round trip to the eastern catalog. Readers frequently resubmit a search before the first result appears. Search can tolerate a short delay in catalog updates. Two simultaneous reservations for the same copy cannot both succeed.

## Decision

Publish an immutable catalog generation to each region. Route a branch to one index at a time. Keep all reservations in the existing circulation service and recheck availability there before confirming a hold.

The [regional worker](../architecture/indexing.md) verifies a generation before switching the active pointer. Each search carries the generation ID forward into its page cursor. A route change may require the reader to start a new page sequence.

## Alternatives considered

| Option | Benefit | Cost |
| :----- | :------ | :--- |
| Global writable replicas | Nearby reservation writes | Conflict resolution for the last copy |
| Single eastern index | One publication path | Long branch round trips |
| Regional read indexes | Fast lookup and reversible routing | Duplicate storage and cursor expiry |

## Consequences

The branch desk has to distinguish a title in the catalog from a copy available right now. During recovery the duty lead can [switch the search route](../operations/rollback.md) independently of outstanding reservations.

## Revisit when

Reconsider the design if two consecutive pilot days miss the branch latency objective after the western index is fully warm. The [product spec](../product/search.md) defines how to time a lookup.
