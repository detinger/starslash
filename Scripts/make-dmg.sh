#!/usr/bin/env bash
# Packages build/StarSlash.app into a compressed drag-to-Applications disk image.
#
#   Scripts/make-dmg.sh [--build] [--skip-verify]
#
#   --build        run Scripts/build-app.sh first (extra environment, e.g. SCRATCH_PATH, is passed on)
#   --skip-verify  do not run `hdiutil verify` on the result
#
# Output: build/StarSlash-<version>.dmg (UDZO, volume name StarSlash) and a .sha256 file next to it.
# The image contains the app and a symlink to /Applications. It is ad hoc signed only: it is a
# local/test container, not a notarized public release (that is a P5 step, see README.md).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUILD_FIRST=0
VERIFY=1
for arg in "$@"; do
  case "$arg" in
    --build) BUILD_FIRST=1 ;;
    --skip-verify) VERIFY=0 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "error: unknown option $arg" >&2; exit 2 ;;
  esac
done

PRODUCT_NAME="$(sed -n 's/^[[:space:]]*public static let productName = "\([^"]*\)".*/\1/p' \
  "$ROOT/Sources/StarSlashCore/Support/Branding.swift" | head -n 1)"
[[ -n "$PRODUCT_NAME" ]] || { echo "error: could not read Branding.productName" >&2; exit 1; }

if (( BUILD_FIRST )); then "$ROOT/Scripts/build-app.sh"; fi

APP="$ROOT/build/$PRODUCT_NAME.app"
[[ -d "$APP" ]] || { echo "error: $APP not found; run Scripts/build-app.sh first" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$ROOT/build/$PRODUCT_NAME-$VERSION.dmg"
rm -f "$DMG" "$DMG.sha256"

# Stage outside the repository: if it is in an iCloud Drive/File Provider folder, the provider adds
# Finder info to bundle folders, which would end up in the image and break signature checks.
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/$PRODUCT_NAME-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

# ditto preserves the signature and symlinks; then drop extended attributes (FinderInfo,
# provenance, File Provider tags), none of which are part of the signature.
ditto "$APP" "$STAGING/$PRODUCT_NAME.app"
xattr -cr "$STAGING/$PRODUCT_NAME.app"
codesign --verify --deep --strict "$STAGING/$PRODUCT_NAME.app" || {
  echo "error: $APP is not validly signed (was it built with --skip-sign?)" >&2; exit 1; }
ln -s /Applications "$STAGING/Applications"

hdiutil create -volname "$PRODUCT_NAME" -srcfolder "$STAGING" -ov -format UDZO -quiet "$DMG"
if (( VERIFY )); then
  hdiutil verify -quiet "$DMG"
  echo "hdiutil verify: OK"
  MOUNT="$STAGING/mnt"
  mkdir -p "$MOUNT"
  hdiutil attach -nobrowse -readonly -noautoopen -quiet -mountpoint "$MOUNT" "$DMG"
  if codesign --verify --deep --strict "$MOUNT/$PRODUCT_NAME.app"; then
    echo "codesign --verify (inside the image): OK"
    hdiutil detach -quiet "$MOUNT"
  else
    hdiutil detach -quiet "$MOUNT" || true
    echo "error: the app inside $DMG fails codesign --verify" >&2
    exit 1
  fi
fi

(cd "$ROOT/build" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
echo "==> $DMG ($(du -h "$DMG" | cut -f1))"
