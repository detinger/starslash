<p align="center">
  <img src="StarSlash-icon.png" width="128" height="128" alt="StarSlash app icon">
</p>

<h1 align="center">StarSlash</h1>

<p align="center">
  <b>A personal, highly opinionated Markdown editor for macOS, built for my own workflow.</b><br>
  Plain Markdown files in ordinary folders: no vault, no database, no account.
</p>

<p align="center">
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-arm64-555555">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
  <img alt="Status: Phase 0, early releases" src="https://img.shields.io/badge/status-phase%200%20%C2%B7%20early%20releases-orange">
  <a href="https://github.com/detinger/starslash/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/detinger/starslash?label=release"></a>
  <img alt="Coded with Claude" src="https://img.shields.io/badge/coded%20with-Claude-D97757?logo=claude&logoColor=white">
</p>

<p align="center">
  <a href="https://github.com/detinger/starslash/releases/latest"><b>Download the latest release</b></a>
  ·
  <a href="#install">How to install</a>
</p>

<p align="center">
  <img src="docs/images/screenshot.png" width="900" alt="StarSlash: explorer, Markdown source and live preview with math, a Mermaid diagram and a table">
</p>

## Why StarSlash

StarSlash is a personal project: a **highly opinionated** Markdown editor, built around one
person's way of working. It doesn't try to be everything to everyone.

My writing used to live in too many places: Obsidian for notes, Apple Notes for quick ones, VS
Code with a stack of plugins for anything technical, Marp for slides, Homebrew tools and my own
dotfiles to glue it all together, and Typora before any of that. Each was good at something;
none fit the whole job. StarSlash is the editor I wanted instead: small, fast and native, ready
to write in the moment a folder opens, with the things I reach for every day built in.

Opinionated means:

- **Features exist because I use them**, and work the way I work: Pandoc export with my own
  styles, Marp slides, VS Code keys, a terminal for coding agents.
- **The defaults are mine**: the dark Obsidianite look, autosave on, Markdown as the only
  format that matters.
- **It's shared as it is**, in case it's useful to someone else. It may well not suit your
  workflow, and that's fine.

**What's next:** more of the same. The plan is to keep bringing my everyday workflows into the
app, one at a time, as I need them, so fewer of them need another tool. What's queued up is in
[TODO.md](TODO.md).

**Coded with Claude.** StarSlash is built with Claude, Anthropic's AI model, in Claude Code. I
decide what it should do and how it should feel, and test what comes out; Claude writes the
code, the tests and this documentation.

## Key features

- **Your folders, your files.** Open any folder (local, iCloud Drive, Dropbox) and edit the
  Markdown in it. Nothing is imported, converted or locked into a library.
- **A native editor.** List and task continuation, pipe tables that format themselves, moving
  lines and whole sections, footnotes, spell checking that skips code, links and math.
- **Live preview.** CommonMark/GFM with KaTeX math and Mermaid diagrams, offline; or the
  document rendered once with Pandoc; Marp decks (`marp: true`) as slides.
- **Pandoc export.** PDF, DOCX and HTML (any of them in one go) with your own styles, citations
  from your bibliography, and Export Again with one key.
- **Find your way.** Fuzzy file and heading search, workspace-wide search and replace (undoable),
  links that update when files move, and earlier versions kept on this Mac (before a replace,
  discarded edits, conflicts) to compare and restore.
- **Git worktrees as workspaces.** Each worktree gets its own tabs, search and terminals; switch
  with ⌃⌘W, create and remove worktrees from the app, Git status in the sidebar.
- **Embedded Ghostty terminal.** Terminals per workspace that keep running in the background,
  profiles for Claude Code, Codex and your own commands, and a Terminals view that shows which
  agent wants your attention. Claude Code and Codex can report their state (working, needs
  input or approval, done) through their own hooks. Themes and fonts can be imported from your Ghostty settings.
- **Rich text in and out.** Paste from web pages or Word as Markdown, copy as rich text for
  Mail or Pages.
- **Keyboard first.** A command palette, VS Code-style shortcuts, every shortcut rebindable.
- **A command-line tool.** `starslash` opens files and folders in the app and exports without it.

## Install

