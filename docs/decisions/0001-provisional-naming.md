# 0001. Provisional name "StarSlash" with centralized branding

- Date: 2026-12-08
- Status: Accepted. The name is official since [0006](0006-official-name.md); the branding rules here still apply.

## Context

The plan shortlisted names (a list since removed from PLAN.md); none is cleared (trademarks, domains, registries, App Store and
PATH collisions are unchecked beyond a limited web search, which found a game called Starslash).
Work must start before naming is settled, and renaming later must not touch the architecture.

## Decision

- Use the working name **StarSlash**, app bundle `StarSlash.app`, CLI `starslash`, and the
  placeholder bundle identifier `local.provisional.starslash` (not a domain the developer owns).
- Define every name-dependent identifier once, in
  `Sources/StarSlashCore/Support/Branding.swift`: product name, CLI name, bundle identifier,
  project folder `.starslash`, Application Support folder, URL scheme, icon accessibility label.
- Scripts read these values from `Branding.swift`; `Resources/App/Info.plist.template` uses
  placeholders. Swift code references `Branding`, never literals.
- The `*/` mark is artwork only, with the accessibility label "StarSlash". No slash or asterisk
  appears in bundle, file or command names.

## Consequences

- A rename is: edit `Branding.swift`, rename `StarSlash.icns`, update docs and the
  `starslash://` scheme literal in `Resources/Preview/preview.html`. The SwiftPM product names
  (`StarSlashApp`, `starslash`) and folder names would also be renamed for tidiness, but nothing
  depends on them at runtime.
- Changing the bundle identifier later orphans `UserDefaults`, Launch Services registrations and
  any future keychain items keyed to the old identifier; do it before a public release.
- The final reverse-DNS identifier must be based on a domain the developer controls (P5).
  Chosen 2026-12-10: `io.github.detinger.starslash` ([0011](0011-bundle-identifier.md)).
