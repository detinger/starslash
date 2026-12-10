# ADR 0007 — Read-only Git status without running a folder's commands

- **Status:** Adopted (2026-12-09).
- **Scope:** PLAN §9 P4/P6 Git ("status and diffs first") and §12 (untrusted inputs). Covers the
  explorer's change letters, the branch in the status bar and the last commit in Local History.

## Context

The explorer shows VS Code's letters (M, A, D, R, U, !) for changed files and the status bar the
branch, from `git status`. The workspace may be any folder, including one from a download or an
archive with its own `.git` directory. A repository's `.git/config` can name commands that
`git status` runs by itself:

- `core.fsmonitor`: run on every status;
- a clean filter (`filter.<name>.clean`) for the files `.gitattributes` assigns to it: run when
  Git has to read a changed file again (same size, newer time).

Both were checked with Apple Git 2.54 and Homebrew Git 2.56: plain `git status` ran each.
VS Code avoids this with Workspace Trust (Git is off in untrusted folders).

## Decision

Run Git with options that switch those off (`GitStatus.safetyArguments`):

- `-c core.fsmonitor=false`;
- `--attr-source=<empty tree>`: attributes come from Git's empty tree, so no file has a filter.
  Needs Git 2.40 or later; an older Git refuses the option, and the explorer shows no status;
- `--ignore-submodules=all`: submodules (with their own configuration) are not entered;
- `--no-optional-locks`: status never writes the index, so it cannot cause the file-system event
  that would refresh it again.

File ▸ Local History also reads the last committed version (`git log -1` and
`git show HEAD:./file`) with the same options and `-c log.showSignature=false`: verifying a
signature would run the folder's configured `gpg.program`. `git show` of a file in a commit
applies no filters or textconv unless asked to.

Never use `/usr/bin/git` unless `xcode-select -p` succeeds: without the developer tools that stub
asks to install them. Homebrew's Git is preferred when present.

`GitStatusTests.runsNoCommandsFromTheRepository` builds such a repository and checks that
neither command runs.

## Consequences

- Status is read-only and safe to run on any folder, so it is on without a trust prompt. The
  Source Control side bar (2026-12-09) only lists that status and opens files or Local History;
  it runs no further Git command.
- With attributes ignored, a file whose clean filter would make it equal to the index (for
  example Git LFS pointers) can show as modified. Acceptable for a status letter.
- Commands that change a repository (commit, checkout …) are not offered; when they are, they
  need the trust model of PLAN §12.