**[Download the latest StarSlash](https://github.com/detinger/starslash/releases/latest)**: the
file `StarSlash-<version>.dmg` under **Assets** (the release's title is the version). StarSlash
needs macOS 15 or later on a Mac with Apple Silicon.

1. Open the disk image and drag **StarSlash** onto **Applications**. Then eject the disk image.
2. Open StarSlash from Applications. From 0.1.1 on, releases are signed with a Developer ID and
   notarized by Apple: macOS only asks once whether to open an app downloaded from the internet
   (choose **Open**).

   **0.1.0 is not notarized**, so the first time macOS stops it (“Apple could not verify
   ‘StarSlash’ is free of malware…”). Choose **Done** (not Move to Trash), then:
   - open **System Settings ▸ Privacy & Security** and scroll down to **Security**;
   - click **Open Anyway** next to “‘StarSlash’ was blocked to protect your Mac”, confirm with
     your password or Touch ID, and choose **Open Anyway** once more.

   This is needed once. Updates installed from inside the app open without it. (In Terminal,
   `xattr -dr com.apple.quarantine /Applications/StarSlash.app` does the same.)
3. **For export to PDF, Word and HTML** (optional): Pandoc, and LaTeX for PDF, installed with
   Homebrew (see [Requirements](#requirements)). The Export pane says what your Mac is missing,
   with the command to copy. Editing, the preview, slides and the terminal need nothing else.
4. **The `starslash` command** (optional): StarSlash ▸ **Install Command Line Tool…** (see
   [CLI](#cli)).
5. **Your own export styles** (optional): the app has nine styles built in. Settings ▸ Export ▸
   **Choose Folder…** picks a folder of your own; one with a built-in style's name replaces it
   (see [Export and styles](#export-and-styles)).

### Updates

StarSlash looks for a new release here once a day (Settings ▸ Updates; StarSlash ▸ **Check for
Updates…** looks at once). When there is one, **Update to x.y.z** appears at the right of the
status bar. Click it: the app downloads the release, checks that it is signed with StarSlash's
key and is the same app, and the label becomes **Restart to Update**. Click that, or just quit
when it suits you: the new version takes the old one's place, and your settings, folders and
documents stay as they were. The check is one request to GitHub, with nothing about you or your
documents in it. An app that can't replace itself (running from the disk image, or from a folder
you can't write to) says so in the status bar and offers the release page instead.

### Uninstall

Quit StarSlash; if you installed the command, remove it first (StarSlash ▸ Install Command Line
Tool… ▸ Uninstall). Drag the app to the Trash. Its settings, recovery copies and styles folder
are in `~/Library/Application Support/StarSlash`: delete that folder to remove them too.

## Tech stack

| Area | Built with |
|---|---|
| Language and UI | Swift 6, SwiftUI and AppKit (`NSTextView` editor), Swift Package Manager |
| Markdown | [swift-markdown](https://github.com/swiftlang/swift-markdown) (cmark-gfm) |
| Preview | `WKWebView` with bundled, pinned [KaTeX](https://katex.org), [Mermaid](https://mermaid.js.org) and [Marp](https://marp.app) (marp-core) |
| Terminal | [Ghostty](https://ghostty.org) through [libghostty-spm](https://github.com/Lakr233/libghostty-spm) |
| Export | [Pandoc](https://pandoc.org) and a TeX engine (`xelatex`/`lualatex`), run as separate processes |
| Git | the `git` command line, run with argument arrays (no shell), hooks only in trusted repositories |
| CLI | [swift-argument-parser](https://github.com/apple/swift-argument-parser) |
| Tests | Swift Testing |

The product and engineering plan is [PLAN.md](PLAN.md). Architecture notes are in
[ARCHITECTURE.md](ARCHITECTURE.md); decisions are in [docs/decisions/](docs/decisions/).

## Status

**Phase 0, early releases (0.x).** Usable day to day, but not every item has passed the P0 gate yet;
see [docs/P0-STATUS.md](docs/P0-STATUS.md) for the per-item status. In particular:

- The embedded Ghostty terminal is in the app and passed the automated part of its gate
  ([0005](docs/decisions/0005-terminal.md)); the hand checks (input methods, mouse selection, a
  long interactive agent session) are still open.
- Cross-device iCloud conflict behaviour (two Macs) is unverified.
- Releases ([latest](https://github.com/detinger/starslash/releases/latest)) from 0.1.1 on are
  signed with a Developer ID and notarized by Apple; 0.1.0 was signed ad hoc, so its first open
  needs Open Anyway ([Install](#install)).

StarSlash is the official name ([0006](docs/decisions/0006-official-name.md)). The name, the CLI
name `starslash` and the bundle identifier are defined once in
[`Sources/StarSlashCore/Support/Branding.swift`](Sources/StarSlashCore/Support/Branding.swift)
([0001](docs/decisions/0001-provisional-naming.md)). The bundle identifier is
`io.github.detinger.starslash` ([0011](docs/decisions/0011-bundle-identifier.md)).

## Requirements

- macOS 15 or later on Apple Silicon.
- Xcode (currently built with Xcode 27.2) or a Swift 6 toolchain with the macOS SDK.
- For export (optional, external, not bundled), with [Homebrew](https://brew.sh):

  ```sh
  brew install pandoc                 # every PDF, Word and HTML export of a document
  brew install --cask basictex        # PDF: LaTeX (or MacTeX, the full one)
  sudo tlmgr update --self && sudo tlmgr install caption environ fancyvrb float fontspec \
    infwarerr lastpage lm lm-math microtype parskip pdfcol pgf ragged2e soul tcolorbox tikzfill \
    titlesec tools trimspaces unicode-math upquote xcolor xurl zapfding   # what the styles load
  brew install librsvg mermaid-cli    # optional: SVG images and Mermaid diagrams in PDF and Word
  ```

  The Export pane says what the ticked formats need and this Mac lacks, each with its command
  and a Copy button (`starslash doctor` lists the same); the app never installs anything.
  Editing, the preview and a deck's slides need none of these.

## Build, run, test

```sh
swift build                      # debug build of everything
swift run StarSlashApp           # run the GUI unbundled (preview assets are read from the source
                                 # tree; file associations, the icon and Launch Services
                                 # registration need the .app built below)
swift run starslash --help       # the CLI
swift test                       # unit tests (StarSlashCoreTests)
```

### Packaging scripts

| Script | What it does |
|---|---|
| `Scripts/build-app.sh [--debug] [--skip-sign]` | Release build (`swift build -c release --arch arm64`) of both executables, assembles `build/StarSlash.app`, signs it with the hardened runtime (ad hoc, or `SIGN_IDENTITY`: a Developer ID) and verifies it. `SCRATCH_PATH` selects the SwiftPM build directory (default `.build`); `VERSION` and `BUILD_NUMBER` override the version. Re-running replaces the bundle. |
| `Scripts/make-dmg.sh [--build] [--notarize]` | Creates `build/StarSlash-<version>.dmg` (UDZO, volume "StarSlash") with the app and an `/Applications` link, signs it with the app's Developer ID when it has one, runs `hdiutil verify` and prints the SHA-256. `--notarize` has Apple notarize the image and staples it. |
| `Scripts/notarize.sh PATH` | Has Apple notarize an app or disk image signed with a Developer ID (`notarytool`, keychain profile `NOTARY_PROFILE`, default `starslash-notary`), prints Apple's log when it refuses, and staples the ticket. |
| `Scripts/release.sh VERSION [--notes FILE]` | Builds the app and the disk image for `VERSION` with the keychain's Developer ID, has Apple notarize both, signs the image for updates and publishes GitHub release `vVERSION` with the image, `.sha256` and `.sig` (see Releasing below). |
| `Scripts/update-signing.sh create\|export\|import\|public-key\|sign\|verify` | The Ed25519 key updates are signed with, kept in the login keychain; `sign FILE` writes `FILE.sig`. |
| `Scripts/install-cli.sh [--app PATH] [--prefix DIR]` | Optional: symlinks `~/.local/bin/starslash` (or `DIR/bin/starslash`) to `StarSlash.app/Contents/Helpers/starslash`. Never uses sudo and never replaces an existing different command. `--uninstall` removes the link. |
| `Scripts/make-icon.sh [edge-hex]` | Rebuilds `StarSlash-icon.png` (1024 px master) and `StarSlash.icns` from `StarSlash-icon.svg`, rendering with Quick Look and rasterising each size with Apple's continuous-corner tile. The SVG must be drawn on the macOS icon grid (824/1024 tile, 22.5 % corner radius): macOS 26+ shows an `.icns` full size only when its outline matches that shape, otherwise it puts the art on a gray plate. Even then 16 and 32 px get the plate, as for every `.icns` app; only an Icon Composer icon in `Assets.car` avoids it. Original artwork: `Artwork/original/`. |
| `Scripts/fetch-preview-assets.sh` | Re-downloads the pinned KaTeX and Mermaid builds into `Resources/Preview/vendor/` and rewrites `Resources/Preview/ASSETS.lock` (versions and SHA-256). Needs `npm`; run only when deliberately updating those assets. |

Bundle layout:

```text
StarSlash.app/Contents/
  Info.plist                 from Resources/App/Info.plist.template
  MacOS/StarSlash            GUI (SwiftPM product StarSlashApp)
  Helpers/starslash          CLI (SwiftPM product starslash)
  Resources/StarSlash.icns
  Resources/Preview/         copy of Resources/Preview/ (template, CSS, JS, vendor/)
```

The CLI lives in `Helpers/`, not `MacOS/`, because `StarSlash` and `starslash` cannot coexist in
one folder on a case-insensitive volume.

To use the built app: `open build/StarSlash.app`, or drag it from the DMG to Applications.
Built ad hoc (the default), a copy downloaded on another Mac is stopped by Gatekeeper the first
time: see [Install](#install) for Open Anyway. Releases are signed with a Developer ID and
notarized (`Scripts/release.sh`), so they open without it.

### Releasing

Releases are on this repository's [Releases page](https://github.com/detinger/starslash/releases);
the app updates itself from them ([0012](docs/decisions/0012-releases-and-updates.md)).

1. **The update signing key**, once per Mac that publishes. On the first:
   `Scripts/update-signing.sh create` keeps a new key in the login keychain and prints its public
   key, which goes in `Branding.updatePublicKey` (in the release, so installed copies can check
   the next one). To publish from another Mac: `Scripts/update-signing.sh export` here,
   `Scripts/update-signing.sh import` there. Keep a copy somewhere safe: without the key,
   installed copies can't take updates.
2. **A Developer ID and notarization**, once per Mac that publishes (Apple Developer Program):
   a "Developer ID Application" certificate with its private key in the login keychain (made at
   developer.apple.com ▸ Certificates, or exported from the other Mac as a `.p12`), and
   notarytool's credentials, kept in the keychain under the profile `starslash-notary`:
   `xcrun notarytool store-credentials starslash-notary --apple-id <Apple ID> --team-id <team>`
   with an app-specific password from account.apple.com. Neither is in the repository; the
   scripts find the certificate in the keychain (`SIGN_IDENTITY` picks one of several).
3. **GitHub's command-line tool**, once: `brew install gh`, then `gh auth login`.
4. **A release**, from a clean `main` that is pushed: `Scripts/release.sh 0.2.0` (with
   `--notes notes.md` for what's new). It builds the app signed with the Developer ID, has Apple
   notarize the app and the disk image (a few minutes each; both stapled), signs the image for
   updates, and creates release `v0.2.0` with `StarSlash-0.2.0.dmg`, its `.sha256` and its
   `.sig`. Installed copies offer it within a day.

**Keep the repository outside synced folders** (it lives in `~/Developer/starslash`; share it
between Macs through git, not iCloud). If it is cloned into iCloud Drive (e.g. `~/Documents` with
Desktop & Documents sync), `.build` (~1 GB) is uploaded on every build and the File
Provider keeps adding `com.apple.FinderInfo` to bundle folders, so
`codesign --verify --strict build/StarSlash.app` may report "resource fork, Finder information,
or similar detritus not allowed" a few seconds after a build. The signature itself is fine: the
scripts sign and verify in a temporary folder, and `make-dmg.sh` strips extended attributes and
verifies the app again inside the mounted image. Keeping the repository outside synced folders
avoids the message entirely.

## Using the app

Open a folder (⌘O) or drop one on the window; files stay where they are. Tabs from the last
session reopen at launch, and File ▸ Open Recent lists recent folders and files. Right-click a file,
folder or tab to add it to Favorites, shown at the top of the explorer. Drag files in the
explorer onto a folder to move them (open documents follow); files dragged in from Finder are
copied. Nothing is ever replaced. After a rename or move, the app offers to update the links it
broke: links to the moved files, and relative links inside moved documents (Edit ▸ Undo Link
Updates puts them back).

Autosave is on unless you turn it off (File ▸ Autosave, or Settings ▸ General ▸ Editor). A
document is saved 1.5 seconds after you stop typing and when you switch to another app, and
closing its tab or quitting saves it instead of asking. Two cases still ask: text an agent changed
(`edit_document`) that you have not typed in since, and a file that changed on disk meanwhile
(its conflict banner says so). A save never replaces a file that changed on disk without you, and
a save that fails keeps the tab open, or the app running, with the error shown.

Images (PNG, JPEG, GIF, WebP, HEIC, TIFF …), PDFs and office files (Word, PowerPoint, Excel,
Pages, Keynote, Numbers, RTF) open read-only in a viewer tab: click one in the explorer, follow a
link to it, or run `starslash figure.png` in a terminal. An image fits the tab or shows at actual
size (pinch to zoom). A PDF scrolls page by page, with selectable text; its links open as links
in a note do. Office files are drawn by Quick Look, as with the Space bar in Finder. The bar
below a viewer shows the file's size (pixels, pages) and has Open With Default App and Reveal in
Finder. A viewer reloads when its file changes in an open folder, so a PDF you export again
updates beside its note. Viewer tabs go in the split editor and reopen after a restart, as
documents do. SVG and HTML files open as text.

| Keys | Action |
|---|---|
| ⌘P | Go to file (fuzzy) |
| ⇧⌘P | Command palette (recently used commands first); in the palette `:` goes to a line and `@` to a heading |
| ⌘T | Go to a heading in any Markdown file of the workspace (`#` in the palette); open documents use their unsaved text |
| ⌃G | Go to line |
| ⇧⌘F | Search in the workspace (literal, whole word or regular expression) |
| ⇧⌘H | Replace in the workspace (Edit ▸ Undo Replace puts files back) |
| ⌘N / ⇧⌘N | New file / new folder, next to the active document |
| ⌘S / ⇧⌘S / ⌥⌘S | Save / Save As / Save All |
| ⌃Tab / ⌃⇧Tab | Next / previous tab (right-click a tab for Close Others, Copy Relative Link …) |
| ⌘W / ⌥⌘W | Close tab / close all tabs |
| ⌘\\ | Split the editor: a second pane on the right, showing the next tab (again: back to one pane). A tab's Open to the Side shows it in the other pane |
| ⌥⌘\\ | Focus the other pane of the split editor (of the split terminal while a terminal has the keys) |
| ⌃⌘W, ⌥⌘← / ⌥⌘→ | Switch workspace (`~` in the palette): each has its own folders, tabs and search; the worktrees of a repository in your folders are listed and open as workspaces. Previous / next workspace |
| ⌥⌘N | New worktree of the shown repository (also + in the Explorer's Worktrees section, which lists every worktree of the repository, made in the app or not) (Go ▸ Remove Worktree… removes the shown one, keeping its branch). Hooks run only for repositories you trust (Settings ▸ General) |
| ⌘B, ⇧⌘E, ⇧⌘O, ⌃⇧G | Toggle the sidebar, show the explorer, the outline, source control |
| ⇧⌘V | Toggle the preview. Drag the handle between the editor and the preview (or the split editor's panes) to resize; double-click it to go back to the first ratio |
| ⌘1 – ⌘4 | The first four saved arrangements; to start with Writing (editor only), Research (explorer + preview), Publishing (outline + preview), Agent (explorer + terminal beside the editor) |
| ⌃⌘A | Arrange Workspace: drag the sidebar, editor, preview and panel into place |
| ⇧⌘X | Export with Pandoc |
| ⌥⇧⌘X | Export again: the document's last export (every format it wrote), to the same files, without the pane (an open PDF in Preview reloads) |
| ⇧⌘B / ⌘I | Bold / italic (the selection, or the word at the caret; again to remove) |
| ⌘K | Link the selection (to the URL on the clipboard, if there is one) |
| ⌥⌘1 – ⌥⌘6 / ⌥⌘0 | Heading level / body text for the selected lines |
| ⌥↑ / ⌥↓ | Move the selected lines up / down (as in VS Code; replaces the macOS paragraph jump in the editor) |
| ⌃⌘↑ / ⌃⌘↓ | Move the section at the caret (its heading and everything under it) before or after its sibling; also in the Outline's context menu |
| ⌘/ | Comment the selected lines out with `<!-- -->` (hidden in the preview and the export), or back in |
| ⌥⇧F | Format the table at the caret (or all tables in the document) |
| ⌃\` / ⌃⇧\` | Toggle the terminal / new terminal |
| ⌥⌘J | Move the terminal panel beside / below the editor |
| ⇧⌘\\ | Split the terminal: two terminals side by side (starting a second shell if the workspace has only one); again: back to one |
| ⌘+ / ⌘− / ⌘0 | Zoom the whole app |
| ⌘, | Settings, as a tab |

Settings is a tab among the documents (⌘,, the gear at the bottom of Obsidianite's activity bar,
or the palette): one page with General, Keyboard Shortcuts and Agents, and a search field at the top
that keeps only the sections that match (a setting's name, its key in settings.json, or a word
of its description; for shortcuts, a command's name or its keys). The links beside the search
field jump to each part; the braces open settings.json. Like the macOS settings windows, the page
keeps the system's text size whatever the app's zoom.

These are the default keys. Settings ▸ Keyboard Shortcuts changes them (click a shortcut, press the new
keys; Delete removes it), warns when one is used twice or by macOS, and can give a shortcut to
commands that have none (Strikethrough, Toggle Task, Insert Table …). Only changes are saved, in
`keybindings.json` in Application Support or in a folder of your choice (a synced one carries them
to another Mac).

Its Editor section has the keys the editor handles itself: Move Lines Up / Down (⌥↑ / ⌥↓),
Continue List or Quote (Return), Nest / Un-nest List Item and Next / Previous Table Cell (Tab /
⇧Tab; the table and list keys may share a key, and in a table the table's wins). Each acts only
where it applies (the selected lines; a list item, quote or pipe table outside fenced code; never
while an input method is composing); elsewhere the key does what it does in any Mac text field.
Return, Tab and ⇧Tab type, so they are handled as follows: each can be turned off (Delete while
recording; it shows Off, and Return then only breaks the line, Tab only inserts a tab) or moved to
a key with ⌘, ⌃ or ⌥ (⌘Return continues the list, plain Return types), and set back with the reset
arrow or by pressing it again. No command can take another key that types (a letter, Space, plain
Return or Tab), and such entries in a hand-edited file are listed as ignored. (On many keyboard
layouts ⌥ with a letter or digit types a character such as @ or [; a shortcut on such a key
replaces that character, in the editor as in the menus.) A key that a menu command also has stays
the menu's: Settings warns, and the editor key never runs as well.

The other settings are a file too: `settings.json` in Application Support, holding only what
differs from the defaults, one setting a line, as in VS Code:

```json
{
  "appearance.zoom": 1.1,
  "editor.fontSize": 18,
  "terminal.theme": "Dracula"
}
```

Settings ▸ General ▸ Open settings.json (or the palette's Open Settings File) opens it in a tab;
saving it applies it at once, and an edit made in another program applies when you come back to
the app. Changes made in Settings, and the zoom keys, are written to it. An entry the app cannot
use (an unknown key, a value out of range or of the wrong kind) is listed at the top of Settings ▸
General and in Output; its default applies and the entry stays in the file. While the file cannot
be read at all (half-typed JSON), the settings stay as they were and nothing is written over it;
a file with comments is read but not rewritten. The keys: `appearance.look` (`"obsidianite"` or
`"native"`), `appearance.mode` (the macOS look's `"auto"`, `"light"` or `"dark"`), `appearance.toolbarPreview`, `appearance.toolbarTerminal`, `appearance.toolbarArrange` and `appearance.toolbarExport` (the macOS look's buttons at the top right, true or false), `appearance.zoom` (0.5–2.5), `editor.fontSize` (10–32), `editor.lineWidth`
(480–1600), `editor.spellChecking`, `editor.lineNumbers`, `editor.autosave`,
`preview.style` (a style's name, `""` for the default), `preview.monospacedBody`, `terminal.fontSize` (8–28), `terminal.theme`,
`terminal.fontFamily`, `terminal.lineSpacing` (0–50), `terminal.cursorStyle` (`"block"`, `"bar"`
or `"underline"`), `terminal.cursorBlink` and `terminal.newTerminals` (`"panel"` or `"editor"`).
What runs programs or decides trust (terminal profiles, trusted repositories, agent hooks) is
not in it, and neither are window arrangements, which are kept on this Mac.

View ▸ Arrange Workspace (⌃⌘A, or the button above the gear in the activity bar) arranges the
window. The sidebar, editor, preview and panel become cards that wiggle, as icons on the iPhone's
home screen do. Drag a card onto the middle of another to swap the two, onto another's edge to put
it beside on that side, or close to the window's edge to run it along that edge; a placeholder
shows where it will land. The eye on a card shows or hides that pane, the dividers between cards
still resize, Undo (⌘Z) takes back the last change, and Done (Return or Esc) leaves. Every move is
also in a card's context menu and in VoiceOver's actions. Arrangements are saved by name (Save… in
the bar, or View ▸ Arrangements ▸ Save Arrangement…). They record where each pane is, its size,
which panes show, and what the sidebar and panel show. Switch between them from View ▸
Arrangements, the command palette, or ⌘1–⌘4 for the first four. Settings ▸ General ▸ Arrangements
renames, orders, updates and deletes them. Each workspace comes back as it was last arranged; the
terminal panel only opens by itself where it already has terminals, so switching never starts a
shell. Dragging any divider resizes its two sides (double-click: back to the standard size). The
sidebar and the panel keep their size when the window grows; the editor and the preview share the
rest.

View ▸ Split Editor Right (⌘\\) shows two tabs side by side. Click a pane, or press ⌥⌘\\, to give it
the focus: files you open and tabs you choose go to the focused pane, and the preview, outline and
status bar follow it. The tab the other pane shows is marked in the tab bar. A document shows in
one pane at a time (it has one editor, so there is never a second copy of its text): choosing the
tab the other pane shows moves the focus there. Closing a pane (× in its header, or ⌘W on an
empty pane) goes back to one pane and leaves both documents open as tabs; closing the document a
pane shows goes back to one pane too. Each workspace keeps its own split, also after a restart.

Terminals belong to the workspace they are started in; the panel shows the shown workspace's.
The panel sits below the editor or beside it (⌥⌘J, the button in its header, or Settings ▸
General ▸ Layout); moving it keeps every terminal running.
The split button in the panel's header (or ⇧⌘\\) shows two of the workspace's terminals side by
side, one above the other when the panel is beside the editor, and starts a new shell if there is
only one. Drag the divider to resize; click a terminal to give it the keys. The tabs of both shown
terminals are highlighted, the focused one underlined; choosing another tab shows it in the
focused pane. Splitting and unsplitting only show and hide terminals: every one keeps running.
A terminal can also be a tab of the editor, among the documents: Move to Editor Area in its tab's
menu (or View ▸ Move Terminal), and Move to Panel to send it back; its programs and output stay as
they were. A terminal tab behaves like a document's: Open to the Side puts it in the split editor
beside a document, ⌃Tab reaches it, ⌘W closes it (asking first when programs run in it). Settings
▸ General ▸ Layout ▸ New terminals chooses where New Terminal opens one. After a restart, a
terminal tab comes back stopped in the editor, after the documents.
The chevron next to + starts one with a profile: Shell, Claude Code (`claude`), Codex (`codex`), or
a command of your own (Settings ▸ General ▸ Terminal). Programs are found through your login
shell's PATH, as in Terminal; nothing is passed to them but their name, so their own approval
prompts stay as they are. New Worktree… can open such a terminal in the new worktree. The
Terminals view in the activity bar lists every terminal of every workspace, running in the
background or not; click one to go to it. For agents it shows whether the program is running,
has exited, or wants attention (it rang the bell or posted a notification since you last looked);
these states are inferred. Agents can also report their state
themselves: Settings ▸ Agents shows the lines to add to Claude Code's settings (hooks) and Codex's
config (`notify`); the app never edits them. Each terminal the app starts gets
`STARSLASH_SOCKET`, `STARSLASH_CLI` and a token of its own in its environment, so
`starslash agent-event` from a hook reaches the app over a Unix socket only your user can open
(no network port), and only for that terminal. Only the state travels, never prompt or output
text; the Terminals view marks such states "reported". When an agent wants attention while the app
is in the background, the Dock icon bounces once; nothing the terminal printed is shown.
After a restart, terminals come back stopped; an agent's offers Start Claude Code (or Codex)
There, so you start it again yourself.

Settings ▸ General ▸ Appearance ▸ Look switches between two skins. Obsidianite (dark, the
default) is laid out after VS Code, with an activity bar down the window's side. macOS is laid
out as a Mac app of macOS 26, Light or Dark as Appearance beside Look says (Auto follows System
Settings): the title bar has no
bar, the sidebar is solid in the window's grey and runs the window's height up under its
buttons, as Xcode's navigator does, with its views as a row of icons along its top and each
view's actions (the Explorer's + for New File, New Folder and Open Folder) in a bar along its
bottom. The window's title is the document's name, "Edited" while it has changes to save, and
its folder. The toolbar is laid out as Safari's: only the sidebar's button beside the window's
buttons; in the middle, where Safari has its address field, the command center shows the
workspace's name and opens Go to File (⌘P; type `>` for commands); and Preview, Terminal,
Arrange and Export together at the top right, each of which Settings ▸ Appearance ▸ Toolbar can
hide (their commands stay in the View and File menus). The sidebar is never narrower than its
row of icons. Settings is ⌘, (or the app menu). The editor, preview and panel sit edge to edge, tabs show once
a second one is open, the editor uses system colours, the terminal Apple's and the preview
follows the system too. An export style chosen for the preview keeps its own colours.

Preview Style in the activity bar shows each style of the library as a card: a short sample
rendered in that style (the default look included), its colours and the fonts it uses (the first
of each list that is installed). Click a card to use that style in the preview. The same cards are
in Settings ▸ Preview and, smaller, in the Export pane.

Settings ▸ General ▸ Terminal sets how terminals look: any of Ghostty's built-in themes (or the
app's own colours), font, size, line spacing and cursor. Import from Ghostty takes those from the
Ghostty app's config, once, and lists what it left out (commands, window and clipboard settings
are the app's to decide). A program that wants to read or replace the clipboard (OSC 52) asks
first, showing the text concerned; Deny is the default, and Always Allow in This Terminal lasts as
long as that terminal. A paste that would run a command at once (a line break, no bracketed paste)
asks too.

View ▸ Show Line Numbers (also in the palette and Settings ▸ Editor; off to start) numbers each
line of the file in the margin left of the text: a wrapped line keeps one number, the caret's line
is brighter, and the margin grows only as far as the numbers need.

Spell checking leaves Markdown that is not prose unmarked: code, link destinations and URLs,
e-mail addresses, citation keys, footnote labels, math and TeX commands, HTML tags, attributes,
and the front matter's keys and settings. macOS has no Croatian dictionary of its own; a Hunspell
`hr_HR.dic` and `hr_HR.aff` in `~/Library/Spelling` add one, and the editor's automatic language
detection then checks Croatian and English text. Settings ▸ General ▸ Editor shows whether it is installed,
with a button that opens that folder.

In the editor, Return continues a list, task list or blockquote (and renumbers an ordered list);
Return on an empty item ends the list. Tab and Shift-Tab nest and un-nest list items, aligned with
the parent's text as Pandoc expects. In a pipe table they move to the next or previous cell,
formatting the table and selecting the cell's text; Tab in the last cell adds a row. Format ▸
Insert Table adds an empty table after the paragraph at the caret, or turns selected lines with
tab-separated cells (as copied from a spreadsheet) into a table. ⌥Return inserts a plain line break.
These are the default keys; Settings ▸ Keyboard Shortcuts ▸ Editor moves them or turns them off. The Format menu also has
Strikethrough, Inline Code, Toggle Task (adds a `[ ]` box, checks it, unchecks it) and Insert
Footnote (`[^n]` at the caret, with the next free number, and `[^n]: ` after the paragraph,
where the caret goes to write the note). Bold is ⇧⌘B because ⌘B toggles the sidebar, as in VS Code.
Edit ▸ Paste as Markdown (⌥⌘V) converts rich text on the clipboard, from a web page or Word, with
the local Pandoc: headings, emphasis, links, lists and tables come over as Markdown; scripts,
styles and page markup do not, and Croatian quotes and dashes stay as they are.
Edit ▸ Copy as Rich Text (⌥⇧⌘C) does the reverse for the selection (or the whole document):
Pandoc renders it, with the document's front matter so citations and the language apply, and
the clipboard gets HTML and RTF for Mail, Word, Pages or a web form (math as MathML in HTML,
as its TeX source in RTF; local images included, remote ones only linked). Nothing is downloaded.
Pasting a URL over selected text makes it a link, `[text](url)`; Edit ▸ Paste and Match Style
pastes the URL itself.

The preview is CommonMark/GFM and cannot show Pandoc-only syntax (footnotes, fenced divs,
definition lists …). View ▸ Preview with Pandoc renders the document once with Pandoc and the
export's `mdx.lua` filter, offline, and shows that in the preview until the next edit.

A note with `marp: true` in its front matter is a [Marp](https://marp.app) slide deck: the preview
shows its slides, rendered by the same marp-core as `marp-cli` and Marp for VS Code (bundled,
offline), with the deck's theme (`default`, `gaia`, `uncover`), `paginate`, `_class`, `![bg]`
images, `<!-- fit -->` headings, math and code highlighting. The editor and the slides scroll
together. The built-in themes' web fonts are not loaded (the preview goes nowhere on the network),
so they use the Mac's fonts instead; emoji stay as text. File ▸ Export Slides as PDF… writes the
deck as it is in the editor, one page per slide at presentation size (13.33 × 7.5 in for 16:9,
as in `marp-cli` and PowerPoint), with text that stays selectable. File ▸ Export Slides as HTML…
writes one page to open in any browser: a slide at a time, fitted to the window (arrows, Page
Up/Down as presentation remotes send, Space, Home/End, F for full screen, swipe on a phone or
tablet, `#3` in the address for slide 3). The deck's images and fonts are inside the file, which
loads nothing from the network (an image outside the deck's folder or on the web is left out, as
in the preview); speaker notes are not included. Custom themes go in a workspace folder's
`.starslash/marp-themes/` as `.css` files, each naming itself as Marp themes do
(`/* @theme brand */`, then `theme: brand` in a deck); the preview, the PDF and the HTML use them,
without their web fonts. A folder set up for VS Code's Marp extension needs nothing more: the
themes its `.vscode/settings.json` lists under `markdown.marp.themes` count too (files inside the
folder only; a URL is not fetched). A changed theme file shows at once. PPTX is not planned.

Every style of the export library that has a `docx.json` is also a deck theme of the same name
(`theme: latte`), made from the colours and fonts its Word documents use, on Marp's default theme;
a folder's own theme of the same name wins. With a deck open, Preview Style becomes Deck Theme:
each theme as a slide, the folder's own first, then the library's, then Marp's. Choosing one writes
`theme:` into the deck's front matter (⌘Z undoes it), so the preview, the exports and other Marp
tools agree. The Export pane exports a deck's slides as PDF and HTML, as the File menu does, and a
Word handout: the deck's text through Pandoc, in its theme's style when that is a library style
(else the note's or the library's default), without the slide breaks, the front matter only Marp
reads, and the keywords that place an image on a slide (`![bg right:40%](diagram.png)` is a
picture, not a figure captioned “bg right:40%”). File ▸ New Slide Deck… starts a short deck that
shows how one is written, in the library's default style.

The status bar counts words ("12 of 3,456 words" with a selection); click the count for the
document's statistics (characters with and without spaces, headings, tables, images, citations,
reading time). The Outline shows each section's word count, subsections included.

The Outline sidebar (⇧⌘O) lists the document's front matter under Properties, its headings,
under References each cited key with its bibliography entry (keys the bibliography lacks are
marked, as Pandoc would leave them unresolved; right-click to go to the entry or find the key in
the workspace), and under Linked From the Markdown files in the workspace that link to it
(inline links, images and reference definitions).

Above them, Problems lists what the export would quietly get wrong: links and images to files
that do not exist, `#anchor` links to no heading (in the document, or in another one, as in
`notes.md#uvod`), an identifier given twice (two figures with `{#fig:graf}`: links go to the
first), footnotes without a note (and notes nothing
refers to or that are defined twice), and citations the bibliography lacks. Code is left out,
as Pandoc leaves it: fenced, indented (in list items and quotes too) and inline. Click one to select
it in the editor, or press F8 (Go ▸ Next Problem; ⇧F8 for the previous one) to go from one to
the next with its message in the status bar. The status bar shows how many there are (⚠ 3);
click it, or use Show Problems in the command palette, to open the Outline.

⌘-click a link in the editor (or Go ▸ Open Link at Caret) to follow it: Markdown files open in
a tab, at the heading after `#`; web links open in the browser; images, PDFs and office files
open in a viewer tab; other files open in their default app. On a citation (`@key`) it opens the bibliography file at the entry; on a footnote
reference it goes to the note, and on the note back to the reference. Links in the preview behave the same. A link to an app, script, installer, web page or folder
only reveals it in Finder, so following a link never runs anything.

Typing `](` opens a completion list of workspace files as paths relative to the document (only
images after `![…](`), `](#` lists the document's headings and the identifiers its attributes give
(`{#fig:graf}`), and `](notes.md#` lists the headings
of that document (read in the background, or from its tab when it is open); Escape reopens the
list inside a link destination.

Typing `@` at the start of a word (`[@`, `[see @`, `; @`) lists the citation keys of the
document's bibliography, with authors, year and title; choosing one inserts the key. The
bibliography is what Pandoc uses: the files the front matter's `bibliography:` names (BibTeX,
BibLaTeX, CSL JSON or CSL YAML, relative to the document; Pandoc does not expand `~`) and its
`references:`. A file exported again from Zotero is read again on its own. When the front matter
names a bibliography, the export and Preview with Pandoc run Pandoc with `--citeproc` (which `mdx`
does not), so `[@key]` becomes a formatted citation and a reference list in the document's
`lang`; `citeproc: false` in the front matter turns this off. A style or bibliography given as a
web address is not downloaded: name a local copy (for a dependent style, also put its parent style
in the document's folder).
Format ▸ Bibliography File… names a BibTeX, CSL JSON or CSL YAML file (such as a Zotero export)
in the front matter's `bibliography:`, as a path relative to the document.
Format ▸ Citation Style (or the palette) lists the CSL styles in Zotero's styles folder
(`~/Zotero/styles`) by title, with a checkmark on the document's. Choosing one copies it next to
the document and sets `csl:` in the front matter, so the export finds it on either Mac; a different
file of the same name is never replaced (the copy is named “apa 2.csl”). Default removes `csl:`
(Pandoc's Chicago author-date); Other… takes any `.csl` file. Zotero's dependent styles (journal
styles that only name a parent style by URL) are not listed, since citeproc would download the parent.

In a Git repository the explorer marks changed files as VS Code does (M modified, A added,
D deleted, R renamed, U untracked, ! conflict; a dot on folders with changes) and the status bar
shows the branch. View ▸ Source Control (⌃⇧G, or the branch icon in the activity bar, with the
number of changes) lists each repository's changes under Staged Changes and Changes; click one to
open it, or right-click to compare it with the last commit. + and − (on hover, or Stage All /
Unstage All) stage and unstage; a message and Commit (⌘↩) commit what is staged. Amend Last
Commit… (in the repository's ⋯ menu) puts the last commit's message in the field and the button
then amends: with what is staged, or only the message. A commit that a remote branch already has
is not amended, since the change could only be pushed by force (what Git knows locally is
checked: fetch first; it asks when Git has no copy of the upstream), nor one in the middle of a
merge or rebase; it asks first when other branches or tags have the commit, and refuses if a new
commit was made since amending started. Nothing is discarded or reset
from here. Reading the status runs Git without the folder's own
fsmonitor, filters or submodules ([0007](docs/decisions/0007-git-status.md)); staging and
committing run its hooks, filters and signing programs only once you trust the repository, which
the app asks for when it is needed ([0008](docs/decisions/0008-git-writes-and-repository-trust.md)).
A file with unsaved changes is staged after a Save, or as saved if you choose; a commit tells you
which documents have unsaved text it does not contain.

To bring a worktree's work into another branch, use Merge “branch” into… (the Worktrees section's
menu, or ⋯ in Source Control). It lists the commits and files that would come in, merges with a
merge commit or fast-forward only, and runs in the worktree where the target branch is checked
out, which must have no uncommitted changes. If the merge stops on conflicts, Source Control there
shows them: edit each file, stage it (the app warns if conflict markers are left), and Commit
Merge; Abort Merge… goes back to before the merge, after asking.

Under the repository's name, Source Control shows how far the branch is from its upstream (↓ to
pull, ↑ to push, as of the last fetch, with a Fetch button) and its stashes; the ⋯ menu has the
rest. Branches… lists local and remote branches with their last commit, how far each is from its
upstream and where one is checked out in another worktree; it switches (a remote branch gets a
local branch that tracks it), creates, renames, deletes (an unmerged branch only after a second
confirmation), merges a branch into the current one, and rebases the current branch onto another.
Pull takes the upstream's new commits only when the branch can simply move forward; Pull
Differently merges or rebases instead. Push never forces: a rejected push says to pull first, and
Publish Branch… pushes a new branch and makes it track the remote. Stash Changes… sets aside the
uncommitted changes (and, if you choose, new files) with a message; right-click a stash to apply,
pop or drop it. History… (or Git History on a file in the explorer, or in Local History) lists
commits newest first, a file's across renames, with the files each changed and the change word by
word; right-click a commit to cherry-pick it into this branch or another worktree's, to start a
branch there, or to tag it (with a message, an annotated tag). A tagged commit's menu pushes the tag to a
remote or deletes it; a tag is never moved, here or on a remote. A rebase is linear and refused for a branch with merges of its own; before it runs,
it says how many commits are replayed and whether some are already on a remote. When a
cherry-pick, revert or rebase stops on conflicts, Source Control shows what is in progress with
Continue, Skip and Abort…. Switching, pulling, rebasing and the like need a worktree without
uncommitted changes and saved documents, so nothing is overwritten under the editor.

File ▸ New from Template lists the Markdown files in each workspace folder's
`.starslash/templates/` and in this Mac's templates folder (File ▸ New from Template ▸ Open
Templates Folder; a workspace template hides one of the same name). The new file starts with the
template's text, with `{{title}}` (the new file's name), `{{date}}` (2026-12-09), `{{date-long}}`
(in the template's `lang:`, e.g. "9. prosinca 2026." for `hr`), `{{year}}` and `{{time}}` filled in.

Snippets (the activity bar's text-and-plus icon, or "Insert Snippet" in the palette) are pieces
of Markdown to insert at the cursor: front matter for a book, a note or a Marp deck, a slide, a
Mermaid diagram, a table, a Python or other code block, display math, a figure, a task list. Click
one to insert it as one undo step, indented like the line it goes into; text you had selected goes
inside it (a code block wraps the selection), and its first placeholder is selected so you can
type over it. + makes a new one from the editor's selection; right-click one to edit, duplicate or
delete it. They are kept in `snippets.json` beside `settings.json`, in VS Code's snippet format
(`${1:placeholder}`, `$0`, `${1|one,two|}`, `$TM_SELECTED_TEXT`, `$TM_FILENAME_BASE`,
`$CURRENT_YEAR` …), so VS Code's Markdown snippets can be copied in. Until you change the list,
the starter snippets show and no file is written; ⋯ ▸ Add the Starter Snippets Back restores
removed ones. A `snippets.json` that can't be read is left alone (nothing is saved over it) until
you fix it or set it aside from the view.

File ▸ Local History… lists the copies of the document that the app kept on this Mac when text
could otherwise have been lost (before a Replace or link update, edits set aside, the disk version
from a conflict), the saved file when there are unsaved changes, and, in a Git repository, the
last committed version; it shows what changed since each (within a changed paragraph, word by
word) and restores one as an undoable edit. File ▸ Compare with File… adds any other text file to
the list, e.g. an earlier revision of a manuscript or its translation.

Search (⇧⌘F) shows open documents as they are in the editor, saved or not. With Replace (⇧⌘H,
or the chevron next to the search field) each result shows what it becomes; Replace All asks
first. Open documents change in the editor and stay unsaved; other files are saved at once,
keeping their encoding and line endings, with the old text kept in the local recovery store.
Edit ▸ Undo Replace puts back every file that has not changed since.

Dropping or pasting files into the editor inserts links relative to the document (`![](…)` for
images, `[name](…)` otherwise). A pasted image (e.g. a screenshot) is saved as
`images/image-<date>-<time>.png` next to the document, and images dropped from outside the
workspace folders are copied there too. Existing files are never replaced.

## CLI

The `starslash` command shares `StarSlashCore` with the app. It is being implemented during P0;
`starslash --help` is authoritative for the current build. Planned/in-progress surface
(PLAN.md §11):

```sh
starslash .                                    # open the current folder in the app
starslash paper.md notes/                      # open files and folders
starslash -- -draft.md                         # `--` ends option parsing (leading hyphen)
starslash open export                          # a file literally named like a subcommand
starslash export paper.md --format pdf --style corporate
starslash export paper.md --format docx --style tokyo
starslash styles                               # list the export styles (built in and yours)
starslash doctor                               # check pandoc, xelatex/lualatex, style library
starslash agent-event done                     # from an agent's hook in an app terminal
```

In a terminal of the running app (yours or an agent's), the CLI talks to the app directly and
acts on that terminal's workspace:

```sh
starslash notes.md:42                          # open at a line (file:line:column too)
starslash reveal notes/                        # show a file or folder in the explorer
starslash preview paper.md [--pandoc]          # open with the preview shown
starslash diff paper.md [other.md]             # review its changes against the last commit (or a file)
starslash export --app paper.md                # export the editor's text with its last export settings
starslash status [--json]                      # the workspace's folders, open documents (unsaved marked), branches and worktrees
starslash mcp                                  # an MCP server for the agent in this terminal (below)
```

These go over the same owner-only Unix socket as `agent-event`, with the terminal's own token: a
terminal can only act on its own workspace, and a workspace that is not on screen is never switched
to for it (what it asked to show opens when you go there, and the status bar says so). `export
--app` uses the text in the editor, unsaved changes included, and fills in what the command leaves
out (format, style, engine, destination) from the document's last export in the app; an existing
file is still replaced only with `--force`. Outside the app's terminals these commands exit with
status 6; `starslash file.md:12` there opens the file through Launch Services, without the line.

### MCP server for agents

`starslash mcp` is a Model Context Protocol server (stdio, one JSON-RPC message per line) for
Claude Code, Codex and other agents running in a terminal of the app. It is a client of the same
socket, with that terminal's token, so the agent sees that terminal's workspace and nothing else:

| Tool | What it gives the agent |
| --- | --- |
| `workspace_status` | the workspace's folders and open documents, the active one, which are unsaved; while it is on screen, its Git repositories (branch, upstream, ahead/behind, changed files, an operation in progress) and their worktrees |
| `read_document` | an open document's text as the editor has it, unsaved changes included (a file that is not open: read it from disk) |
| `get_selection` | the active document and the user's selection in it: 1-based lines and columns, and the text (the workspace must be on screen). While a terminal tab is active (an agent in the editor), the document beside it in the split editor, else the one active before |
| `edit_document` | replaces text (which must occur exactly once) in a document open in the editor, as one undoable edit; the document is then unsaved, nothing is written (Autosave waits for your next edit or save; closing or quitting asks) |
| `open_in_editor` | shows a file in the editor, optionally at a line |
| `get_settings` | every setting of `settings.json`: what it does, what it takes, its default and its value now, and the names a preview style or terminal theme can take |
| `change_settings` | changes settings, all or none (one value a setting does not take refuses the whole change); the app writes `settings.json` |
| `list_arrangements` | the saved window arrangements in order (⌘1–⌘4 for the first four), what each shows, and which one the window shows now |
| `apply_arrangement` | shows a saved arrangement |
| `save_arrangement` | saves the window as it is under a name, replacing one of that name |
| `show_panes` | shows or hides the sidebar, preview and panel, and picks the sidebar's and panel's views |

Every change to the settings or the window is listed in Output and in the status bar, and Undo
Change (in the palette, or the banner at the top of Settings) takes back the last one, then the
one before. The window changes only while the terminal's workspace is on screen, and a terminal
panel that would have to start a shell stays closed. Trust, agent hooks, terminal profiles'
commands and Settings ▸ Agents are not settings, so no tool reads or changes them.

It writes no document and runs no Git command that changes anything. An agent edits a document that
is open through `edit_document`, so the change lands in the editor (you see it, Edit ▸ Undo takes
it back, you save it) instead of on disk behind unsaved text; other files it edits on disk as
usual, and the editor notices. Add it to the agent yourself (the app never edits an agent's configuration), for
example `claude mcp add starslash -- starslash mcp` for Claude Code, or for Codex in
`~/.codex/config.toml`:

```toml
[mcp_servers.starslash]
command = "starslash"
args = ["mcp"]
```

The server finds the app through `STARSLASH_SOCKET` and `STARSLASH_TERMINAL_TOKEN`, which the
app's terminals set. An agent that starts its MCP servers with a reduced environment has to pass
these two through; otherwise every tool answers that the app is not reachable. Checked with a
script playing the client in an app terminal; not yet with a real Claude Code or Codex session.

Opening goes through Launch Services (bundle identifier from `Branding`), falling back to the app
that contains the CLI. Headless export does not launch the GUI. Exit codes are listed in
`starslash --help`. Paths with spaces, quotes, Unicode and leading hyphens are part of the P0
test set.

To put the command on your PATH: **StarSlash ▸ Install Command Line Tool…** in the app. It links
`~/.local/bin/starslash` to the tool inside the app (no administrator password), says whether a
new Terminal window will find it (and, if not, the line for `~/.zprofile`, with a Copy button),
and removes the link again from the same menu item. It never replaces a different program of
that name. From the repository, `Scripts/install-cli.sh` does the same (`--uninstall` removes
it). The app's own terminals have the command without installing it.

## Export and styles

Export runs Pandoc as a separate process (argument arrays, explicit working directory, staged
output, cancellation; nothing goes through a shell):

| Format | Route | Styled by |
|---|---|---|
| PDF | Pandoc → `xelatex` (default; `$PDF_ENGINE` or the UI can pick `lualatex`) | the style's `style.tex` |
| DOCX | Pandoc with a reference document | the style's `reference.docx` |
| HTML | Pandoc standalone HTML with embedded resources | the style's `style.css` (also used by the preview) |

The app has nine styles of its own (consultant, corporate, editorial, latte, nord, notheme,
obsidianite, swiss, tokyo; `Resources/Styles`, made by `Scripts/import-styles.sh` from an `mdx`
style library), so exports need no style files on the Mac. Your own styles go in your styles
folder: `~/Library/Application Support/StarSlash/Styles` unless Settings ▸ Export ▸ Choose
Folder… names another (`export.stylesFolder` in settings.json; `$STARSLASH_STYLE_LIBRARY` or the
command line's `--style-library` override it). It can be a folder of style folders or an `mdx`
library with a `styles/` folder and its own `mdx.lua`. A style of yours with a built-in style's
name replaces it; to make one, copy a built-in style's folder (Show Built-in Styles) into yours,
rename it and change it. The app only reads both:

```text
<folder>/mdx.lua                 shared Lua filter (optional for your folder: the built-in one is used)
<folder>/template.html           shared HTML template (optional)
<folder>/styles/<name>/style.tex, reference.docx, style.css, ...   (or <folder>/<name>/...)
```

The built-in styles show the document's `footer:` (front matter) at the bottom left of each page,
with the page numbers on the right; without one the footer has only the page numbers. A style of
your own can do the same: `\mdxfooter` in its `style.tex`, `var(--mdx-footer, "")` in its
`style.css` (`@page` margin boxes), `{{footer}}` in its `reference.docx` footer. The app's own
filter (`Resources/Styles/starslash.lua`) sets the first two, and the app fills in the third after
Pandoc. See [0010](docs/decisions/0010-built-in-styles.md).

Pandoc gets the same options as in `mdx`, plus `--citeproc` when the front matter names a
`bibliography:` (or has `references:`), so citations are formatted.

The style for a document is chosen as in `mdx`: explicit choice → the note's `mdx-style:` front
matter → `$MDX_STYLE` → `corporate` → the first available. CSS styling and PDF styling are
separate (`style.css` vs `style.tex`); the preview is not a PDF proof. See
[0003](docs/decisions/0003-pdf-engine-and-mdx-styles.md).

The styles right-align a table's last column, which suits amounts and percentages. The preview
does so only when that column holds numbers (a digit and no word, as the library's `mdx.lua`
decides for PDF, DOCX and HTML); a column of text stays left, and an alignment written in the
Markdown (`:--`, `:-:`, `--:`) always wins.

The Export pane (⇧⌘X) has a tick box per format, PDF ticked to start: tick several and one Export
writes each, beside the document under its name with each format's extension (Choose… picks
another folder and name). Files that would be replaced are asked about once, together, before
anything runs. Its Style cards start on the style the preview shows (Preview Style in the
activity bar) and follow it when you pick another, if that style can write every ticked format.
The two are tied: a card picked here is the preview's style too, so the preview shows what is
exported. The first card is the style used when none is picked ("From note (…)", or Default with
the library's default style; the preview then shows that style), and only the styles that can
write every ticked format are shown.

HTML export currently inlines MathJax from a CDN at export time (as `mdx` does), so that format
needs network access; the in-app preview does not.

## Dependencies

Pinned in `Package.resolved`:

| Package | Version | License |
|---|---|---|
| [swift-markdown](https://github.com/swiftlang/swift-markdown) | 0.9.0 | Apache-2.0 with Runtime Library Exception |
| [swift-cmark](https://github.com/swiftlang/swift-cmark) (cmark-gfm, via swift-markdown) | 0.9.0 | BSD-2-Clause (plus MIT-style notices for derived files) |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) | 1.8.2 | Apache-2.0 with Runtime Library Exception |
| [libghostty-spm](https://github.com/Lakr233/libghostty-spm) (Ghostty, embedded terminal) | 2.2.2026120701 | MIT (Ghostty: MIT) |
| [DisplayLink](https://github.com/Lakr233/DisplayLink) (via libghostty-spm) | 3.0.1 | MIT |

Bundled preview assets (pinned in `Resources/Preview/ASSETS.lock` with SHA-256):

| Asset | Version | License |
|---|---|---|
| KaTeX (JS, CSS, fonts) | 0.19.1 | MIT |
| Mermaid | 12.4.1 | MIT |

External tools, discovered at runtime and **not bundled**: Pandoc (GPL-2.0-or-later), a TeX
distribution (`xelatex`/`lualatex`), the Ghostty app (optional external terminal). Full notices:
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Repository layout

```text
Sources/StarSlashCore/   shared core: Documents, Workspace, Markdown, Search, Export, Support
Sources/StarSlashApp/    SwiftUI/AppKit app: App, Explorer, Editor, Palette, Search, Preview, Terminal
Sources/starslash/       CLI (Swift Argument Parser)
Tests/StarSlashCoreTests/
Resources/Preview/       preview template, CSS, JS and vendored KaTeX/Mermaid
Resources/App/           Info.plist template
Scripts/                 build, package, install, asset fetch, icon
StarSlash-icon.svg       app icon source (macOS grid); StarSlash.icns is generated from it
Artwork/original/        the icon artwork as supplied, unchanged
Fixtures/                Markdown test corpus (Fixtures/generated/ is not committed)
docs/                    decisions and P0 status
```

Working on this repository with an AI agent: read [AGENTS.md](AGENTS.md).
