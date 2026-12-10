# Git Worktrees & Persistent Agent Workspaces

## Implementation specification for a native Swift macOS editor

### 1. Instructions to Claude Code

Inspect the existing repository before making changes. Identify the SwiftUI/AppKit architecture, editor and document models, terminal engine (including any Ghostty integration), process ownership, Git integration, persistence, file browser, and keyboard shortcut system. Reuse existing components and conventions. Do not replace the editor or terminal engine merely to implement this feature. Document architectural findings, propose a staged implementation, and implement and test each stage. Do not assume APIs exist: verify the installed Git and terminal engine interfaces. Preserve existing non-Git folder and Markdown editing workflows.

### 2. Objective

Build a native, worktree-aware development environment where a user can run Claude Code, Codex, shells, builds and tests concurrently in separate Git worktrees and instantly switch the visible editor context without interrupting any running process.

**Core invariant:** one repository has multiple worktree workspaces; each workspace owns independent editor state and zero or more terminal sessions. Switching workspaces changes presentation, not process ownership or Git checkout.

### 3. Domain architecture

```mermaid
flowchart TD
    A[Application] --> R[Repository registry]
    R --> W1[Main worktree]
    R --> W2[Feature worktree A]
    R --> W3[Feature worktree B]
    W2 --> E[Editor state and file explorer]
    W2 --> G[Git status and diff]
    W2 --> T[Terminal session collection]
    T --> C[Claude Code]
    T --> D[Codex]
    T --> S[Shell / build / test]
```

Recommended services (adapt names to the existing code):

| Service | Responsibility |
|---|---|
| RepositoryRegistry | Canonical repository identity and discovery |
| WorktreeManager | List, create, validate, remove and reconcile worktrees |
| WorkspaceStore | Active workspace, per-worktree editor and layout state |
| TerminalManager | App-scoped terminal ownership and process lifecycle |
| GitService | Asynchronous Git commands, status, diff and integration |
| FileWatcher | Worktree-scoped external change detection |
| AgentIntegration | Optional structured agent events and notifications |
| PersistenceStore | Versioned durable metadata and restoration |

Use stable workspace IDs rather than branch names or tab indices. Resolve repository identity using the canonical Git common directory (`git rev-parse --git-common-dir`, with absolute path resolution). A linked worktree may have a `.git` file rather than a directory. Do not assume the first listed worktree is on `main`.

Illustrative Swift models, not mandatory replacements for existing types:

```swift
struct WorktreeWorkspace: Identifiable, Codable {
    let id: UUID
    let repositoryID: UUID
    var rootURL: URL
    var displayName: String
    var branch: String?
    var headOID: String?
    var editorState: WorkspaceEditorState
    var terminalIDs: [UUID]
    var activeTerminalID: UUID?
}

struct TerminalDescriptor: Identifiable, Codable {
    let id: UUID
    let workspaceID: UUID
    var title: String
    var initialDirectory: URL
    var profileID: String?
}
```

Runtime terminal handles, PTYs, processes and surfaces must be separate from Codable metadata. A persisted PID is not proof that a session is still alive. Use MainActor for UI state and appropriate actors or serialized services for mutable process/Git state. Avoid blocking the main thread.

### 4. Git worktree discovery and lifecycle

Discover worktrees using `git worktree list --porcelain -z`; parse NUL-delimited records, including detached HEAD, bare, locked and prunable states. Handle spaces, Unicode and unusual valid paths. Detect unsupported Git versions and provide a clear error or tested fallback. Refresh on application activation, explicit refresh and relevant Git changes. Reconcile externally created, moved or deleted worktrees without silently losing local UI state.

Examples (invoke via argument arrays, not interpolated shell commands):

```bash
git -C /path/repo worktree list --porcelain -z
git -C /path/repo worktree add -b feature/editor /path/worktrees/editor HEAD
git -C /path/repo worktree add /path/worktrees/existing existing-branch
git -C /path/worktrees/editor status --porcelain=v2 -z
git -C /path/repo worktree remove /path/worktrees/editor
```

Creation UI: name, existing or new branch, explicit base ref, destination preview, optional terminal profile and optional setup command. Validate branch names with Git, reject path collisions, detect branches already checked out, and show actionable errors. Default base should be the selected workspace HEAD, visibly displayed and editable. Never silently copy uncommitted changes or secrets into a new worktree. Offer explicit opt-in setup for ignored files and dependencies.

Default managed storage: a configurable local directory outside the main working tree, e.g. `~/Projects/.worktrees/<repository-id>/<workspace-name>`. Do not move existing worktrees automatically. Do not synchronize active Git metadata through iCloud by default.

Removal must check dirty state (including untracked files), unsaved editor buffers, active processes, locks and unmerged commits. Never force-remove or delete branches by default. Separate remove-worktree and delete-branch actions. Require explicit confirmation for destructive operations. If external deletion occurs, mark workspace unavailable and preserve unsaved buffers for recovery. Do not automatically prune Git metadata.

