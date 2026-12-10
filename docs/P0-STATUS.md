# Phase 0 status

Tracks the PLAN.md §8 spike items and the P0 gate. **Rule:** an item is "passed" only when the
check was actually run and its evidence is linked or recorded here. "Code exists" or "compiles"
is not a pass.

Legend: `[ ]` not started · `[~]` in progress · `[x]` passed (with evidence) · `[!]` failed/blocked ·
`[?]` cannot be verified with current resources

Last updated: 2026-12-09.

## Environment

- Mac: Apple Silicon, macOS (Darwin 27.2). Toolchain: Xcode 27.2, Swift 6 language mode,
  SwiftPM. Exact Mac model/OS build to be recorded with the first measurements.
- Pinned dependencies: swift-markdown 0.9.0, swift-cmark 0.9.0, swift-argument-parser 1.8.2
  (`Package.resolved`); KaTeX 0.19.1, Mermaid 12.4.1 (`Resources/Preview/ASSETS.lock`).
- External tools present on the development Mac: Pandoc (`/opt/homebrew/bin/pandoc`), xelatex and
  lualatex (`/Library/TeX/texbin`), `mdx` style library at `~/dotfiles/mdx`. Versions used for the
  2026-12-09 export run: Pandoc 3.14, XeTeX 3.141592653-2.6-0.999998 and LuaHBTeX 1.24.0 (TeX Live
  2026 BasicTeX, with `lastpage xurl lualatex-math luacolor lua-ul selnolig` added via `tlmgr`).
  `mmdc` (mermaid-cli) is not installed.

## Spike items (PLAN §8)

### 1. One window: native editor, fixture explorer, WKWebView preview, embedded Ghostty

- `[x]` Single main window with explorer, NSTextView-based editor (per-document text views and undo)
  and live preview: built and launched from `build/StarSlash.app` on the fixture folder (2026-12-08).
- `[x]` WKWebView preview with bundled KaTeX/Mermaid, CSP and restricted `starslash://` scheme
  ([0004](decisions/0004-preview-renderer.md)); offscreen snapshot and security checks passed.
- `[x]` Embedded Ghostty in the app's bottom panel (libghostty-spm pinned exactly, `.exec` backend):
  `build/StarSlash.app` starts `login → -/bin/zsh` on its own tty in the explorer folder, themed;
  terminal tabs, Open Terminal Here, close/quit confirmation for running programs, SessionReaper
  teardown; shell gone after quit (2026-12-08). Spike: `Spikes/GhosttyTerminal`
  ([0005](decisions/0005-terminal.md)). Manual checklist (IME, mouse, clipboard, agents) still open.
- `[~]` Signed development build: `Scripts/build-app.sh` produces an ad hoc signed, hardened-runtime
  bundle. Development/Developer ID signing is not set up.
- `[x]` Toolchain and dependency revisions pinned (`Package.resolved`, `ASSETS.lock`).

### 2. Real zsh PTY, TUI and a terminal agent

Evidence below is from the standalone spike (`swift run GhosttySpike --selftest`, 48 checks), not yet
from the app:

- `[x]` Real PTY-backed login `/bin/zsh` (own process group, controlling tty) in a Ghostty surface.
- `[~]` Full-screen TUI: vim with Unicode/CJK and resize passed. Agents: `claude` and `codex`
  resolve on the shell's PATH; interactive agent sessions not yet run.
- `[~]` Resize and Ctrl-C/Z/D passed. IME, mouse selection, copy/paste and splits: manual checklist
  in 0005, not run.
- `[x]` No orphans after 20 create/destroy cycles, **with** the `SessionReaper` cleanup: without it,
  background jobs (`sleep &`) survive window close because Ghostty's hangup to setuid
  `/usr/bin/login` fails. The reaper must be part of the app's TerminalAdapter.

### 3. Editing and preview performance

- `[ ]` Edit a 100 KB fixture; render headings, tables, code, math and a Mermaid diagram.
- `[~]` 1 MB file with graceful preview throttling: the preview waits as long as the last render
  took (≥150 ms) and never runs two renders at once, so a 1 MB file previews when typing pauses
  instead of queueing ~300 ms renders. In code; not yet watched in the running app.
- `[~]` Record latency (p50/p95, ≥20 samples), memory (app vs WebKit processes) and
  preview-vs-Pandoc parser differences. Parser differences: [Fixtures/README.md](../Fixtures/README.md);
  View ▸ Preview with Pandoc shows Pandoc's own rendering on demand (`PandocCheckTests`).
  Core timings below; end-to-end key-to-display and memory still need the running app.

