# Native macOS Markdown IDE — Product and Engineering Plan

**Name: StarSlash** · **Icon: `*/`** · **CLI: `starslash`**

Planning document (8 December 2026): what the product is meant to be and the order of work. What has been built and checked is tracked in README.md (Status), TODO.md and docs/P0-STATUS.md.

## 1. Product intent and scope

Build a fast, native macOS workspace for writing, organizing and publishing Markdown, with an embedded Ghostty terminal and excellent support for external AI agents. Combine the useful workspace behavior of VS Code, linked-document features of Obsidian, ordinary Finder-compatible files, and Pandoc publishing. Existing research, teaching and Dropbox/iCloud folders must open without migration.

Use Swift 6, SwiftUI and AppKit. Start with Apple Silicon and macOS 15+, subject to dependency compilation in Phase 0. Use Xcode and Swift Package Manager. Introduce Rust only for a demonstrated bottleneck or a later cross-platform requirement. No Electron, mandatory account, telemetry, application server or proprietary document format. WebKit is appropriate for the preview; it is not the application shell.

The plan assigns delivery phases and does not treat the whole wishlist as a first-release promise.

### First usable release

- Native folder explorer, tabs, source editor, find/replace, command palette, quick open, workspace search and configurable panels.
- Live reading preview, user CSS, outline, front matter, tables, images, mathematics and Mermaid.
- Local files and user-selected iCloud Drive folders, autosave, recovery and safe external-change handling.
- Embedded Ghostty running a real shell and terminal agents, conditional on the integration gate below.
- Pandoc HTML/DOCX export and CSS-based PDF export with a clearly identified PDF dependency.
- Launch from Dock, Finder and CLI; a drag-to-Applications DMG.

### Later capabilities, not deleted requirements

Obsidian-style inline live editing, deeper knowledge indexing, research tools, extensive export formats, advanced Git workflows and system automation follow the stable document foundation. Full extension marketplace, built-in AI chatbot, debugger, full language-server IDE, proprietary sync and real-time collaboration remain outside initial scope. iPhone/iPad companions are future work; terminal processes and local Pandoc do not automatically transfer to those platforms.

## 2. Workspace and interaction requirements

| Area | Behavior | Delivery |
|---|---|---|
| Left sidebar | Lazy file explorer, workspace search, favorites/bookmarks; later tags and Git | P1/P4 |
| Main area | Reorderable/pinned/restored tabs; horizontal/vertical editor splits; source and reading modes | P1/P2 |
| Right sidebar | Headings, properties, backlinks and references | P2/P4 |
| Bottom panel | Ghostty tabs/splits, tasks, export logs, diagnostics | P0/P3/P4 |
| Status bar | Cursor/encoding, word counts, branch, export/document availability | P1–P4 |
| Layouts | Resizable/collapsible panels; named writing, research, publishing and agent presets | P1/P4 |

Explorer supports create, rename, move, duplicate, delete-to-Trash, drag-and-drop, reveal in Finder, open externally and Open Terminal Here. Preserve selection during refresh; do not recursively enumerate entire trees on the main thread. Support multiple roots and favorites, including local, iCloud, Dropbox and other mounted providers. Provider support means filesystem interoperability, not a promise of custom provider status APIs.

Native menus, multiple windows, Dock recents, file associations and folder drops are part of the app. PDFKit handles PDF; Quick Look or native viewers handle images and supported project assets. Include text editing for CSS, BibTeX, JSON, YAML and TOML, and a simple CSV viewer later.

### Keyboard behavior

Preserve familiar shortcuts with a configurable keybinding editor: `⌘P` quick open; `⌘⇧P` palette; `⌘B` explorer; Control-backtick terminal; `⌘⇧F` global search; `⌘⇧E` explorer focus; `⌘\\` split; `⌘F` find; `⌘G` next match; `⌘⇧V` preview; `⌘⇧O` heading; `⌘⇧S` Save As; `⌘⇧X` export; `⌘1`–`⌘4` layouts; `⌘K Z` focus mode. Resolve conflicts with native text editing, accessibility and terminal key handling explicitly.

