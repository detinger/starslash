# Worktree workspaces: stage 0 audit and plan

Stage 0 of [WORKTREE-SPEC.md](WORKTREE-SPEC.md): what the app has today, what was verified, and the
staged plan. Audit of `main` at 9dca0b2 (2026-12-09).

## 1. Findings

### App shell and state

- One main window (`Window(id: "main")`). `WorkspaceModel` (`Sources/StarSlashApp/App/WorkspaceModel.swift`,
  ~1,400 lines, `@MainActor @Observable`, `WorkspaceModel.shared`) holds **one flat context**: `roots`
  (several folders, VS Code multi-root), `sessions` (all open tabs), `activeSessionID`, `cursor`,
  per-document outlines/statistics/problems, and the services: `editors` (EditorRegistry),
  `preview` (one PreviewController), `terminals` (TerminalManager), `git` (GitState), `search`,
  `fileIndex`, `directoryCache`, `backlinks`, and one `FSEventsWatcher` over all roots.
- Persistence is UserDefaults: `roots`, `openDocuments`, `activeDocument`, layout (sidebar width
  and mode, preview, panel height), recents, favorites, last exports. Unsaved text goes to
  `RecoveryStore` (machine-local, AppPaths). No versioned store yet.
- Restore: `restoreOpenDocuments()` reopens tabs; files on unavailable volumes are kept for the next
  launch, deleted ones offer recovery.

### Documents and editor

- `DocumentSession` (StarSlashCore) is keyed by standardized file URL; one per file. The same
  relative path in two worktrees is two absolute paths, so **independent buffers, undo and
  selections already follow** (EditorRegistry keeps a text view and undo stack per session).
- External changes: coordinated compare-and-save and reconciliation (`reconcileAll`), dirty-buffer
  conflicts keep both versions (P0 invariant 1). This is what the spec's §8 asks for; it needs
  scoping by workspace, not a new mechanism.
- Caveat for identity: Git reports canonical paths (`/private/var/…`), the app's URLs may not be
  (`/var/…`, `/tmp`). `standardizedFileURL` does not resolve symlinks, and
  `URL.resolvingSymlinksInPath()` maps `/private/var/…` back to `/var/…`, so neither matches Git.
  Canonicalize with `realpath` (`GitWorktrees.canonicalPath`, as `PreviewAccessPolicy` does), once,
  at discovery; found by the stage 1a integration test.

### Terminal (the spec's P0 risk)

- libghostty-spm 2.2.2026120701 (pinned), `AppTerminalView` with the `.exec` backend: **the
  surface owns the PTY and the login shell** (docs/decisions/0005-terminal.md).
- `TerminalManager` is already app-scoped (owned by `WorkspaceModel`, not by a view); a
  `TerminalSession` is destroyed only by `close`/`terminateAll`/shell exit (`destroy()` sets
  `controller = nil`, then `SessionReaper` reaps the tty).
- Verified in the wrapper source (`AppTerminalView+Lifecycle.swift`, `viewDidMoveToWindow`): on
  reattach it **reuses the existing surface** (only rebuilds when none exists), precisely so that
  SwiftUI detaching a view does not discard scrollback. `TerminalPanel` already swaps the active
  tab's view in and out of one container; the other tabs' shells keep running. So "switching
  workspaces never touches the process" needs ownership and filtering, not a new terminal layer.
- Not yet verified: CPU of detached surfaces with streaming output (on detach the wrapper marks the
  window visible; `setSurfaceVisible(false)` exists to stop rendering), and reattaching into a
  *different* container after a workspace switch. Both are stage 3 manual/empirical checks.
- Current directory: the pwd delegate already updates `TerminalSession.workingDirectory` (shell
  integration). No splits, no rename yet.

### Git

- Read-only by [ADR 0007](../decisions/0007-git-status.md): `GitStatus.safetyArguments`
  (`--no-optional-locks`, `core.fsmonitor=false`, empty attribute source) on every call; executable
  `GitStatus.gitExecutable()`: Homebrew Git when installed, else Apple's (via `xcode-select -p`);
  run through `ProcessRunner` (argument arrays, timeouts).
