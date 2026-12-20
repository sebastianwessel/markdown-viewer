# Mermaid rendering baseline

Measured on 20 December 2026 using the shared fixtures in `Examples/Rendering/Mermaid/`. The app and Finder preview use MermaidKit 2.13.0, pinned to `d1e6de6d30728d1b829ccac836bf1abd2f6359e1`. The first run used the existing reader renderer and spacing selection before either was edited. The pin stayed unchanged throughout.

## What the diagrams showed

The deployment chart still has four pairs of crossing connectors in the native rendering. Both browser layouts avoided them. Increasing the gaps between ranks and nodes failed to remove them in the tested spacings. Dense many-to-many routing still crossed in all three engines. No tested engine produced intersecting node boxes, edge-label boxes or label and node boxes in the supported cases.

| Fixture | Nodes / edges / edge labels | Native spacing before → after | Native crossing pairs / intersections | Intermediate route points | Browser crossing pairs, Dagre / ELK |
|---|---:|---|---:|---:|---:|
| deployment | 11 / 13 / 6 | Regular → regular | 4 / 7 | 14 | 0 / 0 |
| long-labels | 6 / 8 / 4 | Regular → 4 pt grid | 0 / 0 | 8 | 0 / 0 |
| routing | 8 / 15 / 0 | Regular → regular | 13 / 14 | 28 | 10 / 11 |
| review | 8 / 12 / 3 | 60 pt node gap and 100 pt layer gap throughout | 1 / 1 | 30 | Unmeasured |
| styling | 3 / 2 / 0 | Regular → regular | 0 / 0 | 4 | 0 / 0 |

- **Long labels.** The previous choice put the request for more evidence and the return to review on a shared segment. MermaidKit reported `edges-doubled` on edges 2 and 4, counting from zero. The same issue persisted across 35 node and layer gap combinations. The engine’s 4 pt grid separated the routes without introducing new findings, losing text or changing the left-to-right direction. The scene grew from 1844.95 × 172.40 to 1848 × 176 pt. The result remains very wide and benefits from zoom.
- **Review.** Regular spacing hid a connector under a label and produced seven crossing pairs with 13 intersections. The existing selection reduced this to one pair crossing once, with two more intermediate points. The change keeps this result.
- **Routing.** MermaidKit flagged the crossing count above its budget. No tested chart had a disconnected endpoint, wire through a node, clipped label or overlapping node box. Crossings alone do not trigger a source fallback.
- **Stability.** Three independent parses and layouts per native case produced identical sorted geometry and spacing within each run. Both appearances retained the same PDF size and accessible description in the updated reader. Each browser engine produced a single set of node and label transforms and path data across six renders per supported fixture.

## Content and accessibility

The original native PDFs contained the expected node and edge text. The AppKit images had no accessibility description, including the two diagrams with authored `accTitle` and `accDescr`. The updated renderer assigns the author’s title and description to each image. Without a description, flowcharts list node labels and sequences list participants using the localized list formatter. Other types use the title or the library’s summary. The browser SVGs contained both accessibility elements for deployment and long-labels, neither for routing and styling.

The original wrapper showed source for an invalid statement but lost the reason. All three engines reject line 3 in `unsupported.mmd` for full rendering. The native parser can still supply an incomplete graph, so the wrapper rejects it and reports the offending line. Additional probes found that the parser silently accepted an unrecognized sequence statement, an unclosed description and an interactive link. The wrapper now detects a mismatch between sequence statements and parsed events, rejects unclosed description blocks and warns about disabled actions.

The styling fixture uses an inline class, class definition, node style and link style. The native theme replaces those styles. Previously there was no notice. The renderer now reports lines 3–6 and keeps the image available alongside the source. It also warns about ignored configuration and unresolved geometric defects. The tests verify these cases and PDF text extraction. They cannot establish syntax coverage for every Mermaid dialect, actual VoiceOver speech or legibility at every zoom level.

## Timings and reproduction

| Fixture | Native baseline median, ms | Native revised median, ms | Browser Dagre median, ms | Browser ELK median, ms |
|---|---:|---:|---:|---:|
| deployment | 38.64 | 42.61 | 44.3 | 51.9 |
| long-labels | 26.49 | 24.13 | 29.8 | 42.3 |
| routing | 25.36 | 25.94 | 31.3 | 42.9 |
| review | 33.96 | 34.95 | — | — |
| styling | 4.61 | 5.32 | 12.0 | 25.3 |

Run the native checks from the repository root.

```sh
MERMAID_BENCHMARK=1 xcrun swift test --disable-sandbox --force-resolved-versions \
  --filter 'MermaidGeometryTests|MermaidRendererTests|FlowchartLayoutTests'
```

The native run used the SwiftPM debug build on arm64 macOS 27.2.1. Seven warm samples per case timed initialization through light-mode PDF image creation on the main actor. The table uses the complete five-chart baseline run. Timings varied with concurrent work. Model, memory and power mode were unavailable to the test process. These samples exclude app launch, document parsing, display and PDF text extraction.

The native checks in `Tests/ReaderRenderingTests/MermaidGeometryTests.swift` use MermaidKit’s Core Text measurer, scene linter and positive-area frame intersections. They count proper intersections between polyline segments, excluding shared endpoints and collinear runs. A pair counts once even when its routes intersect repeatedly. The selector evaluates at most four layouts for flowcharts with 2–48 edges and up to 32 nodes and groups. It prefers fewer errors, then fewer other warnings, then fewer intersections. Ties keep the earlier layout. When regular spacing has errors, a 4 pt grid replaces the compact candidate and is tried first. Larger charts retain regular spacing without the extra geometry passes.

The browser comparison in `scripts/rendering/measure-mermaid.js` used isolated Chromium 159 in Playwright at 2000 × 1200, Mermaid.js 11.17.2 with default Dagre and `@mermaid-js/layout-elk` 0.2.3 with layered ELK via `registerLayoutLoaders`. The offline page used strict security and disabled HTML labels. After one warm-up, five samples timed SVG rendering and DOM layout. It checked axis-aligned DOM bounds and sampled paths at intervals of at most three SVG units to count crossing pairs. Sampling curves can miss an intersection. The different render targets and timing boundaries preclude a direct speed comparison. The browser tools are reference-only and ship in neither native bundle.

To repeat the browser comparison, load the local Mermaid 11.17.2 browser bundle, an esbuild browser bundle of the ELK 0.2.3 ESM entry with global name `layoutELK`, and the repository helper as classic scripts on an isolated page. Set `source` to one trusted fixture’s text. Use a fresh page for each engine if the previous render failed.

```js
mermaid.registerLayoutLoaders(layoutELK.default)
console.log(await measureMermaid(source, 'dagre'))
console.log(await measureMermaid(source, 'elk'))
```
