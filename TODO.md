# TODO

Work that is planned but not scheduled. Phases refer to [PLAN.md](PLAN.md) §9; what has been
verified is tracked in [docs/P0-STATUS.md](docs/P0-STATUS.md), not here.

## Features

### Sharing the app with others (asked 2026-12-10)

For now StarSlash is a personal app: `build/StarSlash.app` runs on another Mac (Apple silicon,
macOS 15+; from 0.1.1 signed with a Developer ID and notarized, so it opens without Open
Anyway), but its exports rely on things only this Mac has. What a document export uses today:

| Needed for | What | Where it comes from now |
|---|---|---|
| PDF, DOCX, HTML of a document; a deck's handout | Pandoc | Homebrew (`brew install pandoc`), found on PATH |
| PDF of a document | XeLaTeX or LuaLaTeX, with fontspec, array, caption, colortbl, etoolbox, fancyhdr, float, geometry, lastpage, longtable, ragged2e, tcolorbox, titlesec | BasicTeX or MacTeX |
| Every document export; deck themes from styles | The styles: `styles/`, `mdx.lua`, `template.html` | Built into the app since 2026-12-10 (`Resources/Styles`); the user's own in their styles folder |
| SVG images in PDF and DOCX | `rsvg-convert` | Homebrew `librsvg` (`mdx.lua` looks for it) |
| Mermaid diagrams in PDF and DOCX | `mmdc` (mermaid-cli: Node and a browser) | Homebrew or npm; without it the diagram stays code, with a warning |

Not needed: editing, the preview (KaTeX, Mermaid, Marp are in the app), decks' slides as PDF and
HTML (the web view), Git, the terminal (Ghostty is in the app).

- [x] Styles in the app, without the personal ones, done 2026-12-10 (ADR 0010): the nine
      general styles, `mdx.lua` and `template.html` in `Resources/Styles`, made by
      `Scripts/import-styles.sh` (leaves out `course`; fails if "FIPU" is left anywhere). The
      footer is the document's `footer:` (empty without one): `\mdxfooter` in style.tex,
      `--mdx-footer` in style.css, `{{footer}}` in reference.docx, set by the app's
      `starslash.lua` and, for Word, after Pandoc. Checked with the command-line tool on latte:
      PDF, HTML and DOCX with and without `footer:` (Croatian letters, `&`, Markdown in it).