- `GitState.refresh(roots:)` runs `status --porcelain=v1 -z --branch` per root, debounced.
- Worktree interface verified on this Mac with Apple Git 2.54.0 and Homebrew Git 2.56.1, on a temp
  repository with a linked, a detached (path with space and "é"), a locked ("on usb") and a deleted
  worktree: `git worktree list --porcelain -z` output is identical in both. Records are NUL-separated
  `key value` fields ending with an empty field: `worktree <path>`, `HEAD <oid>`,
  `branch refs/heads/<name>` or `detached`, optional `bare`, `locked [reason]`,
  `prunable <reason>`. A linked worktree has a `.git` *file* (`gitdir: …/.git/worktrees/<name>`);
  `git rev-parse --path-format=absolute --git-common-dir` gives the shared `.git` from any of them.
- `git worktree add` checks out files and so runs the repository's `post-checkout` hook. App-run
  lifecycle commands must pass `-c core.hooksPath=/dev/null` unless the repository is trusted
  (AGENTS.md invariant 5). This is the reason for the decision record in §3.

### Shortcuts

- Defined in the app (StarSlashApp.swift and others): ⌘B/I/K/N/O/P/S/T/W, ⌘0/+/−, ⌘/, ⌘1–⌘4
  (layouts), ⌥⌘1–⌥⌘6 (heading levels), ⌥⌘0, ⇧⌘B/E/F/H/N/O/P/S/V/X, ⌥⌘S/V/W/X, ⌥⇧⌘C, ⌥⇧F,
  ⌃G, ⌃⇧G, ⌃\`, ⌃⇧\`, ⌃⌘↑/↓, ⌃Tab, ⌃⇧Tab, F8, ⇧F8.
- ⇧⌘W (spec: quick switcher) is not defined by the app but is the macOS convention for Close
  Window. Decided (2026-12-09): the quick switcher uses ⌃⌘W. ⌘J, ⇧⌘J, ⌥⌘N and ⌥⌘←/→ are free.
  All of them go through the planned keybindings registry (TODO.md) so they can be changed.

## 2. Design

**A workspace is a context, `WorkspaceModel` stays the owner.** Rather than one model per worktree
(which would duplicate the services and the window wiring), keep the global stores and add
ownership:

```text
WorkspaceModel
  workspaces: [Workspace]            id, kind (.folder | .worktree(repositoryID)), roots, branch/HEAD
  activeWorkspaceID
  sessions: [DocumentSession]        all open documents; each has workspaceID
  context[workspaceID]               tab order, active tab, explorer expansion, search query,
                                     sidebar mode, active terminal, panel visible
  terminals.sessions                 each has workspaceID; panel shows the active workspace's
  git[workspaceID]                   status per worktree; refs refreshed for siblings