## 3. Editor and Markdown model

Use an AppKit editor hosted in SwiftUI. Evaluate CodeEditSourceEditor first; keep an adapter boundary so an NSTextView/TextKit implementation remains possible. CodeEditSourceEditor uses its own editor dependencies: do not assume adopting it also means a particular TextKit 2 architecture. Benchmark editing and input behavior before choosing.

Document state owns file identity, encoding, line endings, text buffer, revision, dirty state, undo and last-saved base. Views never independently own competing file contents. Maintain Unicode correctness, Croatian/English spell checking, IME composition, emoji, accessibility, large paste and undo across edits.

Source mode ships first. Add syntax highlighting, regex find/replace, list continuation/renumbering, table formatting, heading navigation/folding, link autocomplete, snippets, image paste and attachment drops. Later add multiple cursors and native inline live editing. A source editor plus adjacent preview does not satisfy the inline live-editing requirement.

Default documents stay portable. Define explicit CommonMark/GFM and Pandoc dialect profiles, with optional wiki syntax. A fast parser and Pandoc have different grammars: maintain a compatibility fixture corpus and offer an on-demand Pandoc rendering check rather than claiming exact preview/export identity.

- Core: YAML properties, embedded images/documents, tables, footnotes, fenced code, task lists, mathematics, Mermaid and custom CSS snippets.
- Knowledge layer: `[[wikilinks]]`, backlinks, tags, callouts, collapsible headings, bookmarks and templates; later transclusion with cycle/depth limits and optional graph.
- Export transforms resolve wiki syntax and transclusion predictably and warn about unsupported constructs. Never silently lose content.
- Statistics include words, characters, headings, figures/tables, reading time and later section-level counts.
- Daily notes and canvas/whiteboard remain optional backlog items.

Use swift-markdown for supported syntax/AST analysis, not as an assumed complete Pandoc reader. Indexing uses a rebuildable local SQLite/FTS5 cache only if needed; documents remain authoritative.

## 4. Preview and publishing

Host a lazily created WKWebView with bundled assets. Parse/render away from the UI thread, debounce around 150 ms, cancel obsolete work, and apply results only to the matching buffer revision. Preserve scroll position and use source-block mappings for synchronized scrolling. Bundle Mermaid and one math renderer (MathJax or KaTeX after evaluation); do not require a CDN. Native text editing remains usable while preview is busy.

### Export contracts

| Output | Mechanism | Styling contract |
|---|---|---|
| HTML | Pandoc standalone HTML; optional embedded resources | CSS, templates, bundled math/diagram output |
| PDF, publication quality | Pandoc HTML → WeasyPrint, or Pandoc's selected HTML PDF engine | Print CSS, `@page`, pagination; requires an available engine |
| PDF, quick proof | WebKit PDF/print if practical | Explicitly labeled; pagination may differ from WeasyPrint |
| DOCX | Pandoc and reference DOCX | Word styles/reference template, not CSS |
| EPUB | Pandoc | Reader-dependent EPUB CSS |
| PPTX | Pandoc and reference PPTX | Slide styles/layouts, not arbitrary CSS |
| LaTeX/PDF | Pandoc and optional TeX toolchain | LaTeX templates; large optional dependency |
| Moodle HTML | Sanitized Pandoc HTML plus targeted CSS inlining | Test against actual Moodle sanitization; collapsible teaching cards may be restricted |

Pandoc's manual documents format options, defaults files, CSS, reference documents, citeproc and PDF engines. Matching screen and print CSS is a useful starting point, not a pixel-equivalence guarantee. [Pandoc manual](https://pandoc.org/MANUAL.html)

Export UI: named profiles, style/template browser, live CSS editing, page format (A4/A5/Letter/custom), TOC, numbered sections, citations, bibliography, CSL, headers/footers, cover pages, output directory, progress/cancel and readable stderr. Display a reproducible escaped command for copying, while execution uses an argument array.

