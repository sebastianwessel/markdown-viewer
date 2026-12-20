# Mermaid rendering baseline

Measured on 20–21 December 2026 using the shared fixtures in `Examples/Rendering/Mermaid/`. The app and Finder preview use MermaidKit 2.13.0, pinned to `d1e6de6d30728d1b829ccac836bf1abd2f6359e1`. The first run used the reader at ed2de2e before the routing change. The pin stayed unchanged throughout.

## What the diagrams showed

The deployment chart went from four crossing pairs and seven intersections to none. Both browser layouts also avoided crossings. Dense many-to-many routing still crossed in all three engines. No tested engine produced intersecting node boxes, edge-label boxes or label and node boxes in the supported cases.

| Fixture | Nodes / edges / edge labels | Selected native layout | Native crossing pairs / intersections before → after | Intermediate route points | Browser crossing pairs, Dagre / ELK |
|---|---:|---|---:|---:|---:|
| deployment | 11 / 13 / 6 | Extra rank, 10 pt node gap | 4 / 7 → 0 / 0 | 14 | 0 / 0 |
| long-labels | 6 / 8 / 4 | 4 pt grid | 0 / 0 → 0 / 0 | 8 | 0 / 0 |
| routing | 8 / 15 / 0 | Regular | 13 / 14 → 13 / 14 | 28 | 10 / 11 |
| review | 8 / 12 / 3 | 60 pt node gap, 100 pt layer gap | 1 / 1 → 1 / 1 | 30 | 2 / 1 |
| styling | 3 / 2 / 0 | Regular | 0 / 0 → 0 / 0 | 4 | 0 / 0 |

- **Deployment.** Increasing the gaps between ranks and nodes failed to remove the crossings. Changing the first declared node could remove them, but placed a recovery step above the build. Instead, the reader gives the shorter of two crossing, labeled paths into the same box an extra rank. Here that is the failed region check leading to restoration. The scene changed from 555.21 × 915.13 to 524.17 × 1003.26 pt. The build remains at the top. The graph, direction, labels, accessibility metadata and endpoints are unchanged apart from the one link’s minimum span. The number of bends stayed constant.
- **Long labels.** Regular spacing put the request for more evidence and the return to review on a shared segment. MermaidKit reported `edges-doubled` on edges 2 and 4, counting from zero. The same issue persisted across 35 node and layer gap combinations. The engine’s 4 pt grid separated the routes without introducing new findings, losing text or changing the left-to-right direction. The scene grew from 1844.95 × 172.40 to 1848 × 176 pt. The result remains very wide and benefits from zoom.
- **Review.** Regular spacing hid a connector under a label and produced seven crossing pairs with 13 intersections. The wide spacing reduced this to one pair crossing once, with two more intermediate points. The change keeps this result.
- **Routing.** MermaidKit flagged the crossing count above its budget. No tested chart had a disconnected endpoint, wire through a node, clipped label or overlapping node box. Crossings alone do not trigger a source fallback.
- **Stability.** Three independent parses and layouts per native case produced identical sorted geometry and spacing within each run. Both appearances retained the same PDF size and accessible description in the updated reader. Each browser engine produced a single set of node and label transforms and path data across six renders per supported fixture.

## Content and accessibility

Native PDF text extraction retained the expected node and edge labels. The reader opened the deployment chart from a Markdown file in a 720 × 480 pt AppKit window. Its attachment matched the rerouted PDF’s size and retained the authored accessibility description. When the author omits a description, flowcharts list node labels and sequences list participants using the localized list formatter. Other types use the title or the library’s summary. The browser SVGs contained both accessibility elements for deployment and long-labels. Routing, review and styling had neither.

All three engines reject line 3 in `unsupported.mmd` for full rendering. The native parser can still supply an incomplete graph, so the wrapper rejects it and reports the offending line. Additional probes found that the parser silently accepted an unrecognized sequence statement, an unclosed description and an interactive link. The wrapper detects a mismatch between sequence statements and parsed events, rejects unclosed description blocks and warns about disabled actions.