- [x] A styles folder of the user's own, done 2026-12-10: Application Support's `Styles` unless
      Settings ▸ Export chooses another (`export.stylesFolder`, read by the command-line tool too);
      a style there replaces a built-in one of the same name. Only the built-in styles by default:
      `~/dotfiles/mdx` is used once it is chosen there (the user's call). An mdx library or a
      folder of style folders. The style cards and Settings say where styles come from and show
      both folders in Finder.
- [x] Say what is missing and how to get it, done 2026-12-10 (`ToolInstall` in core,
      `ExportTools.swift`): the Export pane checks when it appears and when the app comes back to
      the front, and names what the ticked formats need and this Mac lacks (Pandoc, the PDF
      engine, the LaTeX packages the styles load; mermaid-cli and rsvg-convert only when the
      document has a Mermaid block or an SVG image), each with its command (`brew install
      pandoc`, `brew install --cask basictex`, `sudo tlmgr update --self && sudo tlmgr install …`,
      `brew install librsvg`, `brew install mermaid-cli`), a Copy button, and brew.sh when
      Homebrew is missing too. A failed export does the same for a missing program or LaTeX
      package (from LaTeX's log), and so do mdx.lua's warnings; `starslash doctor` prints the
      commands. Nothing is installed by the app. Checked in the app with the debug switch
      `STARSLASH_DEBUG_MISSING_TOOLS`; by hand: a Mac without Pandoc or LaTeX.
- [x] Releases on GitHub, done 2026-12-10 (ADR 0012): `Scripts/release.sh VERSION` builds,
      makes and signs the disk image and publishes release `vVERSION` (disk image, `.sha256`,
      `.sig`, install steps in its text); the README links to the latest one and has Install,
      Updates and Uninstall, with the Open Anyway step.
- [x] Updates in the app, done 2026-12-10 (ADR 0012): a daily check of the latest release
      (Settings ▸ Updates, StarSlash ▸ Check for Updates…), **Update to …** in the status bar,
      download, Ed25519 signature check against `Branding.updatePublicKey` (key in the
      developer's keychain, `Scripts/update-signing.sh`), the same bundle identifier and version,
      `codesign --verify`, and the swap when the app quits (**Restart to Update** reopens it).
      Checked end to end with test copies (0.0.8 → 0.0.9 from a local feed; a wrongly signed
      image refused). Not yet checked: a real release from GitHub (the repository is private,
      so the API answers "not found" until it is public).
- [x] StarSlash ▸ Install Command Line Tool…, done 2026-12-10: `~/.local/bin/starslash` from
      the app, the PATH line for `~/.zprofile` when the shell doesn't look there.
- [x] Bundle identifier `io.github.detinger.starslash`, done 2026-12-10 (ADR 0011), with the
      earlier defaults copied once.
- [x] A Developer ID signature and notarization, done 2026-12-14 (0.1.1 on): `release.sh`
      signs with the keychain's "Developer ID Application" certificate, `notarize.sh` has Apple
      notarize the app and `make-dmg.sh --notarize` the disk image (both stapled), and
      Gatekeeper's check runs before publishing. Tried with a 0.0.1 build: both accepted
      ("Notarized Developer ID"); so was 0.1.1. The updater checks the signature's validity,
      identifier and version, not who signed.
- [ ] Later, to decide: a universal build (Intel Macs); Pandoc in the app
      (GPL-2.0-or-later, shipped beside the app's own code with its licence and source; about
      290 MB, 50–60 MB zipped); PDF without LaTeX through the web view and the style's
      `style.css` when no LaTeX is installed (LaTeX stays when it is).

#### By hand: releases and going public

- [x] The other Mac follows the squashed history, done 2026-12-10:
      `git fetch && git reset --hard origin/main`, after checking it had nothing unpushed. Any
      other clone made before 2026-12-10 needs the same.
- [ ] A copy of the update signing key in the password manager: `Scripts/update-signing.sh
      export` prints it. It is secret: it signs the updates every installed copy accepts, and
      without it they can't take updates any more (README ▸ Releasing).
- [ ] To publish releases from the other Mac too: there, `Scripts/update-signing.sh import` and
      paste the key; `Scripts/update-signing.sh public-key` must then print
      `Branding.updatePublicKey` (`DHJTGF…`). And `gh auth login` there, the Developer ID
      certificate (export it here from Keychain Access as a `.p12`, import it there) and
      `xcrun notarytool store-credentials starslash-notary` (README ▸ Releasing).
- [ ] Install 0.1.1 from the [release page](https://github.com/detinger/starslash/releases/latest)
      as a colleague would: download, drag to Applications, open (no Open Anyway). Then
      make StarSlash the app for `.md` files again (Finder ▸ Get Info ▸ Open with ▸ Change All):
      the bundle identifier changed.
- [ ] Before making the repository public:
      - Old commits: the history was squashed on 2026-12-10, but GitHub keeps the earlier
        commits reachable by their hash. Delete the repository on GitHub and push this one to a
        new one of the same name (then publish the release again with `Scripts/release.sh`), or
        ask GitHub Support to remove the unreachable commits.
      - The commit email: commits show `git config user.email`. To hide it, use GitHub's noreply
        address (GitHub ▸ Settings ▸ Emails) before further commits, and rewrite the existing ones.
      - A licence: there is none yet, so the code is all rights reserved.
- [ ] After making it public: StarSlash ▸ Check for Updates… in 0.1.1 says it is up to date
      (while private, GitHub answers "not found"), the README's release badge shows the version,
      and the next release (`Scripts/release.sh 0.1.2`) is offered in the status bar of an
      installed 0.1.1 and installs.

### Git worktrees and persistent agent workspaces

Spec: [docs/specs/WORKTREE-SPEC.md](docs/specs/WORKTREE-SPEC.md). One repository, several worktree
workspaces, each with its own editor state and terminal sessions; switching a workspace changes
what is shown, never the Git checkout or a process's lifetime. Delivery in the spec's stages 0–7
(P0: audit, worktree registry and lifecycle, per-workspace editor state, persistent terminals,
file watching and recovery; P1: agent profiles and dashboard; P2: sessions that survive quitting).

Before stage 1, from what is in the repository today:

- [x] Stage 0 audit ([WORKTREE-PLAN.md](docs/specs/WORKTREE-PLAN.md)): how `WorkspaceModel`, `DocumentSession`, the terminal tabs (Ghostty surfaces,
      `SessionReaper`) and `GitStatus` would split per workspace. In particular whether a Ghostty
      surface (which owns its PTY and process) can be detached from its view and reattached
      without restarting the shell (spec §6; docs/decisions/0005-terminal.md).
- [x] Decision record ([ADR 0008](docs/decisions/0008-git-writes-and-repository-trust.md), adopted): the spec needs Git writes (`worktree add/remove`, staging, commit), and
      [ADR 0007](docs/decisions/0007-git-status.md) makes Git read-only and switches off what a
      repository's config can run. Commit and checkout run the repository's hooks, so writing
      needs a per-repository trust step (AGENTS.md invariant 5).
- [x] Shortcuts: quick switcher on ⌃⌘W (⇧⌘W is the macOS convention for Close Window). ⌘J, ⇧⌘J,
      ⌥⌘N and ⌥⌘←/→ are free. Register them through the keybindings below once that exists.
- [x] Worktrees in iCloud-synced folders: no repository data in iCloud Drive; no worktree actions
      for a repository there, and worktrees are never created there (ADR 0008, point 6).

Progress: stage 1a (read-only worktree discovery, `GitWorktrees`) and stage 1b (create and remove
worktrees in core, with the ADR 0008 checks) and stage 2 (workspaces with their own tabs and search,
`workspaces.json`, ⌃⌘W switcher) done, with New Worktree… (⌥⌘N) / Remove Worktree… and repository
trust in the UI, and stage 3 (terminals per workspace; hidden ones are not drawn). To try by hand:
⌃⌘W, creating and removing a worktree through the dialogs, typing in a terminal after switching back.
Stage 4 (watching every workspace and the shared Git directories, missing worktrees, terminals
restored as stopped tabs) done too: the P0 stages of the spec are in. Stage 5 (P1) done: terminal
profiles (Shell, Claude Code, Codex, custom commands), launching one from New Worktree…, agents'
bells and notifications marked as "wants attention" even in hidden workspaces (Dock bounce in the
background), and the Terminals view of every workspace's terminals; states are inferred. To try
by hand: a real Claude Code or Codex session. Stage 6 has begun: stage and commit in Source
Control (with trust asked for when a repository needs it), and Merge “branch” into… with conflict
handling, the terminal panel beside the editor (⌥⌘J), and the switching measurements (about
7 ms with five worktrees and ten terminals). Cherry-pick (from History, into this branch or
another worktree's) and linear rebase (with what is replayed and published said first; Continue,
Skip and Abort in Source Control) done 2026-12-09. Split layouts are in too: the split editor (⌘\\, per
workspace and kept in `workspaces.json`; a document shows in one pane at a time, invariant 2) and
two terminals side by side (⇧⌘\\, below or beside the editor; not kept across launches). Checked
in the app through the DebugSnapshot hooks (split, focus, restore, panel below and beside); to try
by hand: clicking into panes, typing, dragging the dividers, the shortcuts, the macOS skin, and
switching workspaces with splits. That completes stage 6; next, stage 7.

### Layout

- [x] Terminals as editor tabs, done 2026-12-09: a terminal can be a tab among the documents
      (Move to Editor Area / Move to Panel in its tab's menu, View ▸ Move Terminal, the palette;
      Settings ▸ General ▸ Layout ▸ New terminals), in either pane of the split editor beside a
      document, reached by ⌃Tab, closed by ⌘W. Its view moves; the shell, its programs and its
      output stay (checked: 40 lines written in the panel were in the editor tab, same process).
      Kept across launches as a stopped editor tab after the documents (`TerminalRecord.editor`).
      Checked in the app through `STARSLASH_SNAPSHOT_TERMINAL_TABS` (move both ways, new tab,
      split with a document, close, next, restore, start in place). By hand: clicking between a
      terminal pane and a document pane, typing, dragging tabs (not supported yet), the macOS skin.
- [ ] A modular layout (proposed 2026-12-09, to decide): four places (left sidebar, right
      sidebar, panel, editor) and the views that can go in them (Explorer, Outline, Search, Source
      Control, Terminals, Problems, Properties, Backlinks, Preview, Output, each terminal); each
      view's menu gets Move to ▸ …, the View menu shows and hides each, and the ⌘1–⌘4 layouts
      become saved arrangements (plus the user's own). Dragging between places later. Terminal
      tabs above are its first part.
- [ ] Reordering tabs by dragging (documents and terminals).
- [x] A handle to resize the editor and the preview, done 2026-12-09 (`ResizableSplit`, also
      between the split editor's panes): a 9-pt strip to grab instead of HSplitView's 1-pt line,
      the resize pointer, a grip in the accent colour while the pointer is on it or dragging,
      double-click to go back to the first ratio, the ratios kept across launches, VoiceOver
      adjustable. Checked in the app (single and split editor, a stored ratio, the grip's two
      states); dragging, by hand.
- [x] Arranging the workspace (asked 2026-12-09; done 2026-12-09). View ▸ Arrange Workspace
      (⌃⌘A, the palette, Settings) turns the four big panes (sidebar, editor, preview, panel) into
      wiggling cards (still with Reduce Motion on): drag one onto another's middle to swap, onto its
      edge to put it beside, near the window's edge to run along it; a placeholder shows where it
      lands; the eye shows or hides a pane; Undo, Save…, Done/Esc. Every move is also in the
      card's context menu and VoiceOver actions. `WorkbenchLayout.swift` (core, unit-tested: tree,
      frames, dividers, drops, repair, Codable), `WorkbenchView.swift`, `Arrangements.swift`.
      The preview is now a pane of its own (it was inside the editor card), and any divider
      resizes (double-click: standard size). Saved arrangements are one app-wide list; ⌘1–⌘4 are
      the first four (Writing, Research, Publishing, Agent to start, made from the window as it
      was); Settings ▸ General ▸ Arrangements renames, orders, updates, deletes and restores them.
      Each workspace comes back as it was last arranged (the panel only where it has terminals, so
      no shell starts by itself; never at launch). Checked by snapshots: the standard window, arrange
      mode, docking and swapping, Undo, the sidebar on the right with the activity bar following,
      a sidebar below the editor (activity bar on its own), ⌘4, two workspaces with their own
      arrangements and a terminal kept running across switches. **To try by hand**: dragging
      cards and dividers, the wiggle, ⌘Z in arrange mode, the macOS skin.
- [x] The macOS look laid out as a Mac app of macOS 26 (asked 2026-12-14: "super native, to
      look like something Apple would build"; Obsidianite unchanged), done 2026-12-14. No visible
      title bar: the workbench runs up under it, the sidebar is solid in the window's grey, flush
      with the window's edges and up under its buttons as Xcode's navigator (asked 2026-12-14:
      "solid, very much like Xcode does it", not floating), the title is the document's name ("— Edited", the close button's dot) and
      its folder. The sidebar's views are a row of icons along its top (no activity bar), each
      view's actions a bar along its bottom (the Explorer's: one + menu, Collapse All), workspace
      folders fold as Mac sidebar sections, folders in the accent colour, headings as written.
      The toolbar as Safari's (asked 2026-12-14, after trying the buttons in the sidebar's top
      row: "only the open left side pane should be there"): the sidebar's button alone by the
      window's buttons, a command center in the middle as Safari's address field and VS Code's
      (the workspace's name; a click opens Go to File, ⌘P), and Preview, Terminal, Arrange and
      Export as one group at the top right, each shown or hidden in Settings ▸ Appearance ▸
      Toolbar (`appearance.toolbar…`; asked 2026-12-14); Settings is ⌘,. The sidebar is never narrower than
      its row of icons at full size ("so that all the icons are always visible"), nor than the
      buttons over a sidebar on the right.
      Editor, preview and panel edge to edge with hairlines; tabs from the second on; a quieter
      status bar under the editor's side (UTF-8 and LF not shown). Checked by snapshots (light,
      dark, Outline, Search, Snippets, Terminals, Preview Style, panel, no sidebar, arrange mode;
      Obsidianite compared pixel by pixel with before). **To look at by hand**: the vibrant sidebar
      headings (snapshots don't draw them), the toolbar buttons' glass, where
      the title starts beside the sidebar button, dragging the window by the title bar.
- [x] The app's own Git glyph (Source Control's icon) wherever Git is shown: the branch in the
      status bar, Source Control, Terminals, Worktrees, the branch sheets and the palette, in
      both looks (asked 2026-12-14: "it should be used everywhere for git"); no generic branch
      symbol left.
- [x] Light, Dark or Auto for the macOS look: Settings ▸ General ▸ Appearance, beside Look
      (`appearance.mode`; asked 2026-12-14). Obsidianite stays dark.
- [x] Release 0.1.1, done 2026-12-14: the first release, signed with a Developer ID and
      notarized, with the macOS look and the fix of its crash at launch (f22e630). 0.1.0 (ad hoc,
      the crash) was removed with its tag, at the user's wish: 0.1.1 is the first.
- [ ] Arranging, not done yet:
      - With the split editor, the preview's share is the editor card's one share (it was 2/3
        for two panes before); a remembered share per editor layout would bring that back.
      - Move to ▸ in each pane's own menu outside arrange mode (today only in arrange mode).
      - Sidebar views as panes of their own (Outline beside Explorer), as the modular layout
        above plans.

### Viewing other files

- [x] A read-only viewer tab for the files that end up in documents (asked 2026-12-09; done
      2026-12-09). `ViewerKind`, `Viewer/FileViewer.swift`; `EditorTab.viewer` beside documents
      and terminals. Images (fit, actual size, pinch zoom; pixel and file size), PDF with PDFKit
      (pages, text selection; links go through the same rules as links in notes), and Word,
      PowerPoint, Excel, Keynote, Pages, Numbers and RTF through Quick Look. Opened by a click in
      the Explorer, a link, Quick Open or `starslash <file>`; reloads when the file changes in an
      open folder; in the split editor; restored after a restart. Open With Default App stays in
      the Explorer's menu and the viewer's bar. Checked by snapshots: a PNG, a 52-page PDF (tab,
      page count, fit to width) and a DOCX. The snapshots cannot capture PDFKit's page drawing, so
      **to try by hand**: PDF pages drawing, scrolling, text selection and a link in a PDF.
- [ ] Viewer, not done yet:
      - PDF find (⌘F in a PDF tab) and a thumbnails sidebar.
      - HTML (exports included) in a web view as untrusted as the preview: no scripts, nothing
        from the network.
      - SVG drawn as an image (today it opens as text, which stays the default).
      - Drag an image from the Explorer into a note to insert `![](relative/path)` (today: the
        tab's Copy Relative Link).
      - `.docx` through Pandoc into the preview, with a way to turn it into a Markdown note.

### Settings and saving (asked 2026-12-09)

- [x] Undo and redo reach the document (fixed 2026-12-10). A TextKit 2 text view undoes and
      redoes without sending `textDidChange` (a TextKit 1 view sends it; checked with a bare
      NSTextView, the Edit menu's `undo:` included), so since the editor moved to TextKit 2 an
      undo changed the editor's text while the document did not hear of it: no preview, not
      Edited, not autosaved, and closing kept the text from before the undo. `SessionEditor`
      now watches the session's undo manager and the text storage and reports an undo or redo
      that changed the text as an edit (once: not when the text view reported it). Checked in
      the app: type, undo (revision moved, Edited, autosaved, the preview followed), and an
      app-made edit (a deck's theme) undone. Found while checking deck themes.
- [x] Autosave on by default, and no save dialog with it (done 2026-12-09). It saves 1.5 s
      after typing stops, when the app goes to the background, and on Close Tab and Quit instead
      of asking (`savesWithoutAsking`). Still asks: an agent's `edit_document` the user has not
      typed after (`unseenAgentEdits`), and a file in conflict with the disk; a failed save keeps
      the tab or the app open. The setting stays off for whoever turned it off. Checked in the app:
      type and Close Tab (saved, closed, no dialog), type and quit within 1.5 s (saved, quit in
      4 s, no recovery copy left). Found on the way: a quit called from inside a main-queue
      block can never finish its saves (the debug quit now goes through a run-loop timer).
- [x] Settings as an editor tab again (done 2026-12-09), as before bff72fc (which moved it to
      the macOS Settings window because the page's text followed the zoom and its controls did
      not): `EditorTab.settings`, one for the app (⌘, opens it after the active tab, or shows
      it; from another workspace it moves to the shown one); one scrolling page, General,
      Keyboard Shortcuts, Agents, with a search that keeps the matching sections (names, keys,
      descriptions; commands and their keys) and links that jump to each part. System fonts
      and control sizes, a readable column in a wide editor. The Settings window is gone; the
      palette has Settings and Keyboard Shortcuts. Not reopened at the next launch. Checked in
      the app: ⌘, from the app menu, the jump to Keyboard Shortcuts, a search.
- [x] `settings.json` (done 2026-12-09): the settings as a file the user can edit, beside
      `keybindings.json` in Application Support, holding only what differs from the defaults,
      flat VS Code-style keys (`editor.fontSize`). A bad entry is listed (Settings ▸ General,
      Output) and its default applies; it stays in the file. Half-typed JSON keeps the settings
      as they were and is never written over; a file with comments is read but not rewritten.
      Read again on activation and when saved in the app; Settings, the zoom keys and
      the palette write it; an open tab of it follows. The UserDefaults keys are migrated once
      (and left for older builds). Checked in the app: migration, a file with bad entries,
      editing it in a tab (invalid while typing, then fixed and saved), zoom rewriting it with
      the unknown entries kept. JSON, not YAML: Foundation reads it; YAML would need a
      third-party library and an ADR.
- [x] Agents configure the app over MCP (done 2026-12-10): `starslash mcp` gained `get_settings`
      (each setting with what it does, what it takes, its default and value, and the style and
      theme names there are), `change_settings` (all or none; checked by the CLI with
      `SettingsChange` and again in the app, which also refuses a style or theme that does not
      exist and a settings.json it cannot write), `list_arrangements`, `apply_arrangement`,
      `save_arrangement` and `show_panes` ("set me up for slides"). Every change is logged to
      Output and the status bar and kept as an `AgentChange`; Undo Change (palette, or the
      banner atop Settings) takes back the last, up to 20. The window changes only while the
      terminal's workspace is on screen and not while arranging; a terminal panel that would
      start a shell stays closed. Never open to agents: what runs programs or decides trust
      (repository trust and hooks, terminal profiles' commands, Settings ▸ Agents): none is a
      setting. Request version 5. Unit-tested in core; checked in the app with a script playing
      the client in an app terminal (each tool, the refusals, settings.json, the banner, and
      four undos back to the start).
- [x] Live mode in the editor, phase 1 (asked 2026-12-09, done 2026-12-10; PLAN.md P6 "inline
      live editing"): write and see the result in the editor itself, no preview needed, as in
      Obsidian's Live Preview. Off to start: `editor.liveMode` in settings.json, Settings ▸
      Editor, View ▸ Live Editing, a button in the activity bar (lit while on; the user preferred
      it to a Source/Live switch in the breadcrumb) and the palette (`view.liveMode`, bindable,
      no default key); every editor follows it.
      **The text is never changed**: live mode only draws the same characters differently, so
      undo, saving, Autosave, agents' edits, diffs, search and copy all work on the Markdown as
      it is (one owner of the text). The editor is TextKit 2, so markup is hidden with
      attributes (`MarkdownHighlighter`'s live rules: a 0.01 pt font and a clear colour collapse
      it), not a layout-manager delegate; `LiveDecorationView`, a view over the text, draws what
      takes the place of the markup kept as blank room. The caret's line, and every line of a
      selection, shows its source (`reveal`), so typing is ordinary editing and the caret never
      sits in hidden text; only the lines the caret leaves and enters are restyled.
      Done: headings without `#`, bold, italic, strikethrough, highlight and inline code without
      their markers, links and wiki links showing only their text (⌘-click follows, as before),
      list bullets as • (wrapped items hang under their text), task boxes as check boxes that
      toggle with a click (an ordinary edit, undoable as Check/Uncheck Task; done tasks struck
      through), quotes with a bar instead of `>`, rules as a line, fenced code with its fences
      dimmed. Checked in the debug app (snapshots, both looks; a key script with a new `click`
      step: toggle, undo, the caret revealing its line; switching on and off).
      Not done: front matter folded to one line (it shows as in source mode); IME and VoiceOver
      not checked by hand (the characters are all still there, so VoiceOver reads the Markdown).
- [x] Live mode **removed** (asked 2026-12-14: "i dont like the live editing feature, i would
      remove it"): the setting, View ▸ Live Editing, its toolbar and activity-bar buttons, the
      palette command, `view.liveMode`, `LiveDecorationView` and the highlighter's live rules. A
      settings.json that still has `editor.liveMode` is read without an issue and the next write
      drops it (`SettingsCatalog.retired`). Phase 2 is not planned. The editor is source mode only;
      the preview shows the result. (Phase 1 is in the history before this, if it is ever wanted
      back.)
- [x] A table's last column right-aligned only for numbers (done 2026-12-09), in the preview as
      in the library's mdx.lua (PDF, DOCX, HTML; dotfiles 42fac16): the styles' CSS
      right-aligns every last column, so a column of text gets `text-align:left` on its cells
      (`NumberColumn` in core: a digit, no word of four letters, at most 24 characters; empty
      cells and dashes decide nothing). Asked after a DOCX whose prose column read right.
- [x] Line numbers in the editor (done 2026-12-09), off to start: `editor.lineNumbers` in
      settings.json, a switch in Settings ▸ Editor, View ▸ Show Line Numbers and the palette
      (`view.lineNumbers`, bindable, no default key). One number per line of the file (core
      `LineStarts`: `\n`, `\r\n`, `\r`; unit-tested), at its first line's baseline, none on a
      wrapped continuation, the empty last line numbered, the caret's line brighter. Drawn by
      `LineNumberGutter`, a view over the scroll view's left edge: the editor is TextKit 2, whose
      text layers cover what the text view draws itself, and asking it for `layoutManager` would
      switch it to TextKit 1. The left margin grows only when the numbers need more than it has.
- [x] Preview styles as cards (done 2026-12-09): each style is a card with its own rendering of
      one fixed sample (a title, a paragraph with a link, code, a table, then a heading, a quote
      and a list), made in an unshown preview page (`StyleThumbnails`: the preview's CSP and
      scheme handler, the style's folder only), WebKit's PDF of the top 480×300 so it stays sharp,
      made again when style.css changes or, for the default look, the skin or Light/Dark does.
      Under it the name, swatches (page, text, headings, links, title rule, code, table head) and
      the fonts as the page will show them; colours and fonts come from `getComputedStyle`
      (`StyleLook` in core, unit-tested), so CSS variables count and no CSS is parsed in Swift.
      In the Preview Style sidebar (one column, scrolled to the chosen card), Settings ▸ Preview
      (a grid, instead of the Style popup) and the Export pane (small cards, two to a row: the
      style used when none is picked first, then those that can write every ticked format; the
      Export button and results stay pinned under the choices). The Export pane's style and the
      preview's are tied both ways (asked 2026-12-14): a card picked there sets the preview's
      style (the first card, the one it resolves to), as a Preview Style pick sets the export's.
- [x] Export formats as tick boxes (done 2026-12-09): PDF, Word (DOCX) and HTML as check boxes
      instead of the Format popup, PDF ticked to start, the last one never unticked
      (`ExportSet` in core, unit-tested; kept as `export.formats`). Several ticked: one Export
      writes each in turn, beside the document with its own extension (Choose… picks a folder
      and a base name); files that would be replaced are asked about once, together, and only
      those are replaced; each result is listed with Open and Show in Finder; a failed format
      does not stop the others. Export Again repeats the whole set (`export.lastSetsByDocument`,
      read from the earlier single entry once). The Style popup starts on the preview's style
      and follows it (asked 2026-12-09), when that style can write every ticked format. Checked
      in the app: the pane with two formats and the preview's style, Export Again writing HTML
      and DOCX. Not run by hand yet: the pane's own Export with the replace question.

### Agents using the app (required)

Claude Code and Codex must be able to work with StarSlash, not only run inside its terminal.
The running app listens on a local Unix socket (in the user's own folder, owner-only permissions,
a per-launch token; never a TCP port), and the `starslash` CLI is the only client. Three layers,
in this order:

- [x] **Agent status events.** Done 2026-12-09: Settings ▸ Agents, `AgentEvents.swift`,
      `AgentEventSocket.swift`, `starslash agent-event`; tokens are per terminal rather than per
      launch. To try by hand: a real Claude Code and Codex session with the lines added. `starslash agent-event` (waiting for input, waiting for approval,
      working, done, failed) called from Claude Code hooks (Notification, Stop, UserPromptSubmit)
      and Codex's `notify` program. The Terminals view shows reported states, labelled as reported,
      and keeps the inferred ones (bell, process) as a fallback. Terminals started by the app carry
      their workspace and terminal IDs in the environment, so an event lands on the right row.
      Settings shows the lines to add to each agent's config; the app never edits an agent's
      configuration itself. Event text is not shown in notifications (spec §7).
- [x] **CLI talks to the running app.** Done 2026-12-09: `starslash file:line`, `reveal`,
      `preview`, `diff`, `export --app`, `status` from an app terminal, over the agent-event
      socket (`AppRequests.swift`, `TerminalCommands.swift`). Acts on the calling terminal's
      workspace; a hidden workspace's requests wait until the user switches there. Checked in the
      running app (debug build, a script in an app terminal).
- [x] **MCP server (`starslash mcp`, stdio), read tools.** Done 2026-12-09: `MCPServer.swift`
      (JSON-RPC 2.0 over lines; protocol versions 2025-06-18, 2025-03-26, 2024-11-05), a thin
      client of the same socket with the terminal's token. Tools: `workspace_status`,
      `read_document` (the editor's text, unsaved changes included; open documents only),
      `get_selection`, `open_in_editor`. Checked in the running app with a script playing the
      client in an app terminal (unsaved text and a selection made by the key script). To try by
      hand: a real Claude Code and Codex session (whether each passes `STARSLASH_SOCKET` and
      `STARSLASH_TERMINAL_TOKEN` to the servers it starts).
      Also done: `workspace_status` and `starslash status` list the shown workspace's
      repositories (branch, upstream, ahead/behind, changed files, operation) and their
      worktrees (checked in the app with a linked worktree).
      Also done: `edit_document` ("propose an edit"): one replacement (the old text must occur
      exactly once) in a document open in the terminal's workspace, made in its editor as one
      undoable edit named after the agent; the document is unsaved, nothing is written (Autosave
      waits for the user's next edit or save), the user's selection stays. Checked in the app:
      the edit, the refusals (ambiguous, not found, not open), Undo, the selection, Autosave.
- [ ] **MCP, next:** Pandoc rendering. Decided 2026-12-09: an agent's edit does not wait for
      approval; it applies at once as one undoable, unsaved edit.

Rules: local only, no network listener; requests from agents are untrusted input; destructive
actions (removing a worktree, Git writes, overwriting files) still go through the app's own
confirmation (ADR 0008); agents never get repository trust; nothing is registered in an agent's
configuration without the user doing it. Not planned: driving the UI by accessibility scripting,
or a remote connector.

### Keybindings in Settings

Done (first version): Settings ▸ Keyboard, `KeyBindings`/`KeyCommand.catalog` in core, `keybindings.json`.
Done: the keys the editor handles itself (⌥↑/⌥↓ move lines, Return in lists and quotes, Tab/⇧Tab
in lists and tables) are `EditorAction`s in the catalog (Settings ▸ Keyboard ▸ Editor): moved to
a chord, turned off (the key then types as usual) or reset; a chord a menu command also has stays
the menu's. Checked in the debug app with `STARSLASH_DEBUG_KEYS` (synthesized key presses against
a test `keybindings.json`), but with the app inactive, so the menu's part of the key path was
replayed by hand rather than through NSApplication.
The zoom commands' keys are also caught by a local event monitor (`installZoomShortcuts`, so a
terminal does not take ⌘+ and ⌘−); it follows their bindings (`KeyChord.isPressed`: `+`/`=` and
`-`/`_` with or without Shift), so a rebound or removed zoom key no longer zooms. Unit-tested;
not tried in the app (zooming there writes the user's zoom setting).
Open: the recorder (and the editor keys, and rebinding zoom) have not been tried by hand with a
real keyboard yet.

<details><summary>Original note</summary>


Settings ▸ Keyboard: every command (menus and palette) with its shortcut; click to record a new
one, warnings for conflicts with the app's own and macOS's reserved shortcuts (⌘Q, ⌘H, ⇧⌘W …),
reset one or all. Today the ~45 shortcuts are fixed in code (`.keyboardShortcut` in
StarSlashApp.swift and others), so the first step is one registry of commands and default keys that
the menus and the palette read. PLAN §6 counts keybindings as portable settings: store them in a
file that can live in a user-chosen synced folder, not only in UserDefaults. Best done before the
worktree stages add their shortcuts.

</details>

### Full Git integration (PLAN P4)

Commit, push, pull, branches, stash, history, conflicts. Rough estimate: basic set 3–5 weeks,
VS Code-level 2–3 months. Shares the decision record and trust step above with the worktree
work; do them together.

- [x] Basic set, done 2026-12-09 (`GitOperations.swift`, `GitActions.swift`, `GitSheets.swift`):
      branches (switch, track a remote branch, create, rename, delete, merge into current),
      fetch, pull (fast-forward only, or merging/rebasing on request), push and publish (never
      forced), ahead/behind, stashes (save with message and optionally new files, apply, pop,
      drop), history of the repository and of a file (across renames) with word-level changes,
      cherry-pick, linear rebase, Continue/Skip/Abort. Tested against a bare local remote; to try
      by hand: pull and push over SSH and HTTPS with real credentials (prompts are off; an SSH key
      needs the agent, HTTPS the Keychain credential helper).
- [x] Amend Last Commit… (the repository's ⋯ menu): the last message goes into the message
      field, and the button amends with what is staged, or changes only the message. A commit
      that a remote branch already has is refused (it could only be pushed by force); hooks and
      signing follow trust as for any commit. The amend is tied to the commit it started from (an
      agent's commit made meanwhile is not reworded) and refused during an operation; other
      branches and tags that have the commit are named first, and it asks when the branch's
      upstream has no remote-tracking branch here (single-branch clones), since whether the
      commit is pushed is then unknown.
- [x] Tags: New Tag Here…, Push Tag and Delete Tag… in History (annotated with a message,
      lightweight without). Never moved or replaced, here or on a remote, and never with a
      branch's name (merge and rebase also refuse a branch name that Git would take for a tag,
      a ref such as `refs/stash`, or a local branch shadowing a remote one: ADR 0008 point 14); pushing follows the branch push's trust rules and sends only that tag. Tested against a local bare remote, not yet by hand over SSH/HTTPS.
- [ ] Later: discard changes (to Local History first), staging hunks, managing
      remotes, blame, interactive rebase, rebasing a branch that has merges.

### Snippets (asked 2026-12-10)

- [x] A Snippets view in the activity bar, done 2026-12-10: Markdown snippets inserted at the
      cursor (one undo step, the line's indentation, the selection inside, the first placeholder
      selected), added, edited, duplicated and deleted in the app, kept in `snippets.json` beside
      `settings.json` in VS Code's format (`Snippets` in core: tabstops, placeholders, choices,
      escapes, `TM_*` and `CURRENT_*` variables). Starter snippets: front matter for a book, a
      note and a Marp deck, a slide, Mermaid, a table, Python and other code, math, a figure, a
      task list; written only with the first change, and restorable. Checked in the app through
      the debug hook: wrapping a selection, an indented insert, undo reaching the document, the
      editor sheet, deleting, saving and restoring (the file each time).
- [ ] Typing a snippet's prefix and Tab to insert it, and Tab moving to the next placeholder
      (`$2`, `$3`). Today the first placeholder is selected and the rest are plain text.

### Marp slides

Preview `marp: true` notes as slides with a bundled, pinned marp-core in the preview web view
(about 1–2 weeks); PDF through the web view; PPTX/PNG through an optional `marp-cli` (Node and
Chrome), like Pandoc. Some built-in Marp themes load web fonts, which the preview's CSP blocks.

- [x] Preview, done 2026-12-09 ([ADR 0009](docs/decisions/0009-marp-slides.md), proposed):
      marp-core 4.4.0 bundled by `Scripts/fetch-preview-assets.sh` from a lockfile, loaded only
      for decks, slides in a shadow root, scroll sync by slide, the WebKit SVG polyfill applied on
      render/resize/zoom instead of every frame, web fonts and twemoji left out. Checked in the app
      (gaia and uncover themes, `size: 4:3`, pagination, lead class, MathJax and KaTeX math,
      highlighting, fitted heading, inline and `![bg right]` images, zoom 1 and 1.8, split editor).
      To try by hand: typing in a long deck, scrolling both ways, the `default` theme.
- [x] PDF of a deck, done 2026-12-09 (File ▸ Export Slides as PDF…, `SlideExporter`): an
      unshown web view with the preview's page, WebKit's vector PDF of each slide's rectangle,
      pages scaled to 96 dpi (960×540 pt for 16:9, 720×540 for 4:3). Checked through the debug
      hook (pages, sizes, selectable text, background image, MathJax and KaTeX); the save panel
      itself, by hand.
- [x] Custom themes, done 2026-12-09: `.css` files in a workspace folder's
      `.starslash/marp-themes/` (`MarpThemes`), for the preview and the PDF. Checked in the app
      (a `theme: brand` deck: colours in the preview and in the PDF, its remote `@import` dropped
      without a CSP report). A theme file changed on disk re-renders the deck shown (checked in the
      app). Found on the way: file events in a workspace reached through a symbolic link (/tmp)
      were not seen as inside it (FSEvents reports /private/tmp); roots now match by real path too.
      Also done 2026-12-10: the themes a folder's `.vscode/settings.json` lists for VS Code's Marp
      extension (`markdown.marp.themes`, JSON with comments): files inside the folder only, no URL.
      Checked in the app with a copy of a fipu-UPP deck (`theme: fipu-modern`): themed with the
      setting, Marp's default without it. fipu-ITM and fipu-MIS got the same settings file.
- [x] Slides as HTML, done 2026-12-09 (File ▸ Export Slides as HTML…, `SlideExporter.html`,
      `SlideDeckHTML`): one page for a browser with marp-core's markup and its own browser runtime
      (fitted headings, code scaled to fit, Safari's scaling fix), a small viewer (arrows, Page
      Up/Down, Space, Home/End, F for full screen, swipe, a bar while the pointer moves, `#3` in
      the address), the deck's local images and fonts embedded as data URLs, a CSP that admits
      only its two scripts by hash and nothing from the network. Speaker notes are left out.
      Checked through the debug hook, then in headless Chrome and in WebKit (gaia, `![bg right]`,
      MathJax, a fitted heading, highlighted code, a custom theme, `lang`, a title with `&` and
      quotes, an image outside the deck's folder: left as written and reported). By hand: the
      save panel, Safari's and Chrome's full screen, a presentation remote.
- [x] Deck themes from the style library, a theme picker, the Export pane for decks and a
      starter deck (asked 2026-12-10, done the same day; ADR 0009). Every library style with a
      `docx.json` is a theme of its name (`MarpStyleThemes`), built on Marp's default theme with
      the style's colours, fonts and rules. Preview Style shows Deck Theme for a deck: each theme
      as its first slide of a sample deck; choosing one writes `theme:` (one undo step). The
      Export pane for a deck: Slides as PDF, Slides as HTML, Handout (Word) (`MarpHandout`: no
      slide breaks, Marp's keys or image keywords; the theme's style when it is a library
      style), the theme cards, and Export Again doing the same. File ▸ New Slide Deck… and the
      palette (`MarpStarter`). Checked in the app on a scratch copy of a FIPU folder: the cards
      (fipu-modern, the nine library styles, Marp's three), latte in the preview, nord picked and
      undone, all three exports (5 pages at 13.33 × 7.5 in, the HTML with latte's colours, the
      handout with latte's page colour and the slides' headings as its sections).
- [ ] Presenter view (notes, next slide, timer). Decided 2026-12-09: no `marp-cli` and no PPTX;
      PDF and HTML are the exports that matter for decks.

## Phase 0 follow-ups

- [ ] PreviewBench: its off-screen page counts as hidden and WebKit throttles its timers, so its
      Mermaid timings are invalid (Spikes/PreviewBench). Make the page visible to WebKit, then
      decide whether to keep the contained Mermaid stage in `preview.js`.
- [ ] Full PreviewBench run (≥20 samples) after d696ca6's preview throttling.
- [x] Look at the new left-pane Preview Style and Export views in the running app: seen
      2026-12-09 (debug snapshots). Both work; the window toolbar is empty. At a zoom above 1 the
      Export pane's labels grow with the zoom but its native popups and buttons do not, so they
      look small beside them. Done 2026-12-09: the left pane follows the zoom throughout. Native
      controls take the nearest control size, popups their items' zoomed font, and rows in the
      sidebar lists set their font on each text and icon (the sidebar list style ignores a font
      set on a row or on the list, which left file names, outline, Source Control and Preview
      Style rows at the system size).
