---
title: Find a book
owner: Branch experience
status: accepted
---

# Find a book

A visitor at East Quay remembers the word “café” from a book cover. The title might include an accent or a hyphen. The desk needs a short, stable result list that works with the keyboard while the visitor waits.

## What success looks like

- Typing `cafe` or `café` returns the same ordered set. The list preserves the spelling on each cover.
- The first page contains at most ten **titles**. A title held at three branches still occupies one row.
- Moving to the next page never repeats a title from the previous page. If the list changes underneath the reader, offer to start again.
- The first page should appear within 400 ms for 95% of eligible searches in each branch.[^clock]

A slow success still counts toward the latency objective. A search that expires counts toward the [failure alarm](../operations/rollback.md). Mixing these measures hid the problem during the [first rehearsal](../incidents/2026-05-19.md).

## Acceptance sample

Generation `g184` contains these matches for `café`. The desk copy is the reference order. Compare IDs even when titles appear identical.

| Rank | ID | Display title | Branches |
| ---: | :--- | :------------ | :------- |
| 1 | `B014` | Café at Dawn | East Quay · North Pier |
| 2 | `B021` | Cafe Atlas | East Quay |
| 3 | `B108` | Café Bleu | North Pier |
| 4 | `B019` | Café by the Bay | East Quay |
| 5 | `B035` | Café Lights | Hill Street |
| 6 | `B041` | Café Lights | East Quay |
| 7 | `B073` | Café Luna | North Pier |
| 8 | `B227` | Café Noir | East Quay |
| 9 | `B062` | Café Society | Hill Street |
| 10 | `B280` | Café West | East Quay |

The two editions of **Café Lights** have separate IDs. Their order breaks ties by ID. Hiding one as a duplicate would make a valid edition impossible to reserve.

## Keyboard and announcements

1. Place focus in the search field. Enter `cafe` and press <kbd>Return</kbd>.
2. Announce the result count once. Preserve focus in the field until the visitor moves it.
3. Press <kbd>↓</kbd> to inspect the first row. Read the title, then the branches.
4. Open the title and return. Restore the selected ID if it is still present.

> [!TIP]
> Use `zz-missing` as a control. The desk should hear “No matches” once and retain the query for editing.

## When search cannot answer

A timeout means **Search unavailable**. Show the cached title list with its timestamp only if a copy exists. With no cached list, offer Retry. Never describe a timeout as an empty result. The [wire examples](../api/search.md) separate these states.

## Outside this release

The regional pilot changes lookup and ordering only. Fuzzy matching for misspellings is still a proposal. Search cannot move a hold between accounts or guarantee that a book is on the shelf.

[^clock]: Start at submission and stop when the first row or empty state appears. Exclude time spent typing. Measure each branch over the whole pilot day.