The styling fixture uses an inline class, class definition, node style and link style. The native theme replaces those styles. The renderer reports lines 3–6 and keeps the image available alongside the source. It also warns about ignored configuration and unresolved geometric defects. The tests verify these cases and PDF text extraction. They cannot establish syntax coverage for every Mermaid dialect, actual VoiceOver speech or legibility at every zoom level.

## Timings and reproduction

| Fixture | Native baseline median, ms | Native revised median, ms | Browser Dagre median, ms | Browser ELK median, ms |
|---|---:|---:|---:|---:|
| deployment | 37.25 | 32.52 | 37.6 | 50.4 |
| long-labels | 20.99 | 21.25 | 25.8 | 39.9 |
| routing | 22.81 | 19.96 | 30.5 | 41.6 |
| review | 30.66 | 30.64 | 28.1 | 39.2 |
| styling | 4.28 | 4.30 | 11.3 | 23.8 |

Run the native checks from the repository root.

```sh
MERMAID_BENCHMARK=1 xcrun swift test --disable-sandbox --force-resolved-versions \
  --filter 'MermaidGeometryTests|MermaidRendererTests|FlowchartLayoutTests'
```

The native run used the SwiftPM debug build on arm64 macOS 27.2.1. Seven warm samples per case timed initialization through light-mode PDF image creation on the main actor. The table uses complete five-chart runs before and after the routing change. Timings varied with concurrent work. The machine reported MacBookPro18,2 and 64 GiB of RAM. Power mode was unmeasured. These samples exclude app launch, document parsing, display and PDF text extraction.

To isolate routing time, a second debug harness used the same parsed fixtures for both selectors, compiled with the same Swift compiler and debug MermaidKit objects. It alternated which selector went first in each pair and discarded one warm-up pair. The median of 41 pairs went from 18.95 to 12.77 ms for deployment and 12.56 to 9.74 ms for routing. Review went from 20.51 to 20.68 ms. These are local observations, with background jobs running during some samples.

The native checks in `Tests/ReaderRenderingTests/MermaidGeometryTests.swift` use MermaidKit’s Core Text measurer, scene linter and positive-area frame intersections. They count proper intersections between polyline segments, excluding shared endpoints and collinear runs. A pair counts once even when its routes intersect repeatedly. The selector evaluates at most four layouts for flowcharts with 2–48 edges and up to 32 nodes and groups. It prefers fewer errors, then fewer other warnings, then fewer intersections. Ties keep the earlier layout. When regular spacing has errors, a 4 pt grid replaces the compact candidate and is tried first. For a crossing merge with two labeled links and no layout errors, a narrow variant with one extra rank replaces the compact candidate. The PDF API accepts source only. The reader reparses a private drawing copy containing one extra dash and compares the entire flowchart with the expected graph. It retains the original input on a mismatch. A regression test covers an arrow in a comment. The original Markdown and diagnostic line numbers stay untouched. Flat charts with more links than nodes, no link labels and only crossings skip the 100 pt label-clearance pass. The dense fixture kept its regular geometry after the change. Larger charts retain regular spacing without the extra geometry passes.

The browser comparison in `scripts/rendering/measure-mermaid.js` used isolated Chromium 159 in Playwright at 2000 × 1200, Mermaid.js 11.17.2 with default Dagre and `@mermaid-js/layout-elk` 0.2.3 with layered ELK via `registerLayoutLoaders`. The offline page used strict security and disabled HTML labels. After one warm-up, five samples timed SVG rendering and DOM layout. It checked axis-aligned DOM bounds and sampled paths at intervals of at most three SVG units to count crossing pairs. Sampling curves can miss an intersection. The different render targets and timing boundaries preclude a direct speed comparison. The browser tools are reference-only and ship in neither native bundle.

To repeat the browser comparison, load the local Mermaid 11.17.2 browser bundle, an esbuild browser bundle of the ELK 0.2.3 ESM entry with global name `layoutELK`, and the repository helper as classic scripts on an isolated page. Set `source` to one trusted fixture’s text. Use a fresh page for each engine if the previous render failed.

```js
mermaid.registerLayoutLoaders(layoutELK.default)
console.log(await measureMermaid(source, 'dagre'))
console.log(await measureMermaid(source, 'elk'))
```