Core timings, 2026-12-09: Mac13,2 (M1 Ultra, 64 GB), macOS 27.2.1 (26B131), release build,
fixtures from `Scripts/generate-large-fixtures.sh` (101 KB / 3,873 lines and 1,000 KB / 38,281
lines). Run with `STARSLASH_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter
PerformanceBenchmarks`; the highlighter numbers come from a scratch harness that drives the app's
`MarkdownHighlighter` on a windowless NSTextView (attribute work only, no layout or drawing).

| Step | Document | p50 | p95 | Samples |
|---|---|---|---|---|
| Preview Markdown → HTML (off main) | 100 KB | 30.0 ms | 30.6 ms | 30 |
| Preview Markdown → HTML (off main) | 1 MB | 307 ms | 318 ms | 20 |
| Code-fence/front-matter scan (every key) | 1 MB | 1.4 ms | 1.5 ms | 30 |
| Highlighter, one key near the top | 100 KB | 0.19 ms | 0.22 ms | 40 |
| Highlighter, one key near the top | 1 MB | 1.25 ms | 2.1 ms | 40 |
| Highlighter, initial full styling | 1 MB | 467 ms | – | 1 |

Found and fixed with these measurements: the highlighter restyled the **whole document on every
key press** above a code block (17 ms per key at 100 KB, 294 ms at 1 MB), because any edit moved
the code-block offsets it compared. It now restyles only the edited paragraphs and blocks whose
structure changed.

### 4. Pandoc export through Process

- `[x]` Argument arrays, explicit cwd, staged output, concurrent stdout/stderr drain, timeout and
  process-group cancellation: `ProcessRunnerTests` (10) pass; CLI Ctrl-C leaves no processes and
  removes the staging folder.
- `[x]` Parity with the user's `mdx` on `~/dotfiles/mdx/primjer.md`: HTML and DOCX (the style built in as corporate)
  byte-identical, DOCX (tokyo) identical contents incl. page background.
  PDF, re-run 2026-12-09 on the Mac16,8 with the real TeX packages (no stand-ins; BasicTeX plus
  `lastpage xurl lualatex-math luacolor lua-ul selnolig`): `mdx` vs `starslash export` (debug build of
  d696ca6), styles corporate and tokyo × xelatex and lualatex. All four pairs: exit 0, 7 pages each,
  identical `pdftotext -layout` output and pixel-identical pages at 150 dpi (`pdftoppm`); bytes
  differ only by creation date/document ID.
- `[~]` Mermaid in PDF/DOCX uses `mmdc` (mermaid-cli 12.2.0, installed on the M1 Ultra since
  2026-12-08; **not installed on the Mac16,8**): `mdx.lua` renders each diagram with its own headless
  Chrome run. `primjer.md` contains no Mermaid, so the PDF parity run above does not cover it.
- `[~]` Export timings (2026-12-09, M1 Ultra, macOS 27.2.1, Pandoc 3.14, debug CLI build,
  `starslash export --format docx --style corporate`, warm runs): `Fixtures/standard.md` (191 lines,
  one Mermaid diagram) 1.6 s (8.3 s on the first, cold run); `Fixtures/generated/large-100k.md`
  23.9 s, of which about 1.1 s for each of its 21 Mermaid diagrams (the same diagram repeated:
  `mdx.lua` renders identical diagrams again), and 0.65 s with the diagrams removed. Pandoc alone
  on the 100 KB file without the filter: 0.33 s. HTML (MathJax inlining) not timed.
  PDF of `primjer.md` (7 pages, Mac16,8, single runs): xelatex 1.7 s (StarSlash) vs 1.8 s (`mdx`);
  lualatex 2.9–3.0 s for both. StarSlash adds no measurable overhead.

### 5. iCloud folder and external changes

- `[x]` Coordinated compare-and-save, external-change reconciliation and recovery store: unit tests
  pass (CoordinatedFileIO 11, DocumentSession 19, RecoveryStore 7), including dirty-buffer conflicts,
  deletion and a save/reconcile race. Unit tests on a local folder are not the iCloud check.
- `[ ]` Open a user-selected iCloud Drive folder; cloud-only download; offline cached editing.
- `[ ]` External modification of a clean file and of a dirty file (Finder/another editor and a
  terminal agent): demonstrate retained versions.
- `[?]` **Two-Mac iCloud conflict test: unverified.** Requires a second Mac on the same account;
  not available so far. Must stay "unverified", not "passed", until it is run.

### 6. Launch paths, CLI, DMG

- `[x]` Launch of `build/StarSlash.app` through Launch Services (`open -a … file folder`): opens the
  folder and document. Dock/Finder double-click not separately exercised.
