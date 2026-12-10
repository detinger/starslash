# 0006. "StarSlash" is the official name

- Date: 2026-12-08
- Status: Accepted. Supersedes the "name remains provisional" part of
  [0001](0001-provisional-naming.md); its centralized-branding rules still apply.

## Context

0001 adopted StarSlash as a working name pending naming research. The developer
has now decided that StarSlash is the product's official name for the time being.

## Decision

- The product name is **StarSlash**, the app `StarSlash.app`, the CLI `starslash`, the project
  folder `.starslash`, the URL scheme `starslash://`.
- Branding stays centralized in `Sources/StarSlashCore/Support/Branding.swift`, so a future
  rename remains cheap.
- The bundle identifier stays the placeholder `local.provisional.starslash` for now. Changing it
  orphans the user's `UserDefaults` (settings, explorer folders) and Launch Services
  registrations, so it changes once, to a reverse-DNS identifier on a domain the developer
  controls, before a public release (P5). Done 2026-12-10:
  [0011](0011-bundle-identifier.md).

## Consequences

- Documentation calls StarSlash the product name, not a working name.
- Trademark/registry clearance (a game called Starslash exists) is still unchecked
  and should be done before a public release.
