---
title: How a catalog becomes searchable
status: working draft
owner: Index team
---

# How a catalog becomes searchable

Every branch writes to a single circulation service. Search reads a versioned copy of the public catalog. A lookup can be a minute behind the desk, so a reservation always checks the live copy record again.

## Two paths through the system

```mermaid
flowchart TD
    accTitle: Catalog publication and regional search
    accDescr: The publisher sends a verified generation to both regions. The router selects one index per search. A failed verification keeps the existing generation live.
    Desk[Catalog desk] --> Log[Change log]
    Log --> Build[Build generation]
    Build --> Check{Checksum valid?}
    Check -->|No| Pin[Pin rejected copy]
    Pin --> Alert[Alert index team]
    Check -->|Yes| Publish[Activate both copies]
    User[Branch search] --> Router{Pilot branch?}
    Publish --> Router
    Router -->|Yes| West[West index]
    Router -->|No| East[East index]
    West --> Rank[Rank by title and ID]
    East --> Rank
    Rank --> Page[Return one page]
```

Read the graph from **Catalog desk** to see a publication and from **Branch search** to trace a query. The router can use a generation only after publication. The router changes where a request reads. It cannot change which catalog generation passed validation.

## Build a generation

The publisher takes an ordered prefix of the change log. It stores the last sequence number, includes the normalization table version in the manifest and hashes the serialized sort keys. A checksum covers the data used for ordering as well as the titles. This protects against the [equal-count incident](../incidents/2026-06-02.md).

The generation ID travels with the manifest. Each region downloads blocks into a temporary directory, verifies the full copy and switches the active pointer in one operation. An interrupted attempt resumes from the last verified block. A second failed attempt leaves the old pointer in place and alerts the index team.

### Worker configuration for 2.4

Use the following environment for the western copy worker. Each attempt gets its own timer.

```bash
export ATLAS_TIMEOUT=30
export ATLAS_REGION=eu-west
export ATLAS_MAX_ATTEMPTS=2
```

The coordinator backs off for one second between attempts. Budget transfer time separately from verification. Review this example alongside the [approved rollout](../operations/rollout.md).

## Serve a page

A cursor carries the generation ID and last sort key. If the branch changes regions, the next page can continue only when the generation and collation version match. Otherwise the server asks the client to restart. Merging results from two generations would risk skipping a book at the page boundary.

The search API caps the entire lookup at **800 ms**. A copy can still be running when a search finishes. See the [API contract](../api/search.md) for what the client should display on expiry.

## Failure boundaries

| Failure | Visible effect | Recovery |
| :------ | :------------- | :------- |
| Bad checksum | Old results stay available | Keep the failed copy and alert the index team |
| Expired cursor | Page cannot advance | Restart with the original query |
| Slow western requests | Desk offers its cached list | Follow the [alarm decision](../decisions/002-alarm.md) |
| Unavailable circulation | Search still works | Tell the reader to reserve later |

## Data retained

Keep generation IDs, request counts and timing buckets. Do not retain free-text queries, patron IDs or borrowing history in the search index. The [regional decision](../decisions/001-regions.md) records why a nearby writable catalog was rejected.
