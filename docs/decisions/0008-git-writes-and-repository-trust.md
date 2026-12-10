# ADR 0008 — Git commands that change a repository, and repository trust

- **Status:** Adopted (2026-12-09).
- **Scope:** Git worktree workspaces ([spec](../specs/WORKTREE-SPEC.md),
  [plan](../specs/WORKTREE-PLAN.md)) and later Git writes (stage, commit, branches, remotes).
  Extends [ADR 0007](0007-git-status.md), which keeps Git read-only.

## Context

ADR 0007 runs only read-only Git commands, with options that stop a repository's configuration from
running commands (`GitStatus.safetyArguments`). Worktrees need Git to change the repository
(`git worktree add`, `git worktree remove`), and later features need stage and commit.

Commands that check files out or commit run the repository's hooks. Checked on 2026-12-09 with
Apple Git 2.54.0 and Homebrew Git 2.56.1 on a temporary repository with a `post-checkout` hook:
`git worktree add` ran the hook; with `-c core.hooksPath=/dev/null` it did not. Hooks live in the
repository (or a path its config names), so a downloaded folder could run code as soon as the app
creates a worktree in it, which AGENTS.md invariant 5 forbids.

## Decision

1. A Git command that changes a repository runs only on an explicit user action, never because a
   folder was opened, a workspace was switched or a file changed.
2. Such commands run through `ProcessRunner` with argument arrays (no shell; `--` before paths,
   `--end-of-options` before refs), `-c core.fsmonitor=false -c submodule.recurse=false`, and
   `-c core.hooksPath=/dev/null` unless the user has marked the repository trusted.
   Commands that check files out keep `.gitattributes` in force: 0007's `--attr-source=<empty
   tree>` would write wrong files (checked 2026-12-09: a `*.txt eol=crlf` file came out with LF,
   and `git status` did not notice). The risk attributes carry, a filter program, comes from the
   repository's own config, so an untrusted repository whose local config (with its includes:
   `git config --local --includes --get-regexp '^filter\.'`; without `--includes` a filter in an
   included file was missed) defines a filter is refused until the user trusts it.
3. Trust is per repository (keyed by its canonical common Git directory), stored machine-locally,
   shown in the UI, and revocable. Trusting enables the repository's hooks for these commands; it
   does not run setup scripts by itself (those stay separate, explicit actions).
4. Never by default: `--force`, deleting a branch together with its worktree, `prune`, `reset`,
   discarding changes, force-push. Each is a separate action with its own confirmation.
5. Listing and inspection (`worktree list`, `rev-parse`, `status`, `log`, `show`) remain under 0007
   and need no trust.
6. No repository data in iCloud Drive (user decision, 2026-12-09). The app never creates a worktree
   (or, later, clones a repository) in iCloud Drive, and offers no worktree actions for a
   repository that is itself there; it says why and suggests moving the repository to a local
   folder. A location counts as iCloud Drive when it, or for a folder not yet created its nearest
   existing parent, has `URLResourceValues.isUbiquitousItem == true`. Checked on 2026-12-09: true
   for `~/Library/Mobile Documents/com~apple~CloudDocs` and, with Desktop & Documents sync on, for
   `~/Documents`, `~/Desktop` and folders inside them; nil for `~/Developer`. Read-only status
   (0007) still works for such a repository.

7. **The repository's own settings** are `$GIT_DIR/config`, `config.worktree` (with
   `extensions.worktreeConfig`) and the files they include, read in one pass with
   `git config --list --show-scope --includes -z`, keeping the `local` and `worktree` scopes
   (`GitRepositoryConfig`). Every trust check reads them: `--local` alone missed
   `config.worktree` (review, 2026-12-09).
8. **Filters stay off where attributes are off.** `--attr-source` keeps `.gitattributes` out, but
   Git still reads `$GIT_DIR/info/attributes` (and `core.attributesFile`), which can select a filter
   the repository defines. Checked 2026-12-09 with Git 2.56.1: `* filter=evil` there made the
   automatic `git status` run `filter.evil.clean`, against invariant 5. Status, and every command run
   with attributes off in an untrusted repository (commit, unstage, branch and stash commands,
   removing a worktree), gets each of the repository's filters switched off: empty `clean`,
   `smudge` and `process`, `required=false`, given as `GIT_CONFIG_COUNT` entries (a `-c` argument
   cannot hold a name with `=` in it). A name that is not UTF-8 cannot be switched off by name, so
   such a config shows no status and allows no command. Status reads that only need the
   repository's own view use `--ignore-submodules=dirty`, so Git runs nothing inside submodules
   (the automatic status already uses `=all`); only removing a worktree looks into them.
9. **Pushing** names one branch and its destination on the command line and never forces: the
   remote's push refspecs play no part, and with `remote.<name>.mirror` set Git refuses. The
   destination is the one `git push` would choose under `push.default` (`simple` by default: the
   upstream only when its branch has the same name). A push to a repository on this Mac (a path or
   `file://`, among all of a remote's push URLs) needs trust, since the receiving repository runs
   its own hooks and Git does not pass `core.hooksPath` on to it. Every step of a cherry-pick,
   revert or rebase (skip and abort too), and aborting a merge, needs the same trust as starting
   one: each writes files.