### 5. Instant workspace switching

A switch must not execute `git checkout` or `git switch`. It selects an already existing directory and its stored context. Restore file explorer root, open tabs, active document, cursor/selection, scroll positions, unsaved buffers, preview mode, search scope, Git status/diff, terminal layout and selected terminal. Key document buffers by workspace ID plus canonical file identity, not relative filename alone.

Keep the previous workspace alive. Cancel or invalidate stale asynchronous UI updates using workspace IDs or generation tokens. Lazy-load expensive views, cache lightweight state, and avoid re-indexing the entire repository on every switch. Target visible context switching within 100 ms for warm workspaces on the development machine; measure separately from asynchronous Git refresh and disk indexing.

### 6. Persistent terminal sessions

This is a P0 requirement. A terminal belongs to exactly one workspace; a workspace can have many terminals. TerminalManager must outlive SwiftUI views and window/tab selection. Each session has a stable ID, initial working directory, profile, runtime handle, lifecycle status and optional agent association.

- Create sessions with the worktree root as initial CWD, or an explicitly selected subdirectory.
- Preserve the running shell, foreground process, PTY, terminal state and scrollback across workspace switches and terminal panel visibility changes.
- Switching or hiding a view must not send SIGHUP, terminate a child, close its PTY or restart an agent.
- Support terminal tabs, rename, close, new terminal and horizontal/vertical splits where the current engine supports them.
- Continue draining terminal output when hidden; bound retained scrollback and avoid unnecessary rendering.
- Restore focus and terminal dimensions when reattached. Avoid duplicate keyboard input or simultaneous attachment to incompatible surfaces.
- Show the actual current directory when the engine or shell integration can reliably report it. A shell can `cd` outside its initial worktree; do not silently reassign ownership.
- Closing a running session requires confirmation; distinguish hiding, closing a view, terminating a process and deleting a workspace.

#### Ghostty integration

Inspect the actual embedded Ghostty/libghostty version and surface lifecycle. If a surface owns the PTY/process, retain the surface across view changes rather than assuming it can be destroyed and recreated independently. If the engine supports separable sessions, retain the session and attach/detach render views. Avoid undocumented APIs and avoid creating a second PTY for a process already owned by Ghostty. Validate AppKit view reparenting, focus, resize, rendering and background output empirically.

#### Application restart

P0 guarantees persistence while the application process is alive, not after quitting. Persist descriptors and layout on exit; restore closed sessions as stopped/restartable, never falsely mark them running. P2 may introduce tmux-backed sessions or a separate supervised daemon if true survival across application exit is required. Verify compatibility with the chosen terminal engine before implementing this. Do not automatically restart agents on launch.

### 7. Agent workflows

Support terminal profiles for Claude Code (`claude`), Codex (`codex`), default shell, build/test and custom commands. Detect executables in the configured shell environment, including GUI launch PATH differences. Show missing executable errors. Do not hardcode API keys, copy credentials, bypass approval prompts or automatically enable unrestricted permissions.

Allow the user to create a worktree and launch an agent from one workflow. The user selects task, branch/base, agent profile and optional setup. Agent prompts must be passed through a safe, supported invocation mechanism, not concatenated into shell code. Interactive approval remains in the agent terminal.

Multiple agents may run in one worktree, but warn that they share its files and index. Recommend separate worktrees for independent coding tasks. Git worktrees are not security sandboxes: agents can access other directories according to OS permissions. Any actual isolation is a separate feature.

Agent status model: unknown, idle, running, awaiting input, completed, failed, stopped. Use supported structured hooks/events when available; process exit alone cannot establish task success, and a live interactive CLI does not imply active generation. Label inferred status accordingly. Optional global dashboard shows workspace, agent, terminal, elapsed time, last event and dirty status; clicking an entry switches and focuses its session. Completion notifications must not expose sensitive prompt/output content by default.

### 8. File watching and editor consistency

Use existing file observation infrastructure or macOS FSEvents/appropriate watchers. Scope updates by workspace; coalesce bursts from agents and builds. Exclude expensive generated directories from indexing where appropriate, without hiding Git changes. Handle atomic file replacement, rename, deletion, symlinks and external Git operations.

For clean buffers, reload externally modified files while preserving cursor where possible. For dirty buffers, never silently overwrite either version: show conflict/reload/compare/save-as options. Detect file changes before saving to avoid clobbering agent edits. Inactive workspace updates must not mutate the active editor state.

### 9. Git integration and resource conflicts

Display per-worktree staged, unstaged and untracked changes; support diffs and explicit staging/commit. Refresh shared refs across sibling worktrees. Serialize conflicting Git mutations where appropriate and handle Git lock errors. Provide explicit integration workflow: inspect changes, run tests, commit, select target, then merge/cherry-pick/rebase as appropriate. Never auto-merge, force-push, reset or discard changes. Detect conflicts and expose resolution workflow. Worktrees isolate working files, not eventual merge conflicts.

