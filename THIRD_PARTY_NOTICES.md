# Third-party notices

StarSlash (provisional name) includes or links the third-party components below. This inventory
was checked on 2026-12-08 against the license files of the pinned revisions (SwiftPM checkouts in
`.build/checkouts/` and `Resources/Preview/vendor/`). It is a working record for Phase 0, **not**
legal clearance of a public release; PLAN.md §12 requires a full SBOM review before P5.

The project's own license has not been decided yet.

## Compiled into the app and CLI binaries

### swift-markdown 0.9.0

- Source: https://github.com/swiftlang/swift-markdown (revision `25cb61d3482054b09ae76ca4f281b1bfe7fe5a43`)
- License: Apache License 2.0 **with the Runtime Library Exception** (`LICENSE.txt`). Under the
  exception, portions embedded into a binary as a result of compilation may be redistributed
  without the attribution required by Sections 4(a), 4(b) and 4(d).
- Copyright (c) 2021 Apple Inc. and the Swift project authors (`NOTICE.txt`).

### swift-cmark (cmark-gfm) 0.9.0

- Source: https://github.com/swiftlang/swift-cmark (revision `08ddb528923cc1a6527e02b7a1aee9e516ca749a`),
  a dependency of swift-markdown.
- License: BSD 2-Clause (`COPYING`), Copyright (c) 2014, John MacFarlane. Redistribution in binary
  form must reproduce the copyright notice, the conditions and the disclaimer; the full text is
  reproduced below.
- `COPYING` also lists MIT-style permission notices for files derived from other projects:
  houdini (C) 2012 Vicent Martí; `buffer.h`, `buffer.c`, `chunk.h` (C) 2012 GitHub, Inc.;
  `utf8.c` from utf8proc (C) 2009 Public Software Group e. V., Berlin. (The `normalize.py`, spec
  and test-suite notices cover files that are not compiled into the product.)

### swift-argument-parser 1.8.2 (CLI only)

- Source: https://github.com/apple/swift-argument-parser (revision `6a52f3251125d74daf04fcbd5e6f08a75d074382`)
- License: Apache License 2.0 with the Runtime Library Exception (`LICENSE.txt`).

### Swift runtime and Apple frameworks

The Swift standard library and Foundation/SwiftUI/AppKit/WebKit are provided by macOS and are not
redistributed.

## Bundled preview assets (`Contents/Resources/Preview/vendor/`)

Versions and SHA-256 checksums: `Resources/Preview/ASSETS.lock`, fetched from npm by
`Scripts/fetch-preview-assets.sh`. The original license files ship next to the assets.

### KaTeX 0.19.1 (JavaScript, CSS and fonts)

- Source: npm `katex@0.19.1`, https://github.com/KaTeX/KaTeX
- License: MIT, Copyright (c) 2013-2020 Khan Academy and other contributors
  (`vendor/katex/LICENSE`).
- Fonts (`vendor/katex/fonts/KaTeX_*.ttf|woff|woff2`): the npm package ships no separate font
  license file, so they are distributed under the package's MIT license above. The fonts are
  generated in the upstream katex-fonts project from Computer Modern–derived sources. **Open
  item:** confirm the font licensing in the katex-fonts repository at the matching revision before
  public distribution.

### Mermaid 12.4.1

- Source: npm `mermaid@12.4.1`, https://github.com/mermaid-js/mermaid
- License: MIT, Copyright (c) 2014-2022 Knut Sveidqvist (`vendor/mermaid/LICENSE`).
- `mermaid.min.js` is a bundle that embeds third-party libraries. Banners and identifiers in the
  file show at least DOMPurify 3.4.17 (Apache-2.0 or MPL-2.0, (c) Cure53 and contributors), d3
  modules (ISC), dagre, cytoscape, lodash-es, dayjs, roughjs and marked (MIT). **Open item:**
  produce a full transitive license list from Mermaid's `package.json`/lockfile for the SBOM.

### marp-core 4.4.0 and the packages bundled with it

- Source: npm `@marp-team/marp-core@4.4.0`, https://github.com/marp-team/marp-core
- License: MIT, Copyright (c) 2018 Marp team (marp-team@marp.app).
- `vendor/marp/marp.min.js` is a bundle made by `Scripts/fetch-preview-assets.sh` from the
  lockfile in `Scripts/preview-bundles/marp/` ([ADR 0009](docs/decisions/0009-marp-slides.md)).
  `vendor/marp/LICENSES.txt` is generated with it and reproduces the license text of every package
  in the bundle: @marp-team/marpit and marpit-svg-polyfill (MIT), markdown-it and its parts
  (MIT), PostCSS and postcss-selector-parser, postcss-nesting and @csstools packages (MIT,
  MIT-0), highlight.js 11.12.0 (BSD-3-Clause), KaTeX 0.17.0 (MIT), mathjax-full 3.2.2 and
  mhchemparser (Apache-2.0; neither ships a NOTICE file), entities (BSD-2-Clause), js-yaml, xss,
  cssfilter, nanoid, lodash.kebabcase (MIT), picocolors (ISC). `esbuild` is used to make the
  bundle and is not part of it.

