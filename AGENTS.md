# AGENTS.md

Instructions for AI coding agents (Claude Code, Codex, Gemini CLI, ...) working in this repository.
Humans are welcome to read it too.

## Read first

- [PLAN.md](PLAN.md): product and engineering plan (requirements, phases, gates, risks).
- [ARCHITECTURE.md](ARCHITECTURE.md): module map, document safety model, preview/export pipelines,
  threading rules.
- [docs/P0-STATUS.md](docs/P0-STATUS.md): what has and has not been verified.
- [docs/decisions/](docs/decisions/): accepted decisions. Do not silently contradict one; propose a
  new decision record instead.

## Build and test

```sh
swift build                        # debug build, all targets
swift test                         # unit tests
swift run StarSlashApp             # run the GUI unbundled (quick checks only)
swift run starslash --help         # the CLI
Scripts/build-app.sh               # release build + build/StarSlash.app, ad hoc signed, verified
Scripts/make-dmg.sh                # build/StarSlash-<version>.dmg (needs the app built first)
Scripts/release.sh 1.2.3           # build, sign and publish a GitHub release (only when asked)
```

- If several agents build concurrently, give each its own SwiftPM build directory:
  `swift build --scratch-path <dir>` / `SCRATCH_PATH=<dir> Scripts/build-app.sh`.
- A change is not done until `swift build` and `swift test` pass with **no new warnings** in code
  you touched. For packaging changes, also run `Scripts/build-app.sh` and
  `codesign --verify --deep --strict build/StarSlash.app`.
- Do not launch GUI apps or open windows in automated runs unless the task asks for it.

## Language and concurrency

- Swift 6 language mode, complete strict concurrency, macOS 15+, Apple Silicon.
- UI state and `DocumentSession` are `@MainActor`. File I/O, parsing, directory listing and
  process I/O run off the main actor with cancellation. Never block the main thread.
- Do not silence concurrency diagnostics with `nonisolated(unsafe)`, `@preconcurrency` or
  `@unchecked Sendable` unless you add a comment proving the safety (locking, confinement).
- Background results carry the revision they were computed for; drop stale results.

## Invariants you must never weaken

These are product requirements, not style preferences (PLAN.md §6, §12):

1. **No silent data loss.** Every save is a coordinated compare-and-write against the last-read
   base (`CoordinatedFileIO.write`). Never add a write path that bypasses it, never "just
   overwrite" on conflict, never discard a dirty buffer or an external version without first
   storing it in `RecoveryStore`.
2. **One owner of document text** (`DocumentSession` + its `TextBuffer`). Views do not keep their
   own copies.
3. **Recovery, history, caches, logs and export staging stay machine-local** (`AppPaths`), never
   inside the user's synced folders.
4. **External processes** run with argument arrays and absolute executable paths, explicit cwd
   and environment, concurrent pipe draining and cancellation (`ProcessRunner`). No shell strings
   except for an explicitly requested shell task. Display commands are for copying only.
5. **Nothing executes automatically because a folder was opened** (tasks, Lua filters, defaults
   files, templates need explicit trust).
6. **Preview is untrusted content:** escape output, keep the CSP restrictive, no remote loads, no
   CDN, no general native bridge, file access limited to allowed roots.
7. **Exports never overwrite an existing destination without an explicit choice**, and are written
   atomically.
8. **The terminal requirement is embedded Ghostty.** Do not substitute another terminal and call
   the requirement done; any fallback is labelled as a fallback (see
   docs/decisions/0005-terminal.md).

If a task seems to require breaking one of these, stop and report instead.

## Branding is centralized

StarSlash is the official product name (docs/decisions/0006-official-name.md); the bundle
identifier is `io.github.detinger.starslash` (docs/decisions/0011-bundle-identifier.md) and must
not change again. The name, the CLI name, the bundle identifier, support/config
folder names and the URL scheme live only in `Sources/StarSlashCore/Support/Branding.swift`. Do not
hard-code them elsewhere in Swift code. `Scripts/*.sh` read them from that file, and
`Resources/App/Info.plist.template` uses placeholders. The only expected literal occurrences are
documentation, file names of shipped assets (`StarSlash.icns`) and the `starslash://` scheme in
`Resources/Preview/preview.html`, which must match `Branding.previewURLScheme`.

## Ownership and scope

- Several agents may work in parallel. Edit only the files your task assigns to you. If you need a
  change in a file owned by someone else, describe the change in your report instead of making it.
- `Package.swift` / `Package.resolved`: add or upgrade dependencies only when the task says so,
  pin exact versions, record the license in THIRD_PARTY_NOTICES.md and the reason in a decision
  record.
- `Resources/Preview/vendor/` is generated by `Scripts/fetch-preview-assets.sh` and checksummed in
  `ASSETS.lock`. Never hand-edit vendored files.
- `Resources/Styles/` (except `starslash.lua`, the app's own) is made by
  `Scripts/import-styles.sh` from an `mdx` style library, without its personal styles and without
  an institution's name. Don't hand-edit it: change the library and import again (ADR 0010).
  Styles named after companies ship under general names (corporate, consultant), renamed with
  the script's `--rename OLD=NEW`; don't write the old names anywhere in the repository.
- Do not commit, push, tag or create releases unless the user asks.

## Security and secrets

- Never commit secrets, tokens, certificates, provisioning profiles or notarization credentials.
  Signing material belongs in the Keychain or restricted CI storage.
- Do not add telemetry, network calls on file open, or downloads at runtime. The app must work
  offline (HTML export's MathJax inlining is a known, documented exception). The other is the
  update check (ADR 0012): one request to GitHub's API for the latest release, at most once a
  day and only when Settings ▸ Updates allows it; an update is installed only when its disk
  image is signed with the key in `Branding.updatePublicKey`. Don't widen either.
- The update signing key stays in the developer's keychain (`Scripts/update-signing.sh`); never
  print it into a log, a file in the repository or a commit.
- Do not install software (Homebrew, TeX, npm packages) as a side effect of a build or test.

## Honesty about status

Do not mark a P0 item, gate criterion or acceptance check as passed unless you ran the check and
can show the result. "Compiles" is not "works". If something could not be verified (e.g. the
two-Mac iCloud test), say so in docs/P0-STATUS.md.

## Style

- Small, focused types; doc comments state the contract and the PLAN section they implement.
- Prefer Foundation/AppKit APIs over new dependencies.
- Tests for core behaviour go in `Tests/StarSlashCoreTests`; fixtures in `Fixtures/` (large
  generated fixtures in `Fixtures/generated/`, which is git-ignored).
- Keep README.md, ARCHITECTURE.md and docs/P0-STATUS.md current when behaviour changes.