```

- **Folder mode is a workspace** (`.folder`) holding today's roots, so non-Git use is unchanged and
  existing UserDefaults migrate into it on first launch.
- **Switch** = set `activeWorkspaceID`, show that context (tabs, explorer root, preview of its
  active document, its terminals). No Git command, no process signal. Async results carry the
  workspace ID (and existing revision tokens) and are dropped when stale.
- **Watching**: one FSEvents stream over all workspace roots, events routed by path prefix;
  reconciliation is per `DocumentSession`, so inactive workspaces update their own buffers without
  touching the visible editor.
- **Repository identity**: canonical absolute `--git-common-dir`; workspaces of one repository are
  grouped under it. Repository ID is a stable UUID mapped to that path in the store.
- **Store**: `workspaces.json` (versioned Codable, atomic write) in Application Support via
  `AppPaths`: workspace IDs, roots, repository mapping, per-workspace tabs/layout, terminal
  descriptors (title, initial directory, profile). Never PIDs or transcripts; restored terminals
  are "stopped", not running.

## 3. Decisions needed before writing to Git

[ADR 0008](../decisions/0008-git-writes-and-repository-trust.md): Git commands that change
a repository (`worktree add/remove`, later stage/commit) run only on an explicit user action, with
hooks off (`core.hooksPath=/dev/null`) plus 0007's safety arguments, unless the user has marked the
repository trusted; never force, never delete a branch together with its worktree. Listing
(`worktree list`, `rev-parse`) stays read-only and is allowed now.

## 4. Stages

| Stage | Scope | Tests |
|---|---|---|
| 1a | StarSlashCore `GitWorktrees`: parse `worktree list --porcelain -z`, list, repository identity | unit: fixtures of the verified output; integration: temp repos with linked/detached/locked/missing, spaces and Unicode |
| 1b | `add` (new/existing branch, base ref, collision and checked-out checks, destination and repository not in iCloud Drive), `remove` with dirty/untracked/unsaved/running/locked checks; hooks off unless trusted | temp repos; injection cases in names and paths |
| 2 | Workspace model and store, folder-mode migration, per-workspace tabs/explorer/search, switcher (palette scope + ⌥⌘←/→), status bar branch | unit for store and migration; same filename in two worktrees; switch latency measurement |
| 3 | Terminal ownership per workspace, filtered panel, detached surfaces not rendering, ⇧⌘J new terminal | manual Ghostty checklist: counter running across switches, 2+2 terminals, hide/show panel; CPU with 10 terminals |
| 4 | Watching and Git status per workspace, sibling ref refresh, unavailable worktree handling, restart restore | external edit in inactive workspace; dirty-buffer conflict; deleted worktree keeps buffers |
| 5 | Agent profiles, launch from New Worktree…, attention (bell, OSC 9/777, Dock), Terminals dashboard | unit: quoting, profile commands, program lookup, activity transitions; debug snapshots of running / wants attention (hidden) / exited |
| 6–7 | Review/integration; cross-quit sessions | per spec |

Stage 1a is done: `StarSlashCore/Workspace/GitWorktrees.swift` (`parse`, `list`, `commonDirectory`,
`canonicalPath`) with `GitWorktreesTests` (verified output of both Gits; a real temporary repository
with linked, detached, locked and deleted worktrees, a path with a space and "é", and a folder
outside any repository). ADR 0008 was adopted on 2026-12-09, so stage 1b can start.

Stage 1b is done in core: `StarSlashCore/Workspace/GitWorktreeChanges.swift` (`add`, `remove`,
`isInICloudDrive`) with `GitWorktreeChangesTests` on temporary repositories. `add` takes a new
branch with a base, an existing branch, or a detached HEAD; it refuses a destination that exists (a
dangling link included) or lies inside a worktree, invalid branch names (`-x`, `--help`, `a..b`,
`@{-1}`, `x.lock` …), an existing or already checked-out branch, an unknown base, and, unless the
repository is trusted, filter drivers in its config (includes followed). The new branch starts at
the base's resolved commit, so no upstream is set. Hooks run only when trusted; checkout honours
`.gitattributes` (a CRLF test). `remove` refuses the main, a locked or a missing worktree, changes
(untracked included), commits only a detached HEAD reaches, and ignored files unless the caller
consents (Git deletes them without `--force`); it never forces, prunes or deletes the branch.
Unsaved buffers and running terminals are the app's checks, made before calling `remove` (stage
2/3). Trust is a parameter for now; where it is stored and how it is granted comes with the UI.

Stage 2 is done for editor state. Core: `WorkspaceState` (`workspaces.json`, version 1, atomic
writes; an unreadable or newer file is set aside as `.unreadable-<date>`, never overwritten;
migration from the former UserDefaults `roots`/`openDocuments`/`activeDocument`, which stay in place)
and `WorkspaceSwitcher` (entries: workspaces, then worktrees without one), with
`WorkspaceStateTests` (migration, ownership by deepest folder, the same file name in two worktrees,
removal, round trip, set-aside). App: `WorkspaceModel` keeps every open document (`allSessions`)
with its owning workspace; `sessions`, `roots` and the active tab are the shown workspace's. Each
workspace keeps its tabs, active document and search query; its documents reopen the first time it
is shown. A file inside another workspace's folders opens there. Switcher: palette mode `~`
(⌃⌘W), ⌥⌘←/→, Go ▸ Close Workspace, registered in `KeyCommand.catalog`; choosing a worktree without a
workspace creates one. The status bar shows the workspace (when there is more than one entry) and
the branch, also without an open document. Explorer expansion is per folder path, so it is per
worktree already. Checked in debug snapshots on a temporary repository with two worktrees (one
locked and detached): tabs, active document and branch come back after switching there and back;
a switch took 4–7 ms (stderr timing, debug build). Not yet: the terminal panel still shows every
terminal (stage 3); only the shown workspace's folders are watched and Git-refreshed (stage 4);
⌃⌘W pressed by hand.

Worktree actions in the UI (`StarSlashApp/App/WorktreeActions.swift`): Go ▸ New Worktree… (⌥⌘N, also
the last row of the switcher) opens a sheet for a new branch from a base (default: the shown
worktree's branch) or an existing branch that no worktree has, in `<repo>.worktrees/<branch>` beside
the repository by default (`GitWorktrees.suggestedLocation`) or a chosen folder; the result opens as
a workspace. Go ▸ Remove Worktree… acts on the shown workspace's linked worktree: refused while a
document in it is unsaved or a terminal's directory is inside it, then confirmed, then Git's checks;
ignored files need a second confirmation; the branch is kept and the workspace closes. Trust (ADR
0008 point 3): asked for when a repository's config defines filters, stored per canonical common Git
directory in UserDefaults (machine-local), listed and revocable in Settings ▸ General ▸ Trusted
repositories; trusted repositories run their hooks. Seen in a debug snapshot (the sheet); creating
and removing through the sheet and the dialogs has not been clicked through by hand yet.

Stage 3 is done: each terminal belongs to the workspace it was opened in (`TerminalSession.workspaceID`);
the panel shows the shown workspace's terminals and remembers each workspace's active one; a
workspace without terminals offers New Terminal instead of starting one. Closing a workspace closes
its terminals (asking once if programs run); Remove Worktree… is refused while the workspace has
terminals. The switcher shows each workspace's terminal count. Finding: the wrapper treats a view
without a window as visible (`viewDidMoveToWindow` calls `setWindowVisible(true)`), so a detached
surface kept drawing; `TerminalSurfaceHost` now calls `setSurfaceVisible(false)` when a surface
leaves the panel (tab or workspace switch, panel hidden) and `true` when it returns. Measured on this
Mac (debug build, a terminal flooding output, `ps %cpu` of the app, 1 s samples): shown ≈100–108 %;
switched away 24–27 % with hiding, 110–117 % without (STARSLASH_DEBUG_KEEP_DETACHED_VISIBLE=1); the
remaining cost is Ghostty consuming the output. The program's counter kept advancing while hidden
(129 288 → 224 443 in 6 s), and switching back reattached the same surface, drawing current output,
in under 2 ms. ⇧⌘J was not added: New Terminal already has ⌃⇧\`. Not yet: terminals do not survive a
restart (stage 4 restores them as stopped descriptors); hand checks with an interactive shell
(typing, focus, resize after a switch).

Stage 4 is done. Watching: one FSEvents stream over every workspace's folders and the
repositories' common Git directories (found by `refreshWorktrees`); events are routed by path, so
changes in an inactive workspace update the explorer cache but do not re-index the shown one, and
changes under a Git directory refresh the shown status and the worktree list (debounced). Open
documents of every workspace already follow external edits through their file presenters, which do
not depend on the watched folders. Checked: switching the shown linked worktree's branch from a
terminal outside the app changed the status bar within seconds (its HEAD lives in the main
repository's `.git/worktrees/`, which the former roots-only watcher did not see). Unavailable
worktrees: the switcher marks a workspace whose folders are gone ("folder missing"); showing it
says so and keeps its open documents; nothing is pruned or recreated. Restart: each workspace's
terminals are stored at quit (`WorkspaceState.TerminalRecord`: title and directory, never output or
processes) and come back as stopped tabs offering Start Shell There or Close; nothing starts by
itself. Since stage 5 a record also keeps its profile, so an agent's stopped tab offers Start
<agent> There as well (a new session, started by the user; the spec forbids restarting agents by
itself), and saved titles lose the spinner characters agents put in front. Checked by quitting normally and relaunching. Git status is computed for the shown
workspace only; other workspaces show their branch from the worktree list.

Stage 5 is done, with the limits below. Profiles (`StarSlashCore/Agents/TerminalProfiles.swift`):
Shell, Claude Code (`claude`), Codex (`codex`) and the user's own command lines (Settings ▸ General
▸ Terminal; build/test commands are custom profiles), stored in UserDefaults. A profile names a
program, nothing else: no prompt, key or approval-skipping flag. Programs are found the way the
user's terminal finds them (`ShellProgramLocator`: the login shell, interactive, runs
`command -v -- "$1"` with the name as an argument, so a Finder launch's short PATH does not matter;
about 0.15 s, found `claude` and `codex` in /opt/homebrew/bin here); a missing one is an alert that
says so. Ghostty runs a surface's command as `exec -l <command>` in a shell, so every argument is
single-quoted (`TerminalProfile.commandLine`, tested against `/bin/sh`). Launch workflow: New
Worktree… has "Then open" (nothing, or a profile), which opens a terminal with that profile in
the new worktree; starting a second agent in a workspace that already has one asks first. No task
prompt is passed: the spec allows it only through a supported invocation mechanism, and the user
types it in the agent's own terminal, where its approval prompts stay. Status
(`AgentActivity`): running, wants attention, exited, all inferred and labelled so (the Terminals
view's footer and each row's tooltip); a live process is not called working and an exit is not
called success. "Exited" comes from the terminal's processes (checked every 2 s; the agent's
output stays readable). "Wants attention" comes from the bell and from OSC 9 / OSC 777
notifications, cleared when the terminal is shown. Finding: the terminal library drains Ghostty's
app mailbox (bell, notifications, titles, exits) only while some surface is in a window and the app
is active, so a terminal in a hidden workspace, or any terminal while another app was in front,
reported nothing until shown, and a full mailbox can stall a program's output. `TerminalManager`
now ticks the controller itself every 0.5 s in those cases; in a debug run with the agent's
workspace hidden, its bell and its OSC 9 arrived 0.4 s after the library suspended its wakeups
(before: never). Notification: the Dock icon bounces once when an agent wants attention while the
app is in the background; no text from the terminal is shown anywhere. Dashboard: the Terminals
view (activity bar, badge with the number wanting attention) lists every terminal of every
workspace by workspace, with branch, unsaved documents, state and time since start; clicking one
shows its workspace and focuses it. Checked in debug snapshots: a fake agent shown as running,
as wanting attention while its workspace was hidden (badge 1), and as exited. Not done: structured
agent events (none are used; the states stay inferred), the time of the last event, macOS
notification banners, and a run with a real agent by hand.

After stage 5: the Explorer has a Worktrees section (`Explorer/WorktreesSection.swift`) listing
every worktree of the shown folder's repository, however it was made (the app, an agent, `git
worktree add`), refreshed by the watcher on the shared Git directory. Each row shows the folder,
branch or detached commit, lock, missing folder, unsaved documents and terminals with the agent
state; clicking shows it, and its menu has Reveal in Finder, Copy Path, a terminal of any
profile, Refresh and Remove Worktree… (which shows the worktree first). The header has refresh
and New Worktree….

Stage 6, first part (stage and commit): `StarSlashCore/Workspace/GitChanges.swift` reads the
staged and unstaged side of each path (`git status --porcelain=v1`), stages (`add -A`), unstages
(`restore --staged`, or `rm --cached` before the first commit) and commits (`commit -m`, the
message as an argument), under ADR 0008: `--literal-pathspecs` and `--` (a file named `*.md` is
only that file), hooks off unless trusted, and in an untrusted repository nothing is staged when
its own config defines filters, nor committed when it sets up signing (signing programs, or
signing switched on or keyed by the repository: ADR 0008 point 13);
a held `index.lock` is reported, never removed. Tested on temporary repositories (names with
spaces, Unicode, a leading dash and `*`; a pre-commit hook that runs only when trusted; an evil
clean filter that never runs). The Source Control view groups Merge Conflicts, Staged Changes and
Changes, with + / −, Stage All / Unstage All, a commit box (⌘↩) that says when hooks are off,
and the last commit made. Writes run one at a time (`WorkspaceModel.gitWrite`), and a repository
that needs trust is asked about, then the action retried. Checked in the app with a debug hook
that stages everything and commits.

Stage 6, second part (integration): `StarSlashCore/Workspace/GitMerge.swift` previews a merge
(`rev-list`/`log target..source`, `diff --name-only target...source`, `merge-base --is-ancestor`)
and merges in the target branch's worktree (`merge --no-ff` or `--ff-only`, `--no-edit`, no
editor), refusing a target with uncommitted changes, a merge already in progress, and, untrusted,
the repository's own filters, merge drivers and signing programs. Conflicts leave the merge in
progress (`MERGE_HEAD`; `GitStatus` reads it with the Git directory from the same `rev-parse`);
`abort` is its own confirmed action. Tested on temporary repositories: preview, fast-forward,
up to date, merge commit, refused fast-forward, conflict → in progress → abort, dirty target, an
evil merge driver that never runs. The app: Merge “branch” into… (Worktrees section, Source
Control ⋯) opens a sheet with target, method and the incoming commits; unsaved documents in the
target block it; conflicts offer Show Conflicts; Source Control shows the merge banner, Merge
Conflicts, Commit Merge (prefilled, disabled while conflicts remain) and Abort Merge…; staging a
file that still has conflict markers asks first. Checked in debug snapshots (the sheet with two
incoming commits, a conflicted merge). Not done: cherry-pick and rebase, a side-by-side conflict
editor.

Measured 2026-12-09 (spec §13: five worktrees, ten terminals), debug build, M-series Mac, with
`STARSLASH_BENCH=out.json` (`App/DebugBenchmark.swift`): a repository with a main and four linked
worktrees, each shown as a workspace with README.md open, the preview on and two shells; 25
switches, each timed through `switchWorkspace` plus the window's layout and drawing: median
6.9 ms, 90th percentile 7.8 ms, slowest 9.1 ms. Then 10 s idle: the app process used 0.05 % CPU
(hidden terminals are not drawn) and its memory footprint was 36.7 MB; the ten shells and
WebKit's processes are separate processes and not counted. Rerun after changes to switching.

Split layouts (the user's choice: the terminal beside the editor): `WorkspaceModel.panelPosition`
(bottom or right, with its own width) and `agentLayoutPanelPosition` (⌘4, right by default); View
▸ Move Panel (⌥⌘J), a button in the panel header, the palette and Settings ▸ General ▸ Layout. The
editor and the panel sit in one `AnyLayout` that turns between a column and a row, so neither is
rebuilt when the panel moves. Checked with a counting script: the panel moved at 5 s and the
count went on in the same process.

Split editor and split terminal: `StarSlashCore/Workspace/SplitPanes.swift` is the rule both use
(two panes, a focused one whose item is the active one, an item in one pane at most, closing a
shown item ends the split; `SplitPanesTests`). The editor (View ▸ Split Editor Right, ⌘\\) keeps
`WorkspaceModel.editorSplit`; a document never shows in both panes because its one `SessionEditor`
text storage is its buffer (AGENTS.md invariant 2). Each workspace stores its split as paths in
`workspaces.json` (optional `split`, older files read as before). The terminal panel (⇧⌘\\ or its
header button) keeps a split per workspace in `TerminalManager`, side by side below the editor and
stacked beside it, starting a second shell when there is one; nothing is signalled when splitting,
unsplitting or focusing. `ViewClaim` keeps a moved editor or terminal view in its newest host.
Checked in the app with the DebugSnapshot hooks (`STARSLASH_SNAPSHOT_SPLIT`, `_SPLIT_FOCUS`,
`_TERMINAL_FOCUS`): both splits, focus moving the preview and status bar, the split restored at
launch, terminals split below and beside. Not checked: real clicks, typing, dragging the
dividers, the shortcuts by hand, the macOS skin, and switching workspaces while split.
