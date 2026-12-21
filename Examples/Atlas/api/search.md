---
title: Search API
version: v2
status: stable
---

# Search API

`GET /v2/search` returns a page of public catalog records. The branch gateway supplies the routing context. The caller cannot select a region. This document contains synthetic requests with no service address or credentials.

## Parameters

| Name | Required | Valid input | Default |
| :--- | :------: | :---------- | :------ |
| `q` | Yes | 1–80 Unicode characters after trimming | — |
| `limit` | No | Integer from 1 through 10 | `10` |
| `cursor` | No | Opaque token issued for the same query | First page |
| `format` | No | `book\|audio` | Both formats |

The gateway enforces **800 ms** for the whole search. The budget includes any internal retry. Client code must leave enough time to render the result. The [index worker](../architecture/indexing.md) uses an independent timer.

## A page with more results

```http
GET /v2/search?q=caf%C3%A9&limit=2 HTTP/1.1
Accept: application/json
```

```json
{
  "generation": "g184",
  "items": [
    { "id": "B014", "title": "Café at Dawn", "branches": ["East Quay", "North Pier"] },
    { "id": "B021", "title": "Cafe Atlas", "branches": ["East Quay"] }
  ],
  "next": "page-g184-02"
}
```

The `next` token is opaque. Pass it back unchanged. A missing `next` marks the last page. To reproduce this result, use the [desk sample](../product/search.md).

## Client behavior

```typescript
type Title = { id: string; title: string; branches: string[] }
type Page = { generation: string; items: Title[]; next?: string }
type Reply =
  | { status: 200; page: Page }
  | { status: 400 | 409 | 503 | 504 }

function describe(reply: Reply): string {
  switch (reply.status) {
    case 200:
      return reply.page.items.length === 0
        ? "No matches"
        : reply.page.items.map(item => item.title).join("\n")
    case 400:
      return "Check the search terms"
    case 409:
      return "The catalog changed. Start again?"
    default:
      return "Search unavailable"
  }
}
```

## When the route changes

```mermaid
sequenceDiagram
    accTitle: Cursor after regional failover
    accDescr: The gateway asks the active index for the next page. A different generation requires the reader to choose whether to restart.
    participant Desk
    participant Gateway
    participant Index
    Desk->>Gateway: Search with cursor
    Gateway->>Index: Check generation
    alt Same generation
        Index-->>Gateway: Next page
        Gateway-->>Desk: 200 and titles
    else Different generation
        Index-->>Gateway: Cursor expired
        Gateway-->>Desk: 409
        Note over Desk: Ask before restarting
    end
```

A restart begins at page one. The desk retains the typed query so the reader can refine it first.

## Failures and retries

| Response | Meaning | Next action |
| :------- | :------ | :---------- |
| `200` + empty array | Valid search, no match | Keep the query editable |
| `400` | Invalid input | Ask for a correction |
| `409` | Cursor generation expired | Discard the cursor and ask to restart |
| `503` | No usable replica | Offer the dated cache or Retry |
| `504` | Search deadline exceeded | Offer the dated cache or Retry |

Do not silently resend a failed search. A new search after an explicit Retry counts as another user submission. The [recovery drill](../operations/rollback.md) explains how failures enter the minute buckets.

<details>
<summary>Empty-result fixture</summary>

```json
{ "generation": "g184", "items": [] }
```

This is the expected successful response for `zz-missing`. It must not trigger the cached list.

</details>
