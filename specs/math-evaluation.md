# GitHub Markdown math rendering

Evaluated 20–21 December 2026. **Keep the TeX source readable and selectable. Defer typesetting.** A standalone SwiftMath prototype drew every valid test expression in a sandbox using one font. The safer loader needed access to library internals. The reader preserves selection and copying of the source. Typeset selection, spoken navigation and Finder behavior remain unverified. The reader gained no dependency.

[GitHub documents](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/writing-mathematical-expressions) MathJax, dollar and dollar-backtick inline forms, double-dollar blocks and fenced `math`. Markdown recognition belongs in the shared reader. An engine should receive only the expression and display mode. Keep prices, code, escaped delimiters and incomplete input under the reader’s control.

## What actually rendered

`Examples/Rendering/Math.md` supplied seven inline expressions, a display sum, a fenced matrix and a broken fraction. Five additional display probes exercised alignment, cases, named operators, double-struck letters with an arrow, and a brace with a binomial. An unknown inline command tested error handling.

| Engine | Valid sample expressions | Extra probes | Broken fraction | Unknown command |
|---|---:|---:|---|---|
| SwiftMath, both image APIs | 9/9 | 5/5 | Parse error | Parse error |
| iosMath | 9/9 | 3/5 | Parse error | Parse error |
| MathJax, standalone TeX to SVG | 9/9 | 4/5 offline | Error in output | Red command text inside SVG |
| KaTeX, HTML and MathML | 9/9 | 5/5 | Parse error | Parse error |

```text
\begin{aligned}a&=b+c\\d&=e\end{aligned}
\begin{cases}x& x>0\\0& x\le0\end{cases}
\operatorname{argmax}_{x} f(x)
\mathbb{R} \xrightarrow{f} \mathbb{C}
\underbrace{a+b}_{2} + \binom{n}{k}
\nosuchcommand{x}
```

**Native measurement.** Separate temporary SwiftPM executables used the tagged source and full font resources, with upstream file hashes checked against the Git trees. Apple Swift 6.4.4 on arm64 macOS 27.2 targeted macOS 14. The release build used `-debug-info-format none -Xswiftc -application-extension -Xcc -fapplication-extension` and linked Objective-C categories for iosMath with `-ObjC`. The host blocked dSYM generation in the first release build. Debug and release without dSYMs completed.

At 24 pt with Latin Modern Math, SwiftMath’s `MathImage.asImage()` returned finite ascent and descent. Its `MTMathImage` and iosMath’s `MTMathUILabel` also drew nonempty PNGs for every accepted case. iosMath rejected `\operatorname` and `\xrightarrow`. Repeating with eight points of padding reproduced the original pixels inside the crop. Both libraries placed some ink one pixel outside the original bounds, most visibly along the bottom of `r \ge 0.02`. Allow drawing insets and test baselines and clipping across scales.

Ten launches per native executable after warm-up took a median **117 ms** for SwiftMath’s `MathImage` and **150 ms** for iosMath. Each timing included process startup, all 16 inputs, drawing and PNG writes. The engines produced different numbers of images. These figures cannot predict typing latency or Quick Look memory use.

