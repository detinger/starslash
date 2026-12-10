# ADR 0011 — Bundle identifier

- **Status:** Accepted (2026-12-10).
- **Scope:** Replaces the placeholder of [ADR 0001](0001-provisional-naming.md) and
  [ADR 0006](0006-official-name.md), before the first release on GitHub.

## Context

The app was `local.provisional.starslash`, a placeholder on no one's domain. macOS keys the
app's defaults, Launch Services registrations (the app for `.md` files), folder permissions and
keychain items to the bundle identifier, so it should change once, before others install the
app. Apple asks for reverse DNS on a domain the developer controls. The app's repository and its
releases are on GitHub, under the developer's account `detinger`, which gives the domain
`detinger.github.io` (GitHub Pages) without buying one.

## Decision

- The bundle identifier is **`io.github.detinger.starslash`** (the command-line tool's signing
  identifier is `io.github.detinger.starslash.cli`), set in `Branding.bundleIdentifier`.
- It doesn't change again. If the app ever moves to a domain of its own, the identifier stays.
- At launch, `DefaultsMigration` copies the defaults kept under the earlier identifiers
  (`Branding.earlierBundleIdentifiers`) into the new domain once, without replacing a key the
  new domain already has. settings.json, key bindings, workspaces, recovery copies and the
  styles folder are in Application Support's `StarSlash` folder, which doesn't depend on the
  identifier.

## Consequences

- On a Mac that ran the earlier builds: the app has to be chosen again as the app for Markdown
  files (Finder ▸ Get Info ▸ Open with ▸ Change All), and macOS asks again for access to
  protected folders (Documents, Desktop, iCloud Drive) the first time the app opens one.
- The earlier `local.provisional.starslash` defaults stay on disk, unused; delete them with
  `defaults delete local.provisional.starslash` once the new build has run.