- `[x]` Swift CLI (`Contents/Helpers/starslash`): open/export/styles/doctor/--version; headless
  export works from the bundled binary.
- `[x]` CLI paths with spaces, quotes, Unicode and leading hyphens (with `--`): checked by hand.
- `[~]` Test DMG: `Scripts/make-dmg.sh` creates and verifies a UDZO image (see "Packaging" below).
  Not yet installed and launched from the DMG on a clean account/Mac.

### 7. Results and decisions

- `[~]` Measured results: export timings under item 4 (DOCX, PDF); item 3: preview smoke run in
  `Spikes/PreviewBench/results/2026-12-09-smoke.md` (taken before d696ca6's preview throttling;
  re-run pending; its Mermaid timings are invalid because the bench page is throttled as hidden);
  editing in the running app not yet measured.
- `[ ]` API/ABI constraints (especially the terminal integration).
- `[~]` License inventory: [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) (open items: KaTeX
  font provenance, Mermaid transitive list).
- `[x]` Reproducible build instructions: README.md and [0002](decisions/0002-build-toolchain.md).
- Go/no-go decisions:
  - `[~]` Editor: NSTextView/TextKit in P0; CodeEditSourceEditor not yet evaluated.
  - `[~]` Terminal: spike recommends a pinned libghostty-spm integration behind a TerminalAdapter
    ([0005](decisions/0005-terminal.md)); go after the manual checklist and app integration.
  - `[x]` PDF engine: decided, Pandoc → LaTeX with `mdx` styles
    ([0003](decisions/0003-pdf-engine-and-mdx-styles.md)). The decision is made; the export
    quality check is item 4.
  - `[~]` Storage: coordinated compare-and-save model implemented; iCloud verification pending
    (item 5).

## Gate criteria (PLAN §8)

| Criterion | Status |
|---|---|
| No silent content loss | `[~]` unit tests pass (incl. CRLF save corruption found and fixed); manual external-edit and iCloud runs pending |
| Native text input stable (IME, Unicode, undo, large paste) | `[ ]` not tested |
| Real shell and agent usable | `[~]` spike: real zsh + vim pass; interactive agent session and app integration pending |
| Three exports (HTML, DOCX, PDF) open correctly | `[x]` HTML/DOCX match `mdx`; PDF pixel-identical to `mdx` (xelatex and lualatex). Mermaid in PDF/DOCX not checked against `mdx` |
| Terminal cleanup works (no orphans) | `[~]` spike: 0 orphans with SessionReaper; not yet in the app |
| iCloud conflicts demonstrably preserve data | `[ ]` single Mac not yet run; `[?]` two-Mac unverified |

**Gate result: not passed.** Several criteria have partial evidence (above); none is fully verified.

## Packaging evidence

Run of 2026-12-08 (release, arm64, version 0.0.1 build 1; code still changing, so numbers are
indicative only):

- `Scripts/build-app.sh`: `build/StarSlash.app` (17 MB) with `Contents/MacOS/StarSlash` (arm64,
  3.9 MB), `Contents/Helpers/starslash` (arm64, 4.3 MB), `Contents/Resources/StarSlash.icns`,
  `Contents/Resources/Preview/` (identical file list to `Resources/Preview/`), `Info.plist`
  (`plutil -lint` OK), `PkgInfo`.
- Signature: ad hoc, hardened runtime (`flags=0x10002(adhoc,runtime)`), helper identifier
  `local.provisional.starslash.cli` signed before the app; `codesign --verify --deep --strict`:
  "valid on disk / satisfies its Designated Requirement".
  Caveat (2026-12-08, since resolved by moving the repository to `~/Developer/starslash`): while it
  lived in iCloud-synced `~/Documents`, the File Provider re-added
  `com.apple.FinderInfo` to `build/StarSlash.app` afterwards, so a later verify of that copy
  reports "detritus". Signing/verification is therefore done in a temporary folder, and the DMG
  copy is cleaned and re-verified inside the mounted image.
- `build/StarSlash.app/Contents/Helpers/starslash --help`: prints usage (open/export/styles/doctor).
- `Scripts/make-dmg.sh`: `build/StarSlash-0.0.1.dmg`, UDZO, APFS volume "StarSlash", app +
  `/Applications` link, ~7.1 MB; `hdiutil verify` OK; `codesign --verify --deep --strict` of the app
  inside the mounted image OK. SHA-256 is written to `build/StarSlash-0.0.1.dmg.sha256` (it changes
  on every build; images are not reproducible byte-for-byte).
- GUI launch from the bundle/DMG: not yet exercised (item 6).
