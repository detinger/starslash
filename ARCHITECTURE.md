# Architecture

This describes the code as it exists during Phase 0 and how it maps onto the target architecture
in [PLAN.md §7](PLAN.md). Where a PLAN component does not exist yet it is marked *planned*.
Keep this file current when you move responsibilities between modules.

## Targets

| SwiftPM target | Kind | Depends on | Role |
|---|---|---|---|
| `StarSlashCore` | library | swift-markdown | Everything testable without UI: documents, file I/O, workspace listing, search, Markdown rendering and editing rules, export, paths, branding. |
| `StarSlashApp` | executable (GUI) | StarSlashCore | SwiftUI App lifecycle with AppKit views. Shipped as `Contents/MacOS/StarSlash`. |
| `starslash` | executable (CLI) | StarSlashCore, swift-argument-parser | Command-line front end sharing the core. Shipped as `Contents/Helpers/starslash`. |
| `StarSlashCoreTests` | tests | StarSlashCore | Unit tests (XCTest/Swift Testing). |

The app does **not** use SwiftPM resource bundles. Runtime resources (`Resources/Preview/**`,
`Resources/Styles/**`) are copied into `StarSlash.app/Contents/Resources/` by
`Scripts/build-app.sh` and located through `Bundle.main` (in a development build, the source
tree's copies).

## Module map (PLAN §7 → folders)

| PLAN §7 component | Folder / main types | State |
|---|---|---|
| SwiftUI/AppKit shell: windows, commands, explorer, tabs, panels | `Sources/StarSlashApp/App` (`StarSlashApp`, `WorkspaceModel`: tabs, previous-session restore, Open Recent, New File/Folder, New from Template (`DocumentTemplates` in core), Save As; `SnippetsView`: the Snippets view, `SnippetStore` (`snippets.json` beside settings.json; `Snippets` in core: VS Code's format and expansion); `Workbench`: Obsidianite's activity bar and rounded pane cards, the macOS skin's navigator bar, solid sidebar and edge-to-edge panes, pane headers (on top in Obsidianite, actions along the bottom in the macOS skin); `NativeChrome`: the macOS skin's toolbar, as Safari's (the sidebar's button by the window's buttons, `CommandCenter` in the middle opening the palette, Preview, Terminal, Arrange and Export as a group at the trailing end; `WindowEdgeProbe` reports where AppKit put them, so the title fits between them; `WorkbenchGeometry` keeps the sidebar at least as wide as its icon row and any buttons over it, through the layout's `minimumWidths`), title and edited mark; `WorkbenchView`: the panes at the frames the arrangement gives them, the dividers, arrange mode; `Arrangements`: saved arrangements, the panel's place, each workspace's last arrangement; `SettingsPage`: Settings as an editor tab (`EditorTab.settings`, one for the app, kept in the shown workspace's tabs), one `Form` of searchable sections (`SettingsSection`, filtered by `SettingsSearch`) from `GeneralSettings` (`SettingsView.swift`), `KeyboardSettings` and `AgentSettings`, in system fonts whatever the zoom; `AppSettings`: the settings in `settings.json` (`SettingsFile`/`SettingsCatalog` in core: only what differs from the defaults, unusable entries listed and kept, an unreadable file never overwritten; read again on activation and after an in-app save; migrated once from the earlier UserDefaults keys; `-editor.fontSize 18` on the command line applies without writing); `KeyBindingStore` + `KeyboardSettings`: shortcuts from `KeyCommand.catalog`/`KeyBindings` in core, read by the menus, the palette and the editor's own keys), `Sources/StarSlashApp/Explorer` (`ExplorerView`, `DirectoryCache`), `Sources/StarSlashCore/Workspace` (`FileNaming`, `FileOperations`: coordinated move/rename/copy, never replacing) | P0 spike: one main window |
| DocumentStore → DocumentSession → buffer/revision/undo/recovery | `Sources/StarSlashCore/Documents` (`DocumentSession`, `TextBuffer`, `TextFileCodec`, `RecoveryStore`) | P0; a separate DocumentStore type is *planned* (today `WorkspaceModel` holds the session list) |
| WorkspaceService → coordinated access + watchers + cloud availability | `Sources/StarSlashCore/Documents/CoordinatedFileIO.swift`, `Sources/StarSlashCore/Workspace` (`DirectoryLister`, `FSEventsWatcher`, `CloudStatus`) | P0 |
| EditorAdapter → native editor/highlighter | `Sources/StarSlashApp/Editor` (`EditorRegistry`/`SessionEditor`, `EditorView`, `MarkdownHighlighter`; `LineNumberGutter`: line numbers over the scroll view's left edge, from TextKit 2's layout fragments and core `LineStarts`), `Sources/StarSlashCore/Markdown` (`MarkdownBlockScanner`, `MarkdownListEditing`, `MarkdownFormatting`, `MarkdownTables`, `MarkdownLinks`, `MarkdownFootnotes`, `MarkdownSections`, `MarkdownSpelling`, `Citations`; app `BibliographyCache`) | P0: NSTextView/TextKit; CodeEditSourceEditor evaluation *planned* |
| PreviewService → parser + transforms → restricted WKWebView | `Sources/StarSlashCore/Markdown` (`MarkdownPreviewRenderer`, `MathProtector`, `FrontMatter`), `Sources/StarSlashApp/Preview` (`PreviewController`), `Resources/Preview` | P0. A `marp: true` note (`FrontMatter.isMarp`) goes to the page as Markdown (`StarSlashPreview.slides`), which renders it with the bundled marp-core into a shadow root ([0009](docs/decisions/0009-marp-slides.md); bundle built from `Scripts/preview-bundles/marp`); custom themes from each workspace folder's `.starslash/marp-themes` (`MarpThemes`, passed to the page with `setMarpThemes`); `SlideExporter` makes a deck's PDF from an unshown web view, a page per slide, and its HTML page (`slidesForHTML`, then `SlideDeckHTML` in `Sources/StarSlashCore/Markdown`: marp-core's runtime and `Resources/Preview/slides-viewer.*`, admitted by hash, local files embedded). The style cards (`StyleCards.swift` in App) show `StyleThumbnails`: a fixed sample rendered in an unshown preview page per style (same CSP and scheme handler, limited to the style's folder), WebKit's PDF of its top as the picture and the computed colours and fonts as a `StyleLook` (core) |
| Window arrangement | `Sources/StarSlashCore/Workspace/WorkbenchLayout.swift` (`WorkbenchNode`, `WorkbenchArrangement`, `NamedArrangement`), `Sources/StarSlashApp/App/WorkbenchView.swift`, `Arrangements.swift` | A tree of splits whose leaves are the four big panes (sidebar, editor, preview, panel), each once (`normalized()` repairs a stored tree). Core computes every shown pane's frame and the dividers (`frames(in:showing:gap:)`): the side holding the editor or the preview grows with the window and the other keeps its size in points (`fixedSize`), two growing sides share by `fraction`, and minimums hold. A hidden pane gives its room to the other side of its split. The app draws each pane at its frame in one `ZStack` (`.position`), so a pane keeps its place in the view tree wherever it is: the editor's text view, the one preview and terminal surfaces are never rebuilt by a move, and moves animate. The activity bar goes on the sidebar's side of the window, in one card with the sidebar when it spans the window's height at that edge (Obsidianite). The macOS skin has no activity bar: the workbench runs up under the title bar (its height measured from where the safe area starts, plus a point so no scroll view touches the bar and reaches up under it), a sidebar that spans the window's height runs from the window's top to its bottom, solid in the window's grey with its own hairline along the panes (as Xcode's navigator), the panes touch with hairlines, and the title and the status bar go beside the sidebar. Arrange mode draws the panes as cards instead (no AppKit views under the pointer). Drops are computed in core from the frames as they are (`WorkbenchNode.drop`): the middle third swaps, outer thirds dock beside, a band at the window's edge docks along it. Saved arrangements are one list in UserDefaults (`arrangements`, JSON); the current tree is `workbenchLayout` (made at first from the older keys); each workspace stores its last one in `workspaces.json`. ⌥⌘J re-docks the panel beside or below the editor and preview, keeping the sidebar's full height. |
| Viewer tabs (images, PDF, office files) | `Sources/StarSlashCore/Workspace/ViewerKind.swift`, `Sources/StarSlashApp/Viewer/FileViewer.swift` (`ViewerFile`, `FileViewerView`) | `ViewerKind` decides by extension: image, pdf or quickLook; SVG and HTML stay text, audio and video stay with their apps. A viewer is the third `EditorTab` kind (`.viewer`), in `tabOrder` and in either pane of the split. `WorkspaceModel.viewers` owns the `ViewerFile`s (URL, kind, workspace, and a `revision` that `filesChanged` bumps so the view reloads). Read-only: no session and no text, so nothing is saved or recovered. While one is active `activeSessionID` is nil and document commands are off; agents' `contextDocument` is the other pane's document, else the one active before. Kept in the store's `openDocuments`/`activeDocument` by path, like documents. A missing file is dropped and logged; an unavailable one (unmounted volume) is kept for the next launch. Images: `NSImageView` in an `NSScrollView` (magnification, a centring clip view, Fit or Actual Size). PDF: `PDFView`. Its link clicks go through `pdfViewWillClick`: web and mailto links open in the browser, file links go to `openLinkedFile` (the same rules as links in notes), anything else beeps. Office files: `QLPreviewView`, drawn out of process by Quick Look. Only system frameworks (AppKit, PDFKit, Quartz). |
| TerminalAdapter → Ghostty backend + shell/PTY ownership | `Sources/StarSlashApp/Terminal` (`TerminalPanel`) | Gate pending, see [0005](docs/decisions/0005-terminal.md); currently a labelled external-Ghostty fallback only |
| ExportService → immutable job spec → Process + staged assets | `Sources/StarSlashCore/Export` (`ExportRequest`, `PandocExporter`, `ProcessRunner`, `ExecutableLocator`, `StyleLibrary`: the built-in styles (`Resources/Styles`, ADR 0010) and the user's styles folder on top (`StyleFolder`), `DocxFooter`: the document's `footer:` in a Word file, `ExportSet`: the formats one Export writes and their files), `Sources/StarSlashApp/App/ExportPane.swift` (one request per ticked format, in turn), `ExportAgain.swift` (each document's last set) | P0 |
| Git (read-only status) | `Sources/StarSlashCore/Workspace/GitStatus.swift`, `Sources/StarSlashApp/Explorer/GitState.swift`, `SourceControlView.swift` | Explorer letters, the branch and the Source Control side bar (changed files; compare with the last commit through Local History); debounced refresh after FSEvents and activation; runs no repository-configured commands ([0007](docs/decisions/0007-git-status.md)) |
| Git writes | `Sources/StarSlashCore/Workspace/GitChanges.swift`, `GitMerge.swift`, `GitOperations.swift` (`GitBranches`, `GitTags`, `GitRemote`, `GitStash`, `GitHistory`, `GitIntegration`), `Sources/StarSlashApp/App/SourceControlActions.swift`, `MergeActions.swift`, `GitActions.swift`, `Sources/StarSlashApp/Explorer/GitSheets.swift` | Stage, commit and amend, merge, branches, tags, fetch/pull/push, stashes, history, cherry-pick and linear rebase, each on an explicit action. Every write goes through `GitRunner.change` (ADR 0008 arguments; hooks only when the repository is trusted; network commands also refuse `ext::`); programs named in the repository's own config (`GitRepositoryConfig`: `.git/config`, `config.worktree` and their includes; filters, merge drivers, signing, SSH command, credential helpers, `insteadOf`, `core.alternateRefsCommand`) refuse until it is trusted, as do hooks defined in config (`hook.*`, which `core.hooksPath` does not reach), a push to a repository on this Mac (its hooks would run) and Continue/Skip of an operation whose to-do list has `exec` lines (`plannedPrograms`). Status, and commands run with attributes off in an untrusted repository, get the repository's filters switched off (`withoutFilters`: `info/attributes` can select them whatever `--attr-source` says). Pushes name one branch (or tag) and destination, with `--no-follow-tags`, so the remote's refspecs, `mirror` and `push.followTags` play no part; stash actions check the stash's hash first. Amends only the commit amending started from, outside operations, when no remote-tracking branch contains it; tags are never moved or replaced, and none takes a branch's name; merge and rebase refuse a branch name Git would resolve to anything but that branch (`requireBranch`). Never forces, resets or prunes; operations that move the worktree require it clean and its documents saved. `GitOperation` reads what Git has in progress from the Git directory, for Source Control's banner (Continue, Skip, Abort). |
| Workspaces | `Sources/StarSlashCore/Workspace/WorkspaceState.swift`, `WorkspaceSwitcher.swift`, `Sources/StarSlashApp/App/WorkspaceModel.swift` (Workspaces section) | Several workspaces (folders, or one worktree each) with their own tabs, active document, split editor (`SplitPanes.swift`) and search; one shown at a time, switching touches no file, process or Git state; terminals belong to a workspace and only the shown one's are drawn; `workspaces.json` in Application Support, machine-local; switcher on ⌃⌘W (palette `~`) |
| Git worktrees | `Sources/StarSlashCore/Workspace/GitWorktrees.swift`, `GitWorktreeChanges.swift` | List worktrees and the repository's identity; create and remove them on explicit request with hooks off unless trusted, never forcing or pruning, and nothing in iCloud Drive ([0008](docs/decisions/0008-git-writes-and-repository-trust.md)) |
| Terminal profiles and agents | `Sources/StarSlashCore/Agents/TerminalProfiles.swift`, `Sources/StarSlashApp/Terminal/TerminalManager.swift`, `TerminalsSidebar.swift`, `StarSlashCore/Agents/AgentEvents.swift`, `AppSocket.swift`, `Sources/starslash/AgentEventCommand.swift` | Profiles (shell, Claude Code, Codex, custom) with every argument shell-quoted; programs found through the login shell's PATH; inferred agent states (running, wants attention from bell/OSC 9/777, exited); the manager ticks Ghostty while no surface is shown or the app is inactive so attention still arrives; Terminals view across workspaces. Split terminal: per workspace, a `SplitPanes<UUID>` of two of its terminals in `TerminalManager` (not persisted); splitting, unsplitting and focusing move views only, no process is signalled. Terminal tabs: a terminal in `TerminalManager.inEditor` is an editor tab (`EditorTab.terminal` in `WorkspaceModel.tabOrder`, beside `EditorTab.document`), left out of the panel's tabs and split; the editor's split is a `SplitPanes<EditorTab>`, and a terminal tab makes `activeSessionID` nil, so document commands are off; agents' `selection` and `status` use `contextDocument` instead (the other pane's document, else the one active before). Each workspace's active tab and split, terminals included, are kept in memory (`tabLayouts`) for switching back; the store keeps documents only. Moving between editor and panel moves the surface through `MovableViewContainer`/`ViewClaim`, as switching tabs does; `TerminalRecord.editor` brings it back as a stopped editor tab. Reported states: agents' hooks call `starslash agent-event`, which sends only the state over the app's owner-only Unix socket (`$TMPDIR/starslash-<pid>.sock`) with the terminal's own token (`AgentBridge`, `AppSocketServer`). The same socket carries commands from `starslash` in the app's terminals (`AppRequest`/`AppCommand`/`AppReply` in `AppRequests.swift`; `Sources/starslash/AppCommands.swift`; app side `TerminalCommands.swift`): open at a line, reveal, preview, diff (Local History against the last commit or a file), export as the app has the document, status, and for `starslash mcp` (`StarSlashCore/Agents/MCPServer.swift`, an MCP server on stdio whose tools become these commands) read (an open document's text, unsaved changes included), selection, and edit (one replacement in an open document, made in its editor as an undoable edit, `SessionEditor.replaceOnce`, found with `LiteralSearch` in linear time since it runs on the main thread; nothing written), and the app's settings and window (`AgentChanges.swift`: settings, changeSettings — checked against `SettingsCatalog` by the CLI and again in the app, all or none, `SettingsChange` in core — arrangements, applyArrangement, saveArrangement, showPanes; each change logged to Output and kept as an `AgentChange` that Undo Change in the palette or the banner atop Settings takes back; the window only while the terminal's workspace is on screen, and never a terminal panel that would start a shell). Each acts on the calling terminal's workspace; one for a workspace not on screen waits in `pendingTerminalCommands` until the user switches there. Connections are served concurrently (at most 8), so a long export does not hold up other terminals' events. |
| Search/KnowledgeService | `Sources/StarSlashCore/Search` (`FuzzyMatch`, `WorkspaceFiles`, `WorkspaceSearch`), `Sources/StarSlashApp/Palette` (`PaletteView`, `WorkspaceFileIndex`), `Sources/StarSlashApp/Search` (`SearchModel`, `SearchSidebar`) | Quick Open, command palette, go to line/heading and workspace text search, all by live scan (no persistent index); backlinks and the knowledge index are *planned* (P4) |
| Configuration/TrustService | — | *planned* (P1); `.starslash/` folder name is in `Branding` |
| Shared core ← GUI and CLI | `Sources/StarSlashCore`, `Sources/starslash` | P0 |
| Cross-cutting | `Sources/StarSlashCore/Support` (`Branding`, `AppPaths`, `Digest`, `ShellQuoting`) | P0 |

## Documents: ownership, revision, compare-and-save

The file-safety model is the core invariant of the product. Do not weaken it.

**One owner per document.** A `DocumentSession` (`@MainActor`, `@Observable`) owns a file's
identity (URL), text format (encoding, BOM, line endings via `TextFileCodec`), the buffer, the
revision counter, dirty state, undo manager and the *base*: the `DiskState` (SHA-256 digest, size,
modification date) of the bytes last read from or written to disk. Views never hold competing
copies of the text. The editor attaches its own `NSTextStorage` as the session's `TextBuffer`, so
the session and the editor share a single buffer rather than mirroring it on each keystroke.

**Revisions.** Every edit calls `noteEdited()`, which increments `revision`. The editor reports
its edits through `textDidChange`; a TextKit 2 text view sends none for undo and redo, so
`SessionEditor.observeUndo` reports those itself (from the undo manager's notifications and the
text storage's edits, once). `isDirty` is
`revision != savedRevision`. Revisions are also the token for asynchronous work: a preview or
export result is applied only if it was produced from the revision that is still current.

**Reads.** All reads go through `NSFileCoordinator` (`CoordinatedFileIO.read`), off the main actor.
A coordinated read of a cloud-only iCloud item also triggers its download.

**Compare-and-save.** `save()` snapshots the text and revision, then `CoordinatedFileIO.write`
performs, inside one coordinated write: re-read the disk, compare its digest with the expected
base, and only if they match write to a temporary file and atomically replace the original
(`FileManager.replaceItemAt`, preserving metadata). A nil base means "the file must not exist
yet". On mismatch it throws `FileIOError.conflict` with the current disk bytes; nothing is written.

**External changes.** An `NSFilePresenter` per session (events forwarded to the main actor),
FSEvents invalidation and app activation all funnel into `reconcileWithDisk()`:

| Buffer | Disk vs base | Result |
|---|---|---|
| clean | changed | reload from disk (new base; revision bumped) |
| dirty | changed | `externalConflict`: both versions retained, the external text saved to the recovery store; user chooses keep-local or use-disk (compare/merge UI is P1) |
| any | missing | `missingOnDisk`; the buffer is kept |
| any | unchanged | nothing |

"Keep local" adopts the external state as the new base so the next save is an explicit overwrite;
the external version remains in recovery. "Use disk" first saves the local text to recovery as
`discardedLocal`. **No path silently discards either version.**

**Recovery.** `RecoveryStore` writes JSON snapshots to
`~/Library/Application Support/StarSlash/Recovery/` (never inside a synced folder): the current
unsaved buffer (debounced ~2 s after edits), external versions seen during conflicts and discarded
local text, with bounded retention per document.

**State machine (PLAN §6).** Implemented today: ready (clean/dirty) → saving; external conflict;
missing on disk; error. Cloud states (cloud-only → downloading) come from `CloudStatus` in
`DirectoryLister` for the explorer; per-document download progress is P1. A successful local save
does not mean another Mac has received the file.

## Preview pipeline

```text
edit ──► PreviewController.textDidChange (main actor)
          │ debounce max(150 ms, last render time), cancel previous task;
          │ wait for a render still running (renders never overlap)
          ▼
        Task.detached: MarkdownPreviewRenderer.render(text)      (StarSlashCore, pure function)
          │  FrontMatter.split → MathProtector (replace $…$ / $$…$$ with placeholders)
          │  → swift-markdown Document → PreviewHTMLWalker (escaping HTML writer, data-line attrs)
          │  → restore math as <span class="math …"> with escaped TeX
          ▼
        back on main actor: drop if session/revision changed; otherwise update the WKWebView
        body and deliver outline + statistics (onRendered)
          ▼
        WKWebView (lazily created) loading Resources/Preview/preview.html from the app bundle:
          starslash://asset/…  bundled preview.css/preview.js and vendor/ (KaTeX, Mermaid)
          starslash://doc/…    the document's folder, for relative images (limited to allowedRoots)
          {{USER_STYLE}}       style.css of the selected mdx style
          KaTeX renders .math spans; Mermaid renders mermaid code blocks
```

Security rules: the HTML walker escapes text, code and attribute values and only allows relative,
`http(s)` and `mailto` link URLs (`javascript:`, `data:` etc. are dropped). Raw HTML written in the
Markdown source is currently passed through (CommonMark semantics) and is contained by the page's
Content-Security-Policy in `preview.html`: `default-src 'none'`, scripts only from
`starslash://asset` (so no inline scripts or event handlers), images/fonts only from the app's
scheme or `data:`, no network (`connect-src 'none'`), no frames, forms or workers. Local files are
served only through the custom scheme (`Branding.previewURLScheme`), limited to `allowedRoots`;
the scheme handler must not follow symlinks out of those roots. The JS ↔ native bridge, if any, is
minimal, typed and revision-checked; there is no general shell or file bridge.

The preview dialect is CommonMark/GFM plus `$`-math and Mermaid fences. It is **not** Pandoc:
footnotes, fenced divs, citations and Lua-filter behaviour appear only in export, or on demand in
View ▸ Preview with Pandoc: `PandocCheck` runs Pandoc (reader, `mdx.lua` filter and style
metadata as the HTML export, but `--math-method=katex`, no standalone page, no embedded
resources, no network) to an HTML fragment that uses the same `span.math`/`pre.mermaid` markup,
and `PreviewController.showPandocRendering` puts it into the same page until the next edit. Preview/export
differences are expected and documented in the fixture corpus, not hidden. See
[0004](docs/decisions/0004-preview-renderer.md).

## Editor

Each open document has its own `SessionEditor` (NSTextView, text storage, undo, selection), kept
across tab switches by `EditorRegistry`. The text storage *is* the session's buffer (see above).

**Split editor.** View ▸ Split Editor Right (⌘\\) shows two panes, each hosting one document's
`SessionEditor` through `EditorView`. Which tab each pane shows, and which pane has the focus, is
a `SplitPanes<DocumentSession.ID>` (core, `Workspace/SplitPanes.swift`) in `WorkspaceModel.editorSplit`;
the focused pane's document is always `activeSessionID`, so the preview, outline and status bar
follow the focus. A document shows in one pane at most: its one text view *is* its buffer, and a
second view would need a second text storage kept in step, a copy that invariant 2 rules out.
Choosing a tab the other pane shows focuses that pane instead; closing a pane's document ends the
split. Selection, top-line and focus callbacks from `EditorRegistry` name their session, and the
model ignores those of the pane without the focus. Each workspace stores its split (paths) in
`WorkspaceState.Workspace.split`, an optional field that older `workspaces.json` files lack.

**Moving a view between hosts.** An editor's scroll view and a terminal's surface view can move
between hosts (one pane to two, a pane to the other, the panel below to beside). SwiftUI may update
an outgoing host after its successor was made, which would take the view back into a host about
to be released. `ViewClaim` (Workbench.swift) settles it: the latest `MovableViewContainer` to
show a document or terminal holds its view, an older one leaves it alone, and a container
re-installs its view when it enters a window.

**Styling.** `MarkdownHighlighter` is the text storage's delegate. On every edit it rescans code
fences and front matter with `MarkdownBlockScanner` (one pass over UTF-16 units, ~1.4 ms for 1 MB),
shifts the previous regions by the edit and compares: if they agree, only the edited paragraphs
are restyled; otherwise also the blocks that appeared, vanished or changed extent. Never restyle
the whole document per key press (measurements in [docs/P0-STATUS.md](docs/P0-STATUS.md)).

**List editing.** Return, Tab and Shift-Tab (the default keys; see Editor keys) go through
`textView(_:doCommandBy:)`; the rules are pure functions in `MarkdownListEditing` (continue a
list or quote, renumber the ordered items below, end the list on an empty item, nest aligned with
the parent's text as Pandoc requires).
They are skipped inside fenced code (the highlighter's regions), while an input method has marked
text, and with a selection. Each change is one undo step.

**Inline formatting.** The Format menu's toggles are pure functions in `MarkdownFormatting` that
return one edit and the selection after it; `MarkdownTextView.apply` makes it as one undo step.
A marker counts as present by its run of characters, so italic `*` inside `***both***` is found
and `**bold**` is not mistaken for italic. Pasting a URL over a one-line selection
(`MarkdownFormatting.pasteLink`) links it instead, except in fenced code and during Paste and
Match Style.

**Line commands.** `MarkdownLineEditing` works on the lines a selection touches: moving them
(⌥↑/⌥↓ by default, caught in `MarkdownTextView.keyDown` so other text fields keep the macOS meaning),
toggling task boxes, `<!-- -->` comments and heading levels. Each returns one edit and the
selection after it, like the inline toggles.

**Tables.** Format ▸ Format Table pads pipe tables with `MarkdownTables` (whitespace only; `|`
inside code spans or escaped never splits a cell; wide characters count two columns). The caret
stays in its cell; outside a table, every table in the document is formatted. Tab and Shift-Tab
in a table (`MarkdownTables.moveToCell`, tried before list nesting) format it and select the
next or previous cell, adding a row after the last; a table already formatted is not edited, so
moving costs no undo step.

**Editor keys.** The keys above are `EditorAction`s in `KeyCommand.catalog` (core; Settings ▸
Keyboard ▸ Editor) and are read from `KeyBindingStore` on every key press, through
`EditorRegistry.keyBindings`, so a change applies at once. Chords with ⌘, ⌃ or ⌥ (and F-keys) are
matched in `MarkdownTextView.keyDown`, read by `KeyChord(keyCode:characters:unmodified:modifiers:)`
as the recorder reads them. Return, Tab and Shift-Tab are not matched there: they arrive as
`insertNewline:` / `insertTab:` / `insertBacktab:` in `textView(_:doCommandBy:)`, after the input
method and the completion list had them, and are mapped back to their keys. Either way
`KeyBindings.editorActions(for:)` lists the actions to try, a table's before a list's (actions for
different places may share a key without clashing); the first that applies takes the key and
makes its one undo step, and when none does the text view handles the key as usual (a key turned
off or moved away is then plain NSTextView behaviour). A chord that a menu command also has gives
no actions: the main menu sees the key before `keyDown` and keeps it even while its item is
disabled, so one press never runs both, and Settings warns. `KeyCommand.accepts` keeps keys that
type (no ⌘, ⌃ or ⌥) from every command, except an editor action's own default (Return, Tab,
Shift-Tab); the recorder and `KeyBindings.decode` both apply it.

**Link completion.** `MarkdownTextView` narrows NSTextView's native completion
(`rangeForUserCompletion`) to a link destination being typed and opens it after `](`;
`SessionEditor` answers with files from the Quick Open index (`MarkdownLinks.completions`, fuzzy,
relative to the document) or heading anchors from the outline. Other completions are unchanged.
The files are prepared once per document and file-index generation (`MarkdownLinks.FileCompletions`:
relative paths, match candidates, the empty-query order), and the last answer is kept because
the text view asks more than once per keystroke. After `](notes.md#` the text view first awaits
`prepareLinkCompletions`, which reads that document's anchors off the main actor
(`LinkedAnchors.anchors(of:)`, the cache Problems uses) unless its tab is open, and opens the list
only if the caret is still there; the completion call itself reads only the cache
(`LinkedAnchors.cachedAnchors(of:)`) or the open tab's outline, never the disk.

**Go to Heading in Workspace.** The palette's `#` mode (⌘T) ranks the headings of every Markdown
file in the Quick Open index (`FuzzyMatch` on titles, off the main actor). Each file's outline comes
from `LinkedAnchors.outline(of:)`, the same per-file cache as link checks and completion (rendered
once per modification date; files not downloaded from iCloud are skipped), or from an open tab's
outline, so unsaved headings are found.

**Citation completion.** `@` where Pandoc reads a citation (`Citations.keyContext`) opens the same
native list with the keys of the document's bibliography: the files the front matter's
`bibliography:` names, relative to the document's folder as Pandoc resolves them (no `~`), and
the front matter's `references:`. `Citations` reads BibTeX/BibLaTeX, CSL JSON and CSL YAML
(key, authors, year, title only); `BibliographyCache` (app) loads files off the main actor,
answers from its cache, and checks a file's modification date again when asked after a few
seconds. Each list line is "key  authors year · title"; `MarkdownTextView.insertCompletion`
inserts only the key. The prepared list (`Citations.Completions`) is built when the document
renders or a bibliography loads: at once for up to 1,000 entries, off the main actor for more
(20,000 entries: about 160 ms to prepare and under 20 ms per keystroke in a release build);
until it is ready, keys that start with what was typed are offered.

**Citation styles.** Format ▸ Citation Style lists Zotero's CSL styles (`CitationStyles.list`, off
the main actor at launch and on activation: the `<title>` from each file's first 16 KB; dependent
styles left out). Choosing one plans the `csl:` value (`CitationStyles.plan`: a path relative to
the document when the style is in or under its folder, else a copy next to it), copies it
coordinated (`CitationStyles.copy`: an identical file is reused, a different one is never replaced,
the copy gets a free name) off the main actor, and sets the value with `FrontMatter.setting`
(one edit of the front matter block, removing `citation-style:` too) through the editor, as one
undo step. Pandoc reads metadata values as Markdown, so the value is written with Markdown escapes
(`o\'brien.csl`, `a\-\-b.csl`, `Dr\. Who.csl`) inside YAML quotes, and `FrontMatter.list(for:)`
undoes both; two spaces in a row cannot be written (Pandoc reads one). A `---` block without
fields or a colon is a table to Pandoc, not front matter: a new block goes above it. Front matter
in another YAML form (indented, `? key`) is left unchanged. The old value goes with the comment
and blank lines inside it; its comments are kept.

**Citations in the Outline.** The preview render (off the main actor) also returns the
document's citations (`Citations.uses`: `@key` where Pandoc reads one, i.e. the `@` is not
right after a letter, digit, `.` or `\` (`Citations.citationStart`, shared with completion, the
highlighter and spelling); outside front matter, fenced and indented code, math, HTML comments
and tags, link destinations, reference definitions and autolinks; not right after closing
emphasis; and not an example list label (`(@good)`), checked case by case against Pandoc 3.14's
JSON in `CitationsTests.usesAgreeWithPandoc`). Indented code (`PandocBlocks`) is found the way Pandoc's blocks
make it: relative to the content column of the open list item (a tab after the marker reaching
the next multiple of 4) or footnote (4 columns in), and inside `>` quotes, where a paragraph goes
on over `>`, headings and rules, a line after a quote's line is more of the quote without its
indentation, and a definition (`:`) follows its term at its own level; closed fences inside
quotes and deep in list items are code too. A randomised comparison with Pandoc over mixes of
those (LF and CRLF) found no difference, except for rare definitions inside a note's run-on
paragraph, setext headings over indented code, and backticks across lines (a code span to
Pandoc). Code spans are blanked out, like fenced code, before display math, HTML comments and
`<pre>` are matched. The Outline's References section
groups them by key and looks each up in `WorkspaceModel.bibliography(for:)` (cached per
bibliography files and `BibliographyCache.generation`, which is observable, so the section
updates when a file finishes loading). Properties shows `FrontMatter.properties`. ⌘-click on a
key (`Citations.key(at:in:)`) opens the bibliography file at the entry's line.

**Problems.** `DocumentProblems.check` (core) finds links and images to missing files, `#anchor`
links to no heading (an attribute such as `{#fig:a}` or a citeproc `#ref-key` counts as an
anchor; for `other.md#anchor`, `LinkedAnchors` reads and renders that document off the main
actor, cached by modification date, and skips files not downloaded from iCloud), identifiers
given twice by attributes (outside code, math and comments), footnote
references without a note, notes nothing refers to and labels defined twice; none of them in
code, indented code included (`PandocBlocks.lines`, the block pre-pass the citation scan uses:
indented code inside list items and block quotes is found by Pandoc's rules).
`WorkspaceModel.checkProblems` runs it off the main actor (file existence is I/O; a cloud-only
file's `.name.icloud` placeholder counts) after each preview render and on file system events,
cancelling the previous check. `DocumentProblems.citations` adds the keys
`DocumentBibliography.lacks` (nothing while a bibliography loads or is in a format not read
here). The Outline's Problems section and the status bar count read `problems(for:)`.

**Copy as Rich Text.** `MarkdownToRichText` runs Pandoc (Markdown → HTML5 fragment, MathML,
`--citeproc` when the front matter names a bibliography) on the selection with the document's
front matter put before it, cwd = the document's folder; local image sources become absolute
`file:` URLs and nothing is embedded or fetched. The app adds RTF through AppKit's HTML import
after replacing MathML with its TeX annotation and removing remote images (the import would
download them).

**Spelling.** `SessionEditor` implements `textView(_:shouldSetSpellingState:range:)`: a
misspelling in fenced code, or one `MarkdownSpelling.isExempt` places in non-prose Markdown
(code spans, URLs, citation keys, math, HTML, attributes, front matter keys and settings), is
not marked. Per call it scans only the misspelled word's line.

**Sections.** `MarkdownSections.move` finds ATX headings in the current text (not the
outline of the last render, which may lag behind typing), takes the section at the caret (to
the next heading of the same or a higher level) and swaps it with its sibling as one edit,
keeping a blank line before each heading as Pandoc requires.

**Footnotes.** `MarkdownFootnotes` finds `[^label]` references and `[^label]:` definitions
(outside fenced code and front matter). Insert Footnote is one edit from the caret to the end
of the paragraph (reference, unchanged text, `\n\n[^n]: `), so it undoes in one step; ⌘-click
selects the counterpart marker in the same text view.

**Following links.** ⌘-click in `MarkdownTextView` and Go ▸ Open Link at Caret find the link at
a position with `MarkdownLinks.destination(at:in:)` (inline, reference, definition, autolink, bare
URL; footnotes and citations are not links) and resolve it with `MarkdownLinks.target(of:from:)`:
only http, https, mailto and file schemes. `WorkspaceModel.openLinkedFile`, shared with the
preview, opens Markdown in a tab (a `#fragment` is looked up in the target's outline) and hands
other files to their default app only when `FileOpening.isSafeToOpen` says opening cannot run
anything (judged by a symbolic link's target); apps, scripts, installers, executables, web pages
and folders are revealed in Finder instead.

**Paste as Markdown.** `RichTextToMarkdown` runs Pandoc on the clipboard's HTML (or RTF) from a
staging folder, writing Pandoc Markdown without raw HTML, divs/spans, attributes or `smart`
(typographic characters stay as they are), with pipe tables. Nothing is fetched.

**Paste and drop.** `MarkdownTextView` (the NSTextView subclass) prefers file URLs, then text,
then image data, and asks `SessionEditor` for the Markdown to insert (`MarkdownLinks`: relative
paths, `<…>` destinations for names with spaces). Attachment files are written off the main
actor with "must not exist" compare-and-write; the link goes in first, and the preview re-applies
its HTML once the file exists.

**Local history.** File ▸ Local History… lists the document's `RecoveryStore` snapshots and
diffs each against the current text with `LineDiff` (Myers on lines after trimming the common
start and end; gives up past 4,000 edits rather than use much memory), then
`LineDiff.highlightingWords` pairs each run of removed lines with the added lines after it and
marks the changed words (Myers again, on word, space and punctuation tokens; skipped when a pair
shares under a third of its words), since a paragraph of prose is one line. The list also has
the saved file when the buffer differs from it (a coordinated read off the main actor), the
last Git commit, and files added with Compare with File…. Restoring keeps the current text as a
snapshot first, then replaces the buffer as one undoable edit.

## Search

- **Quick Open (⌘P) and the command palette (⇧⌘P).** `WorkspaceFileIndex` lists the workspace
  folders off the main actor (`WorkspaceFiles.list`: bounded, cancellable, skips hidden and ignored
  folders and package contents, maps iCloud placeholders) and is invalidated by FSEvents.
  `FuzzyMatch` ranks with an fzy-style scorer (case- and diacritic-insensitive, bonuses for path
  boundaries and the file name).
- **Workspace search (⇧⌘F).** `WorkspaceSearch.stream` reads text files off the main actor and
  streams results in batches, with literal/whole-word/regex options and limits on matches, file
  size and file count. Cloud-only files are skipped, not downloaded. There is no index: each search
  scans the files. Open documents with unsaved changes are searched as the editor has them.
- **Backlinks (Outline ▸ Linked From).** `Backlinks.scan` lists Markdown files off the main
  actor, reads only those that mention the document's name, and keeps the links
  (`MarkdownLinks.occurrences`: inline links, images and definitions outside code) that resolve
  to the document; paths compare case- and normalization-insensitively, as APFS does. No index;
  the scan runs while the Outline sidebar is shown and again when the document changes.
- **Replace (⇧⌘H).** `WorkspaceReplace` matches again at replace time, on the current text, never
  by the search's offsets. Open documents are replaced in their buffers (one undo step, left
  unsaved). Other files: coordinated read, then a copy to the recovery store (`beforeReplace`),
  then compare-and-write against what was read, keeping encoding, BOM and line endings; a file
  that would not re-encode byte for byte (mixed line endings) is left alone. Undo Replace writes
  the originals back only to files still exactly as the replace left them.
- **Link updates after moves.** When the explorer moves or renames items, `LinkUpdates.affected`
  finds Markdown files whose links no longer lead where they did: links into the moved items, and
  relative links in moved documents (read relative to where the document was). `rewrite` keeps
  each destination's style (`<…>`, percent-encoding, `./`, absolute, `#fragment`, title) and
  skips code and `file:` URLs. After a confirmation, the files are rewritten through the same
  path as Replace (buffers for open documents, `WorkspaceReplace.rewriteFile` on disk) and can be
  undone the same way.

## Export pipeline

```text
ExportRequest (immutable: source URL, optional buffer snapshot, format, style, engine,
               output URL, overwrite flag, overrides, timeout)
  ▼
PandocExporter.prepare
  - locate pandoc (+ xelatex/lualatex for PDF) via ExecutableLocator
    (Contents/Helpers, $PATH, /opt/homebrew/bin, /usr/local/bin, /Library/TeX/texbin, ...)
  - refuse an existing destination unless overwrite was chosen explicitly
  - read the source (coordinated) or use the buffer snapshot
  - resolve the style (StyleLibrary: the user's folder, then the built-in styles); its Lua
    filters are its folder's mdx.lua (else the built-in one), then the app's starslash.lua
  - write the snapshot into a fresh local staging directory (never in iCloud/Dropbox)
  - build an argument array; cwd = the document's folder so relative images resolve;
    `--citeproc` (after the Lua filter) when the front matter names a bibliography or has
    `references:` (Citations.usesCiteproc), since Pandoc otherwise leaves [@key] as text;
    refused when csl/bibliography/citation-abbreviations is a web address (citeproc would
    download it; Citations.remoteResources, the first front matter block only)
  ▼
PandocExporter.run → with --citeproc, first `pandoc -t json` (body dropped by a Lua filter) on the
                     staged copy (fetches nothing): refused when the metadata Pandoc sees (all
                     blocks, full YAML, stringified as Pandoc does) names a web address for
                     csl/citation-style/bibliography/citation-abbreviations, when a dependent
                     style (or default.csl, also when csl is not text) has a parent that is not
                     local (file name from the href as written; data: URIs percent-decoded
                     first, as Pandoc does), or when either cannot be read (CiteprocResources)
                   → ProcessRunner (posix_spawn with an argument array, own process group,
                     explicit cwd/env, stdin=/dev/null, concurrent stdout/stderr drain, timeout;
                     cancellation terminates the whole group, e.g. pandoc → xelatex)
  ▼
post-process (DOCX page background, as mdx does) → copy next to the destination → rename
(atomic replace) → remove staging directory
```

`PreparedExport.displayCommand` is a shell-quoted command for display and copying only; execution
never goes through a shell. The same code serves the GUI and `starslash export`. PDF uses LaTeX;
see [0003](docs/decisions/0003-pdf-engine-and-mdx-styles.md).

## Threading rules

- UI state and `DocumentSession` are `@MainActor`. Mutate them only on the main actor.
- File I/O, coordination, parsing/rendering, directory listing and process I/O run off the main
  actor (`Task.detached` or nonisolated async functions), with cancellation.
- Never block the main thread on `NSFileCoordinator`, `Process.waitUntilExit`, pipes or network.
- Results from background work carry the revision (or session ID) they were computed for and are
  dropped if stale.
- Callback-based APIs (`NSFilePresenter`, FSEvents, pipe readability handlers) hop to the main
  actor explicitly; types bridging them are `Sendable` with explicit locking, and every
  `@unchecked Sendable` has a comment saying why it is safe.
- Swift 6 language mode with complete strict concurrency; do not silence diagnostics with
  `nonisolated(unsafe)` or `@preconcurrency` without a written justification.
- Do not mirror the whole document through SwiftUI state on each keystroke.

## Configuration and paths

- `Branding` holds every name-dependent identifier (product name, CLI name, bundle id, support
  folder, project folder `.starslash`, URL scheme). Nothing else may hard-code them; the build
  script reads them from `Branding.swift`.
- `AppPaths` holds machine-local locations: Application Support (recovery, later history and
  indexes) and the export staging directory in the temporary directory.
- Portable settings, workspace trust and the `.starslash/` project folder are P1 work.

## Packaging

`Scripts/build-app.sh` builds with SwiftPM and assembles the bundle by script; there is no Xcode
project ([0002](docs/decisions/0002-build-toolchain.md)). Nested code (the CLI helper) is signed
before the app; both use the hardened runtime. No entitlements are needed today (no sandbox; the
WebKit JIT runs in WebKit's own processes). Releases are signed with a Developer ID and notarized
(`Scripts/notarize.sh`, used by `release.sh` and `make-dmg.sh --notarize`; tickets stapled).