10. **Hooks in config** (`hook.<name>.command` and `.event`, Git 2.54 and later) are not reached by
    `core.hooksPath=/dev/null` (checked 2026-12-09 with Apple Git 2.54.0: a `pre-commit` one ran).
    An untrusted repository whose own config has any `hook.` key is refused every changing
    command until it is trusted.
11. **An operation in progress is the folder's too.** Its files in the Git directory can make
    Continue or Skip run programs: `exec` lines in `rebase-merge/git-rebase-todo` or
    `sequencer/todo`, and a merge strategy that is not built in (`git-merge-<name>`, which may be
    a path into the worktree). In an untrusted repository these wait for trust
    (`GitIntegration.plannedPrograms`). The to-do lists are matched on bytes as Git parses them
    (a combining mark after `exec ` hid the word from Swift's text splitting), and the strategy
    in `sequencer/opts` is read with `git config -f` (a one-line `[options] strategy = …` escaped
    a hand-written parser); an options file Git cannot parse counts as a program.
12. **A push sends what it names, nothing more.** Branch and tag pushes pass `--no-follow-tags`
    (with `push.followTags`, a local annotated tag the pushed commits reach went along), and
    `core.alternateRefsCommand`, which fetch runs for a repository with alternates, is one of the
    programs that wait for trust.
13. **Signing is the user's to set up.** Besides signing programs, the repository's own
    `commit.gpgSign`, `tag.gpgSign`, `tag.forceSignAnnotated`, `push.gpgSign`, `gpg.format` and
    `user.signingKey` wait for trust (`GitRunner.isSigning`): with them a downloaded folder could
    make the user's own gpg or ssh-keygen sign with a key it picks. The user's global signing
    configuration applies as usual. A lightweight tag is never signed, so it needs none of this.
    An operation in progress can keep a signing key of its own (`gpg-sign` in `sequencer/opts`,
    `rebase-merge/gpg_sign_opt`): Continue and Skip wait for trust then (`plannedPrograms`).
14. **A branch named is that branch.** Git looks a short name up as `$GIT_DIR/<name>`,
    `refs/<name>` and a tag before the branches, and a local branch before a remote one of the
    same name, and only warns. Merge, its preview and rebase check what the name resolves to
    (`GitRunner.requireBranch`) and refuse anything but the branch; a tag is never created with
    a branch's name.

Points 7 to 14 come from security reviews of the Git work on 2026-12-09.

## Consequences

- Worktree creation works in any repository; projects that depend on a `post-checkout` hook
  (e.g. to install dependencies) get it only after the user trusts the repository.
- The trust state is one more piece of machine-local state (AppPaths), never inside the repository.
- Commit (later) with hooks off skips `pre-commit` checks in untrusted repositories; the commit UI
  must say so.
