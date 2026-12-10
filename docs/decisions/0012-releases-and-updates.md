# ADR 0012 — Releases on GitHub and updates in the app

- **Status:** Accepted (2026-12-10).
- **Scope:** TODO "Sharing the app with others". The disk image of PLAN.md §11, published; a
  narrow exception to "no downloads at runtime" (AGENTS.md).

## Context

The app is to be shared as a disk image. The repository is on GitHub (private for now, to be
made public), whose Releases page gives each version a page and a download, without a server of
our own. Users should get new versions from inside the app: a label to click, and the app
downloads and installs the update. The app is signed ad hoc, not with a Developer ID, so
Gatekeeper's check of a Developer ID signature can't tell a real update from a forged one.

## Decision

- **Releases** are made by `Scripts/release.sh VERSION` from a clean, pushed `main`: it builds
  the app, makes `StarSlash-VERSION.dmg` (`Scripts/make-dmg.sh`), signs it, and creates GitHub
  release `vVERSION` (with `gh`) holding the disk image, its `.sha256` and its `.sig`, with the
  install steps in its text. The README links to the latest release.
- **Signed updates.** The `.sig` is an Ed25519 signature (CryptoKit) of the disk image's bytes,
  made with a key kept in the developer's login keychain (`Scripts/update-signing.sh`; moved to
  another Mac with `export` and `import`). Its public key is built into the app
  (`Branding.updatePublicKey`). The app installs a disk image only when the signature matches,
  the app inside has the running app's bundle identifier and the release's version, and
  `codesign --verify --deep --strict` passes. Someone who could change the GitHub releases still
  can't get an update installed without the key. This is what Sparkle does with its EdDSA key;
  Sparkle itself isn't used, to add no framework (with its helper processes) to an app that is
  assembled by a script and signed ad hoc.
- **Checking.** Once a day at most (and from StarSlash ▸ Check for Updates… or Settings ▸
  Updates ▸ Check Now), the app asks GitHub's API for the latest release
  (`api.github.com/repos/detinger/starslash/releases/latest`). The request carries only
  `StarSlash/<version>` as its User-Agent. A newer release that is neither a draft nor a
  pre-release, with the disk image and its signature, shows **Update to …** in the status bar.
  Settings ▸ Updates switches the automatic check off. Development runs (no app bundle) never
  check.
- **Installing.** Clicking the label downloads the release to `~/Library/Caches/StarSlash/Updates`,
  checks it as above, and copies the app beside the running one as `.StarSlash-update.app`; the
  label becomes **Restart to Update**. When the app quits (that button, or any quit), a small
  shell script started in its own session waits for the app's process to end, moves the old app
  aside, moves the new one into its place (putting the old one back if that fails), deletes the
  old one and, after Restart to Update, opens the app again. The paths are the script's
  arguments, never part of its text. The copy carries no quarantine flag, so it opens without
  Gatekeeper's question. Quitting goes the usual way: unsaved documents and running terminal
  programs are asked about first.
- An app that runs from the disk image, from a translocated download, or from a folder it can't
  write to doesn't update itself: the status bar says so and offers the release page.

## Consequences

- While the repository is private, GitHub answers the check with "not found" and installed
  copies see no updates; they do once it is public.
- Losing the signing key ends updates for installed copies: the next version must be installed
  by hand and brings a new public key. Keep a copy of the key (`update-signing.sh export`).
- Releases are ad hoc signed, so a downloaded disk image's app needs **Open Anyway** (System
  Settings ▸ Privacy & Security) the first time. A Developer ID signature and notarization would
  remove that; planned, not decided (TODO).
- No delta updates: each update downloads the whole disk image (about 20 MB for 0.1.0).