**Browser measurement.** An isolated Chromium 159 page loaded local scripts. MathJax’s `tex-svg.js` ran `tex2svg` after startup with automatic typesetting, menu, enrichment, speech and braille disabled. No additional requests appeared for the sample expressions. The double-struck probe required a retry and `tex2svgPromise` timed out while requesting `@mathjax/mathjax-newcm-font@4.1.3/svg/dynamic/double-struck.js` from jsDelivr. The [undefined-command extension](https://docs.mathjax.org/en/latest/input/tex/extensions/noundefined.html) displayed red text without a `data-mjx-error` marker. Checking only for an SVG or that marker would silently accept bad input.

KaTeX used an esbuild 0.28.2 bundle from tagged TypeScript. Both Chromium and Node 24.3.0 ran `renderToString` with `trust: false`, `throwOnError: true` and HTML plus MathML output. The Node run also set `maxExpand: 1000` and `maxSize: 10`. Output checks covered markup generation. They did not measure browser font layout, WebKit behavior, rendered fidelity against GitHub or spoken output.

## Revisions and distribution cost

These are the latest published releases checked on the evaluation date. Tags link to upstream maintenance notes. The revisions identify the tested inputs for a future pin.

| Upstream and tag | Revision | Release date and evidence |
|---|---|---|
| [mgriebling/SwiftMath 1.8.1](https://github.com/mgriebling/SwiftMath/releases/tag/1.8.1) | `404bdc709e43d0940e27969db0d98adc6ff39c4b` | 19 Dec 2026, malformed-input and table fixes |
| [kostub/iosMath 2.5.0](https://github.com/kostub/iosMath/releases/tag/2.5.0) | `838cddc01fdd67efd530f8bb67959ad2715f9b06` | 13 Jul 2026, array and matrix support |
| [mathjax/MathJax 4.1.3](https://github.com/mathjax/MathJax/releases/tag/4.1.3) | `0bfa580685ca72e4a3a37657ccd754a65c1a42c6` | 3 Jul 2026, speech and enrichment loop fixes |
| [KaTeX/KaTeX v0.19.1](https://github.com/KaTeX/KaTeX/releases/tag/v0.19.1) | `8000fbd4e29cca2c0cb1e88b745af3ed2f436b66` | 23 Oct 2026, raw argument parsing fix |

Sizes below are uncompressed bytes per copy. Executable sizes, signing, packaging and compression will change actual distribution costs.

| Candidate | Code license | Resources and redistribution checks |
|---|---|---|
| [SwiftMath package](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Package.swift) | [MIT](https://github.com/mgriebling/SwiftMath/blob/1.8.1/LICENSE) | [12 fonts and tables](https://github.com/mgriebling/SwiftMath/tree/1.8.1/Sources/SwiftMath/mathFonts.bundle), 7,363,269 bytes. The [license list](https://github.com/mgriebling/SwiftMath/blob/1.8.1/README.md#fonts) covers only five faces. Reconcile the remaining embedded OFL notices and preserve the MathChat, GUST and STIX terms. |
| [iosMath package](https://github.com/kostub/iosMath/blob/2.5.0/Package.swift) | [MIT](https://github.com/kostub/iosMath/blob/2.5.0/LICENSE) | [8 fonts and tables](https://github.com/kostub/iosMath/tree/2.5.0/iosMath/fonts), 7,234,424 bytes. Includes GUST documentation and OFL notices for Fira, Noto, STIX Two and XITS. Verify the bundled New Computer Modern version against its original terms. |
| MathJax | [Apache 2.0](https://github.com/mathjax/MathJax/blob/4.1.3/LICENSE) | `tex-svg.js` alone is 1,849,625 bytes. `tex-chtml.js` is 997,445 bytes before web fonts. [Local hosting](https://docs.mathjax.org/en/latest/web/hosting.html) needs a pinned inventory of [additional font data](https://docs.mathjax.org/en/latest/output/fonts.html), extensions and any speech files. Exact NewCM asset terms and total offline size remain open. |
| KaTeX | [MIT](https://github.com/KaTeX/KaTeX/blob/v0.19.1/LICENSE) | Test bundle 260,809 bytes plus [20 WOFF2 fonts](https://github.com/KaTeX/KaTeX/tree/v0.19.1/fonts) totaling 259,792 bytes, before matching CSS. All 20 font files matched the tag by Git hash and their embedded notices specify [SIL OFL 1.1](https://openfontlicense.org/open-font-license-official-text/). Include the font notices and reserved names. |

## Font inventory

Versions come from the OpenType name tables of the 20 tagged files above. The license column combines embedded notices with the packages’ font documentation. OFL means SIL Open Font License 1.1. Preserve each face’s copyright and reserved names. A dash indicates a face absent from that package.

| Face | SwiftMath 1.8.1 | iosMath 2.5.0 | Font terms |
|---|---|---|---|
| Asana Math | 000.958 | — | OFL |
| Euler Math | 0.61 | — | OFL |
| Fira Math Regular | 0.3.4 | 0.3.4 | OFL |
| Garamond-Math | 2022-01-03 | — | OFL |
| KpMath Light | 0.63 | — | OFL |
| KpMath Sans | 0.63 | — | OFL |
| Lete Sans Math | 0.41 | — | OFL |
| Libertinus Math Regular | 7.051 | — | OFL |
| Noto Sans Math Regular | 3.000 | 3.000 | OFL |
| [Latin Modern Math](https://ctan.org/pkg/lm-math) | 1.959 | 1.959 | GUST |
| [TeX Gyre Termes Math](https://ctan.org/pkg/tex-gyre-math) | 1.543 | 1.543 | GUST |
| XITS Math | 1.108 | 1.302 | STIX / OFL |
| [New Computer Modern Math](https://github.com/kostub/iosMath/blob/2.5.0/iosMath/fonts/README-New-Computer-Modern-Math.txt) | — | 4.0 | GUST in the OTF copyright and accompanying notice |
| STIX Two Math Regular | — | 2.13 b171 | OFL |
| TeX Gyre Pagella Math | — | 1.632 | GUST |

**XITS.** Both embed STIX terms. SwiftMath’s [OFL.txt](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Sources/SwiftMath/mathFonts.bundle/OFL.txt) contains the STIX Font License dated 24 May 2010. Reconcile iosMath’s [OFL notice](https://github.com/kostub/iosMath/blob/2.5.0/iosMath/fonts/OFL.txt) with its binary before distribution.

**MathJax remains separate.** Its dynamic request identified the package `@mathjax/mathjax-newcm-font@4.1.3`. That version identifies the JavaScript package. The precise upstream face revision, glyph derivation and distribution terms remain unverified. [New Computer Modern](https://ctan.org/pkg/newcomputermodern) lists both GUST and GPL with exceptions. Do not apply the iosMath font notice to MathJax’s glyph data.

## One-font AppKit prototype, 21 December 2026

**Inputs and notices.** Checked the 58 extracted SwiftMath files against the Git tree for the revision above. The package’s Latin Modern Math OTF and GUST text matched the [CTAN 1.959 distribution](https://ctan.org/pkg/lm-math) byte for byte. Its manifest credits B. Jackowski, P. Strzelczyk and P. Pianowski, 2012–2014. The prototype carried the original font and table, the [Computer Inspirations](https://github.com/mgriebling/SwiftMath/blob/1.8.1/LICENSE) and [MathChat](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Sources/SwiftMath/mathFonts.bundle/LICENSE) MIT notices, and CTAN’s [GUST license](https://mirrors.ctan.org/fonts/lm-math/doc/GUST-FONT-LICENSE.txt), [manifest](https://mirrors.ctan.org/fonts/lm-math/doc/MANIFEST-Latin-Modern-Math.txt) and [README](https://mirrors.ctan.org/fonts/lm-math/doc/README-Latin-Modern-Math.txt). Allow 798,803 bytes for the font and table plus 10,383 bytes for those five notices per target. The manifest also lists test and presentation files. Review the intended redistribution against the full manifest before shipping a subset.

**Sandbox.** On arm64 macOS 27.2.1, built the library in release mode with extension API checks. Packed the reduced nested font bundle into a standalone AppKit test app. Ran its executable twice, once per entitlement file in `Packaging/Store.entitlements` and `Packaging/StorePreview.entitlements`. Each ad-hoc signature used the hardened runtime and passed `codesign --verify --deep --strict`. Both runs reported a container home, with no network entitlement. The preview run used the same test app with the read-only grant. Finder has yet to load a preview extension with this renderer.

**Font loading.** An initial check before `MTMathImage` still allowed [MTFont](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Sources/SwiftMath/MathRender/MTFont.swift) to reopen files with forced unwraps. A second experiment added a temporary adapter inside the SwiftMath module. It checked the bundles and regular files, rejected symbolic links to the two files, read at most one byte past each expected size and checked SHA-256 before parsing. It passed those same bytes to Core Graphics and the property list parser, checked `LatinModernMath-Regular` and created a Core Text font without registering it. Internal `MTFontMathTable` and `MTTypesetter` APIs supplied the math table and line metrics. A supported upstream API for this path remains necessary to avoid maintaining a fork.

| Resource | Bytes | SHA-256 |
| --- | ---: | --- |
| `latinmodern-math.otf` | 733,736 | `6075562b771f8b82f0c179e363389684f2dd09de30038269e2628e504bd7be0f` |
| `latinmodern-math.plist` | 65,067 | `201e6a483783415f335328f2d02b356fe55cd478eb0cd052898236589c8cb946` |

**Checks per entitlement set.** Used all 16 expressions above, each at 16, 24 and 40 pt with black and white ink. Display math had eight points of padding. Both loaders produced the same counts.

- All 84 valid render attempts produced nonempty pixels. The adapter also returned finite nonnegative ascent and descent. The 12 invalid attempts returned parse errors.
- Mounted a selectable `NSTextView` with the original fixture or a short Unicode sentence for extra probes. A separate `NSImageView` held each valid preview. The selected accessibility text and UTF-16 range were exact in all 96 trials. All 96 selections round-tripped as plain text through a private pasteboard using the view’s writable types.
- Removed the outer bundle, inner bundle, font and table in separate builds, then independently corrupted one byte of each file without changing its size. Signed each variant after the change. All six launches fell back to TeX before rendering. Selection and copying passed in all six.
- An English description of the parsed atoms covered all nine valid fixture expressions, with a specific rule for the currency example. Read back the preview’s accessibility label and synthesized each description into non-silent PCM buffers with `AVSpeechSynthesizer`. The five additional valid expressions retained raw TeX labels. This checks label plumbing and synthesis only. VoiceOver pronunciation, navigation, localization and mathematical accuracy remain open.

## Reader and upstream checks, 21 December 2026

**Selectable TeX.** The `RenderingCorpusTests` suite opened Math.md in the app’s `ReaderView` and selected twelve passages after the compass emoji, including a sentence with three formulas, a fraction inside a formula, the dollar-backtick form, the matrix, malformed input and text beyond it. Each selection survived reflow from a light 800 pt view at 16 pt text to a dark 320 pt view at 24 pt. All 24 original Markdown ranges, AppKit accessibility ranges and selected strings matched. Copying through the text view’s writable types returned the expected plain text on a private pasteboard. This exercises the shipped source presentation. A typeset attachment would need the same checks and a VoiceOver walkthrough.

**Loader.** The [change between 1.8.1 and the latest commit checked](https://github.com/mgriebling/SwiftMath/compare/1.8.1...c4e9bd8c572266dfde749673e0119548ff25face) edited README.md. Rechecked the font and table hashes above. [MTFontMathTable](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Sources/SwiftMath/MathRender/MTFontMathTable.swift#L43) and [MTTypesetter](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Sources/SwiftMath/MathRender/MTTypesetter.swift#L431) remain internal. The public image API still loads the font before parsing input. Rejecting invalid TeX cannot protect against missing font resources.

**Redistribution.** Compared the [Latin Modern Math archive](https://mirrors.ctan.org/fonts/lm-math.zip) with its [manifest](https://mirrors.ibiblio.org/CTAN/fonts/lm-math/doc/MANIFEST-Latin-Modern-Math.txt). Both enumerate 16 files, with 12 matching paths. The archive places the font under `opentype/` instead of `otf/`, gives the Word sample and PDF different names and includes a root README. The manifest’s `presentation-lmodern_math.pdf` is missing from the [published directory](https://ctan.org/tex-archive/fonts/lm-math/doc). The [GUST notice](https://mirrors.ibiblio.org/CTAN/fonts/lm-math/doc/GUST-FONT-LICENSE.txt) references the [LaTeX Project Public License](https://www.latex-project.org/lppl/lppl-1-3c/), whose clause 2 treats partial distribution as modification. Before distributing the reduced bundle, resolve the inventory with the font maintainers and review the subset against clause 6. No candidate font or notices were added to either product.

## What would justify shipping

1. **Keep one native document.** Use a supported loader that accepts verified bytes and exposes baseline metrics. [MathImage](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Sources/SwiftMath/MathBundle/MathImage.swift) supplies baseline metrics, but its [font manager](https://github.com/mgriebling/SwiftMath/blob/1.8.1/Sources/SwiftMath/MathBundle/MathFont.swift) traps on registration failure and calls [CTFontManagerRegisterGraphicsFont](https://developer.apple.com/documentation/coretext/ctfontmanagerregistergraphicsfont%28_%3A_%3A%29), deprecated since macOS 15. The direct path avoids that registration but assumes valid resources and its image API omits baseline metrics. Resolve those issues upstream or retain source.
2. **Preserve the author’s text.** Find, selection, copy, annotations, diffs, Live editing, printing and accessibility must retain the source mapping. Provide a spoken description and a way to inspect exact TeX. Test VoiceOver, keyboard navigation, zoom, wrapping and light and dark appearances. Images alone lose math semantics. [MathJax’s speech and exploration](https://docs.mathjax.org/en/latest/basic/accessibility.html) and [KaTeX’s MathML](https://katex.org/docs/options) require an accessible presentation layer.
3. **Prove offline operation and safe failure.** Bound expression length, nesting, output size and total work. Exercise malformed input, cancellation and repeated opening under memory pressure. For a web prototype, isolate formulas, block navigation and all remote loads, disable dynamic imports from input and reset macros per expression. Apply [MathJax’s Safe controls](https://docs.mathjax.org/en/latest/options/safe.html) or [KaTeX’s trust and expansion limits](https://katex.org/docs/security). Neither browser experiment established that a web renderer could preserve native TextKit interactions.
4. **Test both signed targets.** `scripts/build-app.sh` copies selected resources. Both native packages need explicit SwiftPM resource bundles in the app and extension, adding about 14–15 MB combined before linked code if duplicated. Both also copy an unused Python font generator. Exclude it and verify all assets, notices and signatures. Keep existing entitlements, including no network client access in the Store app and Store preview. Passing [extension API checks](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html) in command-line executables provides compile evidence only. Sandboxed launch of the integrated reader, Finder Quick Look, actual release size, peak memory and App Store review remain unverified.
