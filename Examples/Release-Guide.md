---
team: Trail tools
status: Ready for review
---

# Release guide

The trail pack ships the route map and the offline index together. Use this checklist when publishing a new edition.

> [!IMPORTANT]
> Keep the map and index on the same revision. An older index can send a reader to the wrong trailhead.

## Build the pack

- [x] Review the [route diagram](Field-Notes.md#routes).
- [ ] Regenerate the offline index.
- [ ] Verify the archive on a second Mac.

```sh
# Keep the release name stable across builds.
edition="winter"
tar -czf "trail-pack-${edition}.tar.gz" map.svg index.json
```

| File | Used by | Verification |
| --- | --- | --- |
| `map.svg` | Reader | Zoom in until the smallest trail labels are readable. |
| `index.json` | Search | Look up a junction with a space in its name and confirm it leads to the correct marker. |

## Inspect the route

![The trail profile rises to a lookout before descending into a wooded valley](Assets/Trail%20profile.svg)

<details>
<summary>How to check an offline installation</summary>

Disconnect the network, reopen the [field notes](Field-Notes.md), and search for the lookout with <kbd>⌘</kbd> + <kbd>F</kbd>.[^offline]

</details>

[^offline]: The local profile and route diagram travel with this edition. External map links need a connection.

## Restore the previous edition

See the [rollback checklist](Rollback-Check.md).

Restore only after pausing distribution.

Check the map offline before resuming distribution.
