# 0002. SwiftPM build with a scripted app bundle

- Date: 2026-12-08
- Status: Accepted

## Context

The app is Swift 6 (SwiftUI + AppKit) for macOS 15+ on Apple Silicon, with a GUI and a CLI that
share a core library. PLAN.md §1 says "Xcode and Swift Package Manager". Most work is done by
command-line agents, which handle `Package.swift` and shell scripts well and `.xcodeproj` files
poorly (large, merge-conflict-prone, opaque). Xcode 27.2 is installed.

Alternatives considered:

1. **Xcode project (`.xcodeproj`)**: native bundle, asset catalogs, signing UI, entitlements;
   but a binary-ish project file that agents edit unreliably and that duplicates `Package.swift`.
2. **XcodeGen / Tuist**: generate a project from YAML/Swift; adds a tool dependency and still
   needs Xcode for the final build.
3. **SwiftPM + a packaging script** (chosen).

## Decision

- `Package.swift` is the single build definition: library `StarSlashCore`, executables
  `StarSlashApp` and `starslash`, tests `StarSlashCoreTests`; dependencies pinned in
  `Package.resolved`.
- `Scripts/build-app.sh` runs `swift build -c release --arch arm64`, assembles
  `build/StarSlash.app` (GUI → `Contents/MacOS/StarSlash`, CLI → `Contents/Helpers/starslash`,
  `Resources/Preview/**` → `Contents/Resources/Preview/`, icon, Info.plist from
  `Resources/App/Info.plist.template`), signs ad hoc with the hardened runtime (nested code first)
  and verifies with `codesign --verify --deep --strict` and `plutil -lint`.
- Runtime resources are copied by the script; SwiftPM resource bundles are not used.
- `Scripts/make-dmg.sh` makes a UDZO DMG with `hdiutil`; `Scripts/install-cli.sh` optionally
  symlinks the CLI into a user-owned `bin` directory.
- Developer ID signing, notarization (`notarytool`) and stapling are documented as P5 steps and
  are not performed by the scripts yet (`SIGN_IDENTITY` is the hook for them).

## Consequences

- Builds are reproducible from the command line and in CI without an Xcode project.
- The CLI cannot sit next to the GUI binary in `Contents/MacOS` (`StarSlash` vs `starslash`
  collide on case-insensitive APFS), hence `Contents/Helpers`.
- No asset catalog: the icon is a prebuilt `.icns`. No storyboard/XIB.
- Entitlements, app extensions (Quick Look, Share), embedded frameworks (e.g. Ghostty
  XCFramework) or Sparkle need explicit script support when they arrive; if that becomes
  unwieldy, revisit with option 2.
- `swift run StarSlashApp` runs the GUI unbundled for quick checks; features that depend on the
  bundle (Info.plist document types, icon, bundled preview assets) need the scripted `.app`.
