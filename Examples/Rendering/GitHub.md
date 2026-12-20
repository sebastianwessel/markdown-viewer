# Release checklist

🥾 **Trail Atlas 2.4** adds offline maps for the Aare valley. Start with the
[rollout plan](#rollout-plan) and check the [risk notes](#risk-notes) before publishing.

- [x] Package the signed build.
  - [ ] Review the rollout plan.
  - [X] Verify the **German** route names.
- [ ] Publish the [release notes](#release-details).

## Rollout plan

Move from ~~Friday~~ to **Monday** so support can follow the launch.[^support]

| Region | Build | Share | Exit criteria |
| :----- | :---: | ----: | :------------ |
| Zürich | `rc.1` | 5% | Download the city map. |
| Bern | `rc.2` | 25% | Check **offline routing**.<br>Reopen without Wi-Fi. |
| Basel | `rc.3` | 100% | Pass the `walk\|cycle` filter test. |

## Risk notes

> [!NOTE]
> Cached maps remain available during the upgrade.

> [!TIP]
> Press <kbd>⌘</kbd> + <kbd>F</kbd> to find a route.

> [!IMPORTANT]
> Keep the **previous build** available for rollback.

> [!WARNING]
> Pause if downloads fail in two regions.[^support]

> [!CAUTION]
> Deleting the cache removes unsynced tracks.

## Release details

<details>
<summary>Route marker &amp; keyboard checks</summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="SVG/dark.svg">
  <img src="SVG/light.svg" alt="Route marker" width="240">
</picture>

Confirm the marker remains visible in both appearances. Open the **route picker**
and select the next waypoint with <kbd>↓</kbd>.

</details>

<details open>
<summary>Example issue report</summary>

```markdown
- [ ] Attach a screenshot.
> [!NOTE]
> Keep exact coordinates private.
```

</details>

## References

The [GFM tables](https://github.github.com/gfm/#example-200) and
[nested tasks](https://github.github.com/gfm/#example-280) examples cover the
escaped pipe and checkbox structure above. GitHub also documents
[alerts and footnotes](https://docs.github.com/en/get-started/writing-on-github/getting-started-with-writing-and-formatting-on-github/basic-writing-and-formatting-syntax)
and [collapsed sections](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/organizing-information-with-collapsed-sections).

[^support]: The **support desk** covers the first two hours.
    Email support@example.org with the build number.