Each workspace may require independent dependency installs, virtual environments, build output directories, databases and dev-server ports. Provide optional user-configured setup/cleanup profiles and environment overrides; never execute arbitrary repository scripts without approval. Use distinct build directories where the build system requires them. Shared caches are allowed only when the relevant tool supports concurrent access safely.

### 10. Native macOS UX

Use existing visual language; do not redesign unrelated screens. Add a compact worktree section to the sidebar or existing workspace selector. Show name, branch, dirty indicator, terminal count, and reliable agent activity. Include context menu actions: switch, reveal in Finder, new terminal, open agent, copy path, refresh, remove. Provide a global quick switcher with fuzzy search and keyboard navigation. Display the active worktree and branch in the status bar. Terminal panel shows only the active workspace's sessions by default; global dashboard exposes background sessions.

Suggested shortcuts (verify conflicts and make configurable):

| Shortcut | Action |
|---|---|
| Cmd+Shift+W | Worktree quick switcher (only if not already reserved) |
| Cmd+Option+Left/Right | Previous/next workspace |
| Cmd+Option+N | New worktree |
| Cmd+J | Toggle terminal panel |
| Cmd+Shift+J | New terminal in active workspace |

Preserve normal folder mode for non-Git documents. Support multiple repositories without mixing worktree state. Respect accessibility, VoiceOver labels, keyboard focus and existing macOS appearance settings.

### 11. Persistence and security

Reuse existing persistence technology where practical; otherwise use versioned Codable storage or SQLite under Application Support. Persist workspace IDs, paths, repository mapping, tab/layout state, terminal descriptors and last active workspace. Use atomic writes and migration tests. Store credentials only through appropriate existing secure mechanisms; do not persist raw environment variables or terminal transcripts by default. Handle stale paths, permission denial, security-scoped bookmarks where applicable, and unavailable external volumes. Do not silently weaken macOS sandboxing or signing requirements.

### 12. Delivery stages

| Stage | Priority | Deliverable |
|---|---|---|
| 0 | P0 | Existing architecture audit, API verification, implementation plan |
| 1 | P0 | Repository discovery, worktree registry and safe lifecycle |
| 2 | P0 | Independent editor state and instant switcher |
| 3 | P0 | Persistent terminal ownership, multiple sessions and background output |
| 4 | P0 | File watching, Git status, persistence and recovery |
| 5 | P1 | Agent profiles, launch workflow, notifications and dashboard |
| 6 | P1 | Review/integration UX, split layouts and performance polish |
| 7 | P2 | Optional cross-quit sessions and advanced orchestration |

Do not begin P2 until the P0 acceptance tests pass. Keep changes incremental and reviewable. Report files changed, design decisions, tests run and known limitations after each stage.

### 13. Acceptance tests

Use temporary Git repositories and deterministic shell processes for integration tests; do not depend on paid agent APIs. Supplement with manual Ghostty/UI tests and actual agent smoke tests when available.

- [ ] Discover main and linked worktrees, including detached HEAD, locked and missing worktrees.
- [ ] Create new/existing branch worktrees; reject duplicate checkout and path collision safely.
- [ ] Open the same relative filename in two worktrees and preserve independent buffers and selections.
- [ ] Run a counter or long-running process in worktree A; switch to B repeatedly; return to A and verify the same process, continued output and scrollback.
- [ ] Run at least two terminals in A and two in B; verify independent CWD, input routing and output.
- [ ] Hide/show the terminal panel and switch editor tabs without terminating any session.
- [ ] Run an agent in each of two worktrees and verify both continue during switching (manual smoke test).
- [ ] Edit a file externally in an inactive workspace; verify correct refresh and no active-workspace corruption.
- [ ] Modify a dirty editor buffer externally; verify conflict handling without data loss.
- [ ] Block unsafe worktree removal with dirty files, unsaved buffers or running sessions.
- [ ] Restore workspace metadata after restart; do not misrepresent stopped processes as live.
- [ ] Verify non-Git folder mode, multiple repositories, paths with spaces and Unicode.
- [ ] Verify no shell injection through names, paths or prompts.
- [ ] Measure warm switching latency and background CPU/memory with at least five worktrees and ten terminals.
- [ ] Verify Git and terminal errors are visible, actionable and do not corrupt workspace state.

### 14. Definition of done

The user can create multiple worktrees of one repository, launch Claude Code or Codex independently in each, attach additional shells/build terminals, switch worktrees with a keyboard shortcut, and return to exactly the prior editor and terminal context while all background processes continue uninterrupted. Git operations remain explicit and safe. Existing editor functionality remains intact.

**Non-negotiable principle:** switching a workspace is a UI context operation, not a Git checkout or terminal lifecycle operation.