Later: batch export, ordered chapter assembly, cross-references/figure numbering, Lua filters and project tasks. Cross-reference filters are separate dependencies when required; do not assume Pandoc alone implements every desired numbering scheme. Pre-render Mermaid for engines without JavaScript. Ensure mathematics survives each format's conversion.

Before export, choose save-current-buffer or an immutable staged snapshot, collect and download required assets, validate bibliography/styles, and stage outside iCloud. Resolve relative paths against documented project/resource roots. Write output atomically, and require an explicit choice before overwriting an existing destination.

## 5. Embedded Ghostty and agents

**libghostty exists and embedded Ghostty remains a core requirement.** The engineering question is which integration surface supplies the complete terminal needed here.

Upstream distinguishes its internal full embedding header from public libraries such as libghostty-vt. A VT parser/state library alone is not a ready-made AppKit terminal with renderer, shell and PTY. The upstream header explicitly directs external consumers toward public packages; therefore treat full embedding compatibility as a managed risk. [Upstream embedding header](https://github.com/ghostty-org/ghostty/blob/main/include/ghostty.h) · [Library packaging](https://github.com/ghostty-org/ghostty/blob/main/PACKAGING-LIBGHOSTTY.md)

Evaluate the third-party libghostty-spm wrapper, which advertises native views and host-managed I/O. It is not an official stability guarantee. Test a real PTY-backed `/bin/zsh`; a shell emulator/demo does not satisfy this requirement. Inspect the selected release's APIs, binary provenance, architecture and resources; pin a reviewed revision and checksums. [Wrapper repository](https://github.com/Lakr233/libghostty-spm)

Terminal adapter responsibilities: shell lifecycle, PTY resize, environment, cwd, foreground process groups, signal handling, keyboard/IME, mouse, clipboard, focus, scrollback, rendering and cleanup. Either the selected backend owns a responsibility or the host does; document that ownership. Test supported Ghostty themes/options rather than promising every standalone-app preference.

Agent workflow uses installed Claude Code, Codex and Gemini CLI executables. No proprietary chat client is required. Add launcher profiles, multiple sessions, project cwd, selected-path/context copying, prompt library, direct access to AGENTS.md/CLAUDE.md, checkpoints and diff review. Restore layout/cwd, not running processes or an agent's internal session unless that agent explicitly supports resumption.

Agents write real files. Their writes must use the same external-change safeguards as Finder or another editor. Review can show a checkpoint-to-disk diff; it cannot promise to approve a change before a freely running external agent writes it. API keys/tokens remain in Keychain or the external tool's credential store, never portable settings.

If embedded Ghostty fails the gate, record the failure and choose between maintaining a pinned integration, further investigation or a temporary external Ghostty launch. Do not silently substitute another terminal and mark the embedded requirement complete.

## 6. File safety, iCloud and portable configuration

Open user-selected iCloud Drive folders through NSOpenPanel/Finder-visible URLs. Do not hard-code internal Mobile Documents paths or build proprietary sync. App-specific iCloud containers and small-preference sync are separate entitlement-dependent options, not prerequisites for opening ordinary folders.

Implement coordinated reads/writes through NSFileCoordinator, NSFilePresenter notifications where appropriate, URL resource metadata/download APIs and NSFileVersion conflict handling where versions are available. FSEvents provides workspace invalidation, not a reliable per-edit transaction log. Reconcile on activation/rescan as events can coalesce. [Apple NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator)

State machine: unavailable/cloud-only → downloading → readable/clean → dirty → saving; independent external-change/conflict/error states. Only show statuses actually exposed by the provider. Local save success is not confirmation that another Mac has received the file.

For every save compare the current disk state with the last-read base under coordination. Clean buffer plus external edit may reload while preserving cursor/undo policy. Dirty buffer plus external edit must retain both versions and offer three-way compare/merge, reload external, or explicitly keep local. Handle delete, move, rename, permissions, disk full and interrupted save. Never silently overwrite dirty data. Keep recovery snapshots and local history outside synced folders.

Cloud-only files and referenced export assets need download progress, cancellation and actionable errors. Cached files can be edited offline; unavailable files cannot. Test shared iCloud folders, permission revocation and two-Mac conflicts. A durable “keep downloaded” guarantee depends on provider/OS capabilities: implement supported controls or clear best-effort download behavior rather than promising files can never be evicted. iCloud is not a backup.

| Data | Location/policy |
|---|---|
| Markdown, attachments, styles, templates, snippets, prompts, presets | Ordinary chosen folders; optionally synced |
| Workspace definitions/keybindings/portable settings | Optional selected iCloud or Git config directory |
| Window positions, machine paths, indexes, caches, logs, recovery | Local Application Support/Caches; bounded retention |
| Secrets | Keychain/external agent store; excluded from sync/context bundles |
| Terminals/process state | Local only; never synchronized |

Use a documented schema with migrations and precedence: defaults → user → workspace → transient command options. Workspace settings cannot automatically enable execution. Example provisional project folder: `.starslash/` with `workspace.toml`, `tasks.yaml`, `export.yaml`; user configuration can contain themes/styles/templates/snippets/prompts/export-presets/tasks/workspaces. The folder is optional. Validate changes and preserve the last valid configuration. Security-scoped bookmarks apply if a sandboxed distribution is introduced. Active Git repositories are preferably local; support ordinary synced folders without claiming distributed Git safety.

## 7. Architecture and implementation boundaries

```text
SwiftUI/AppKit shell: windows, commands, explorer, tabs and panels
  DocumentStore → DocumentSession → buffer/revision/undo/recovery
  WorkspaceService → coordinated file access + watchers + cloud availability
  EditorAdapter → native editor/highlighter
  PreviewService → parser + optional syntax transforms → restricted WKWebView
  TerminalAdapter → Ghostty backend + shell/PTY ownership
  ExportService → immutable job specification → Process + staged assets
  Search/KnowledgeService → rg + optional rebuildable SQLite index
  Configuration/TrustService → schemas, precedence, execution permissions
Shared core ← GUI and Swift CLI
```

UI mutations are main-actor isolated. Parsing, scanning, indexing, I/O and process drains run off the main actor with cancellation and bounded queues. Revision tokens prevent stale preview/index results. Avoid mirroring the entire document through SwiftUI state on every keystroke. Inject adapters so process/export/document safety can be tested independently of visual components.

Suggested repository: App, Core/Documents, Core/Workspace, Editor, Preview, Terminal, Export, Search, Knowledge, Configuration, CLI, Resources, Tests, Fixtures and Scripts; include ARCHITECTURE.md, STYLE.md, AGENTS.md and dependency/license records.

## 8. Technical proof of concept — Phase 0

This is the implementation specification for a spike, not a claim that a spike has already run. Time-box initially to 1–2 focused developer weeks; extend or stop based on evidence.

1. Build one signed-development macOS window with native editor, local fixture explorer, WKWebView preview and embedded Ghostty. Pin compiler/toolchain and dependency revisions.
2. Start a real zsh PTY, run a full-screen TUI and one available terminal agent; exercise resize, Unicode/IME, copy/paste, splits, Ctrl-C/D/Z and close while child processes run. Verify no orphan processes after repeated surface destruction.
3. Edit a 100 KB fixture; render headings, tables, code, math and a Mermaid diagram. Test a 1 MB file with graceful preview throttling. Record latency, memory and parser differences.
4. Execute Pandoc through Foundation Process with argument arrays and explicit cwd. Export the same fixture to HTML, DOCX and CSS PDF with a chosen available engine. Capture stdout/stderr concurrently to avoid pipe deadlock; cancellation terminates the job and cleans temporary files.
5. Open a user-selected iCloud folder. Exercise cloud-only download and offline cached editing. Modify a clean and a dirty file externally, including from the agent. Demonstrate retained versions; repeat across two Macs before declaring cloud robustness.
6. Launch via Dock and a minimal Swift CLI with paths containing spaces, quotes, Unicode and leading hyphens. Build a test DMG from the first spike.
7. Deliver measured results, API/ABI constraints, selected license inventory, reproducible build instructions and explicit go/no-go decisions for editor, terminal, PDF engine and storage.

Gate: no silent content loss; native text input stable; real shell and agent usable; three exports open correctly; terminal cleanup works; iCloud conflicts demonstrably preserve data. If no second Mac/account is available, mark cross-device acceptance unverified rather than passed.

## 9. Phased roadmap and acceptance gates

Durations are planning ranges for one experienced developer, not commitments or an assumption that agent assistance eliminates integration work. Build/package scripts start in P0 and evolve throughout.

| Phase | Indicative effort | Deliverables and exit criteria |
|---|---|---|
| P0: feasibility | 1–2 weeks | Spike above; dependency decisions and measurements; terminal gate resolved or explicit blocker |
| P1: safe native workspace | 3–5 weeks | Explorer, tabs/splits, autosave/recovery, quick open/palette/search, basic layouts/CLI; local and iCloud foundation; external dirty changes never lost |
| P2: Markdown experience | 2–4 weeks | Source/reading preview, CSS, outline/properties, attachments, math/Mermaid, scroll mapping; fixture corpus and keyboard/accessibility checks pass |
| P3: publishing | 2–4 weeks | Profiles, HTML/DOCX/CSS PDF, citations/CSL, engine diagnostics, cancellation/logs; golden fixture exports reviewed |
| P4: agents and knowledge | 3–6 weeks | Polished Ghostty tabs/splits, launchers, tasks, snapshots/diffs, Git UI, wiki links/backlinks/tags/templates, local history and multi-root workspace polish |
| P5: public-quality release | 2–4 weeks | Performance/accessibility pass, onboarding, dependency notices, signed/notarized DMG, clean-Mac install/CLI/update tests |
| P6: advanced backlog | Separately estimated | Inline live editing, multicursor, transclusion/graph, academic tools, additional exports/system automation; ship incrementally |

A useful personal alpha can precede P5. Do not advertise a stable public release until storage, security and distribution gates pass. Re-estimate after P0; inline live editing alone can materially expand the schedule.

### P6 requirements

- Research: BibTeX browser, citation autocomplete, missing/unused-reference diagnostics, CSL selection, metadata forms for authors/affiliations/abstract, Zotero bibliography import, bilingual Croatian/English comparisons, manuscript revision comparison and reviewer-response templates.
- Project templates: research paper, doctoral work, lectures, institutional documents and software documentation.
- Publishing: EPUB/PPTX/LaTeX, batch/assembled documents, figure/table/equation cross-references, advanced pagination and Moodle teaching cards.
- Git: status and diffs first; commits/branches later with transparent commands, safe handling of dirty worktrees and no surprise destructive actions.
- macOS: Spotlight integration with privacy choices, Quick Look, Finder actions, Services, Shortcuts, AppleScript, URL scheme and Share menu. Treat URL/automation requests as untrusted inputs.
- Optional minimap, daily notes, knowledge graph and canvas. Future iOS/iPadOS applications share document/configuration code while using platform-specific editor and storage UI.

## 10. Acceptance criteria and validation

### Functional and data-integrity checks

- Open an existing folder and edit/save ordinary Markdown without creating a mandatory vault or database.
- Tab/window restoration preserves file identity, layout and recoverable dirty contents after forced termination.
- Rename/delete/external overwrite while dirty produces a recovery/merge path, not silent data loss; include coordinated-write races, permission failure and disk-full simulation.
- Two Macs can edit cached iCloud documents offline and later reconnect with a visible, non-destructive conflict outcome. Cloud-only assets are downloaded or explicitly reported before export.
- HTML, DOCX and CSS PDF fixtures preserve text, links, images, Unicode, bibliography and mathematical content; inspect rendered output, not merely exit status. Missing resources fail clearly.
- Terminal passes shell/TUI/agent, resize/IME, signals, clipboard and lifecycle tests; restored sessions do not claim a dead process is running.
- Standard Markdown remains usable in VS Code/Obsidian; optional syntax conversion has documented warnings.
- Keyboard-only navigation and VoiceOver can reach the explorer, editor, preview controls, terminal and export results.

### Performance checks

Initial targets remain targets until measured: cold start ≤500 ms to an editable empty window; idle memory ≤100 MB without instantiated preview/terminal; preview debounce ~150 ms; responsive 120 Hz scrolling on supported displays. Report WebKit/terminal helper memory separately and total process-tree memory to avoid misleading numbers.

Measure Release builds on a documented Apple Silicon Mac with fixed OS, display, fixture set and tool versions. Record at least 20 launch/edit samples and p50/p95. Distinguish cold launch, warm launch and restored-workspace launch. Proposed input target: p95 ≤16 ms key-to-display for a 100 KB plain Markdown fixture; preview p95 ≤300 ms after the debounce for the standard fixture. Use a 10,000-file workspace to test bounded enumeration/search and a 1 MB document to test degradation. These budgets may need revision after P0, with recorded reasons. Never block typing while rendering or exporting.

### Distribution checks

Fresh Gatekeeper-enabled Mac: download DMG, mount, drag app to Applications, launch, open local/iCloud folder, optionally install CLI, export using advertised dependencies and remove the app. Verify signatures/notarization and test a signed update from the previous release, CLI relocation behavior and retained user documents. Test without Homebrew for all features advertised as bundled.

## 11. CLI, dependencies and DMG packaging

Build a Swift Argument Parser executable sharing export/configuration code with the GUI. Resolve GUI requests through Launch Services or a defined authenticated local channel; do not rely on a simplistic `open -a` script to implement flags or headless exporting.

```sh
starslash .
starslash paper.md
starslash --new-window ~/Documents/Research
starslash --preview paper.md
starslash --diff old.md new.md
starslash --terminal .
starslash export paper.md --format pdf --style academic
```

CLI accepts `--`, absolute/relative paths, documented exit codes and machine-readable diagnostics when requested. Headless export must work without launching WebKit/UI unless a specifically selected engine requires it. No network or AI access just to open a file.

Offer an optional user-owned PATH installation with clear uninstall instructions; check existing commands and never overwrite them silently. Prefer no administrator privilege for the normal setup. A short alias is opt-in and collision-checked.

Bundle baseline preview assets, themes/styles and, after license/signing review, appropriate Pandoc/rg binaries. Complex WeasyPrint/Python/Pango or TeX toolchains can be explicitly optional initially; the dependency panel discovers paths, shows versions and selects bundled/system versions. It must not silently install Homebrew or execute downloaded setup scripts. A no-Homebrew CSS PDF promise requires shipping and testing a self-contained licensed engine.

Create an ordinary `.app` with nested executables/frameworks/resources, then an `hdiutil` or reviewed create-dmg disk image containing the app and Applications link. A DMG is a delivery container; drag-and-drop copies the app, while CLI setup remains optional. Apple Silicon first; Intel/universal only after every embedded binary is validated on that architecture.

Public distribution: Developer ID signing, hardened runtime, minimal entitlements, correctly signed nested code, `notarytool` submission, ticket stapling and clean-Mac Gatekeeper tests. A paid Apple developer membership is normally needed for the public Developer ID/notarization workflow; local development and making a DMG are separate from that workflow. App-specific cloud entitlements require separate validation. [Apple notarization guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)

Automate build, checks, packaging, notarization and release through scripts and CI. Store signing secrets in restricted CI storage. Publish checksums, release notes, license notices and optional Sparkle 2 appcast with signed updates over HTTPS; stable/beta channels are separate. Do not disable library validation broadly to solve signing mistakes. [Sparkle documentation](https://sparkle-project.org/documentation/)

## 12. Security, licensing and risk register

Start as a directly distributed app without App Sandbox because user shell tools and arbitrary folders are core. This is separate from hardened runtime and gives the app substantial user-level filesystem access; implement explicit workspace trust rather than describing it as isolated.

| Risk | Mitigation/release gate |
|---|---|
| Untrusted project tasks, Pandoc defaults/Lua filters/templates | No automatic execution on open; show executable/arguments/cwd and require explicit trust/action; trust is revocable |
| Process injection and unintended writes | Argument arrays and absolute executable paths; validate options/resource/output roots; reserve shell strings for explicitly requested shell tasks |
| Preview scripts, CSS tracking, malicious SVG/HTML | Sanitize content; restrictive CSP; deny remote loads by default; allow only bundled renderer scripts; restrict custom-scheme file reads and symlink traversal |
| Native bridge abuse | Minimal typed WK script messages, revision/origin checks; no general shell or filesystem bridge |
| Terminal escape sequences/clipboard | Restrict clipboard writes such as OSC 52, confirm sensitive actions, validate link schemes; terminal output is untrusted |
| AI disclosure | External agents have their own permissions; display context contents, exclude secrets/ignored files by default; no automatic sending |
| Export engine resource/network access | Restricted staging/resource policy, time/output limits and cancellation; external engines may read files/network and need their own restrictions |
| Sync races or data loss | Coordinated compare-and-save, retained base/local/external versions, recovery and two-device tests |
| Binary supply chain | Reviewed pinned revisions/checksums, build provenance, SBOM, dependency update review and reproducible-build notes |
| Dependency/API abandonment | Adapters, pinned working release, documented rebuild process and budget for maintenance |

Maintain THIRD_PARTY_NOTICES and an SBOM covering binaries, transitive libraries, JavaScript, fonts, themes, dictionaries, CSL files and templates. License findings below are planning inputs, not blanket clearance for every release artifact.

- CodeEditSourceEditor: repository identifies an MIT-licensed native Tree-sitter editor. Review selected tag and dependencies. [Repository](https://github.com/CodeEditApp/CodeEditSourceEditor)
- swift-markdown: official Swift Markdown parser; inspect its Apache-2.0/Swift exception terms and bundled cmark components at the pinned revision. [Repository](https://github.com/swiftlang/swift-markdown)
- Ghostty/wrapper: inspect both upstream and wrapper licenses and actual XCFramework contents. Upstream resources can have different terms; MIT at the wrapper level does not relicense bundled assets. Audit shell-integration files in particular. [Ghostty](https://github.com/ghostty-org/ghostty) · [Wrapper](https://github.com/Lakr233/libghostty-spm)
- Pandoc is GPL, with its project copyright identifying GPL v2-or-later terms. Bundling requires the applicable notices and source-compliance approach. Calling a separate executable is not a substitute for redistribution review. Decide the app's own license separately after reviewing how components are combined. [Pandoc](https://pandoc.org/) · [Copyright](https://github.com/jgm/pandoc/blob/main/COPYRIGHT)
- WeasyPrint identifies BSD-3-Clause, but its full runtime includes separately licensed dependencies and dictionaries. Current stable documentation viewed on this date identifies version 70.0 with Python ≥3.10 and Pango ≥1.44; it is not a single dependency-free Swift package. [Runtime requirements](https://doc.courtbouillon.org/weasyprint/stable/first_steps.html) · [Project metadata](https://github.com/Kozea/WeasyPrint/blob/main/pyproject.toml)
- Sparkle 2 is the proposed updater; review its license, signing and binary integration. rg, Git, Mermaid, math rendering, parsers and fonts also need artifact-specific inventory before redistribution. System Git discovery must handle Macs without command-line tools installed.

Do not invent exact latest library versions from search snippets. At P0 freeze a tested dependency matrix: version/commit, supported OS/architecture, license, checksum, source/build origin and known vulnerabilities. Online existence checks here are not compile or compatibility tests.

## 13. Immediate next implementation steps

1. Initialize the native app/shared-core/CLI repository and fixture corpus; create dependency decision records.
2. Run the Ghostty/editor/export/iCloud spike before investing in the full interface.
3. Freeze the tested dependency matrix and document unresolved constraints.
4. Implement safe document ownership, recovery and external edits before expanding features.
5. Ship a personal alpha with measured performance and an installable DMG; progress through the acceptance gates above.