## Built-in export styles (`Contents/Resources/Styles/`)

The project owner's own work, imported from their `mdx` style library by
`Scripts/import-styles.sh` (ADR 0010): the styles' `style.tex`, `style.css`, `reference.docx`,
`docx.json`, `highlight.theme` and `mermaid.json`, the `mdx.lua` filter and `template.html`.
`starslash.lua` is the app's own. Some styles take their colours from published themes, all
under the MIT License: latte from Catppuccin (Latte), nord from Nord, tokyo from Tokyo Night,
obsidianite from the Obsidianite theme for Obsidian (its code colours from Dracula). No theme's
files are included, only colour values. The styles name fonts (Aptos, Consolas, Charter, SF Pro,
SF Mono and others) that are not bundled; the Mac's or Word's are used.

## Artwork

The app icon (the "reflection" design) was supplied by the project owner on 2026-12-08 and
replaces the earlier image-generated icon. The owner's files are kept unchanged in
`Artwork/original/` (`StarSlash-reflection.svg`, `.pdf`, `.icns`, `-icon.png`).
`StarSlash-icon.svg` is the same artwork with its outline moved onto the macOS icon grid (Apple's
continuous-corner tile, 824/1024) and the glyphs scaled to match; `StarSlash-icon.png` and
`StarSlash.icns` (shipped in the app) are generated from it by `Scripts/make-icon.sh`.
**Open item:** record how the original artwork was made (tool, any sources), as was done for the
earlier icon.

## External tools used at runtime but not bundled

These are discovered on the user's system (`ExecutableLocator`) and run as separate processes.
They are **not** distributed with StarSlash. If any of them is bundled later, its license
obligations (notices, source offer) must be handled before release.

| Tool | Used for | License (upstream) |
|---|---|---|
| Pandoc | HTML/DOCX/PDF export | GPL-2.0-or-later |
| TeX distribution (`xelatex` / `lualatex`, e.g. MacTeX, BasicTeX, TeX Live) | PDF export | various free licenses (LPPL, GPL, OFL fonts, ...) |
| `mdx` style library (`~/dotfiles/mdx`: `mdx.lua`, templates, `styles/*`) | export and preview styles | the user's own files; not shipped |
| MathJax (fetched from jsDelivr by Pandoc during HTML export) | math in exported HTML | Apache-2.0 |
| Ghostty (standalone app, fallback launch only) | external terminal | MIT |
| `zip` / `unzip` (macOS) | DOCX post-processing | system tools |

Embedded Ghostty is linked into the app through libghostty-spm 2.2.2026120701 (MIT; Ghostty
itself MIT; DisplayLink 3.0.1, MIT) ([docs/decisions/0005-terminal.md](docs/decisions/0005-terminal.md)).
Their full notices, and the resources the wrapper bundles (Ghostty's terminfo entry, its MIT
shell integration, bash-preexec, MIT), still have to be added here before a release.

---

## Full license texts

### Apache License 2.0 with Runtime Library Exception

Applies to swift-markdown and swift-argument-parser. The full text is at
https://www.apache.org/licenses/LICENSE-2.0 and in each project's `LICENSE.txt`. The exception
reads:

> As an exception, if you use this Software to compile your source code and portions of this
> Software are embedded into the binary product as a result, you may redistribute such product
> without providing attribution as would otherwise be required by Sections 4(a), 4(b) and 4(d) of
> the License.

### cmark (BSD 2-Clause)

```text
Copyright (c) 2014, John MacFarlane

All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.

    * Redistributions in binary form must reproduce the above
      copyright notice, this list of conditions and the following
      disclaimer in the documentation and/or other materials provided
      with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

The MIT-style notices for houdini, GitHub buffer code and utf8proc are reproduced verbatim in
swift-cmark's `COPYING`; a release build must ship that file (or this section expanded with it).

### MIT License (KaTeX, Mermaid)

```text
The MIT License (MIT)

Copyright (c) 2013-2020 Khan Academy and other contributors   [KaTeX]
Copyright (c) 2014 - 2022 Knut Sveidqvist                       [Mermaid]

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
