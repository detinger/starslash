#!/usr/bin/env bash
# Has Apple notarize an app or a disk image signed with a Developer ID, then staples the ticket to
# it, so Gatekeeper opens it on any Mac, offline too.
#
#   Scripts/notarize.sh PATH
#
#   PATH   build/StarSlash.app (sent as a zip) or a .dmg (sent as it is)
#
# Environment:
#   NOTARY_PROFILE   the notarytool credentials in the keychain (default: starslash-notary), made
#                    once with `xcrun notarytool store-credentials starslash-notary --apple-id …
#                    --team-id …` and an app-specific password. Nothing of it is in the repository.
#
# Waits for Apple's answer (usually a few minutes). When Apple refuses, its log says why and the
# script stops with an error; nothing is stapled.
set -euo pipefail

NOTARY_PROFILE="${NOTARY_PROFILE:-starslash-notary}"
TARGET="${1:-}"
case "$TARGET" in
  -h|--help|"") sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; [[ -n "$TARGET" ]]; exit $? ;;
esac
[[ -e "$TARGET" ]] || { echo "error: $TARGET not found" >&2; exit 1; }
TARGET="$(cd "$(dirname "$TARGET")" && pwd)/$(basename "$TARGET")"

codesign --verify --strict "$TARGET" 2>/dev/null || { echo "error: $TARGET isn't validly signed" >&2; exit 1; }
signature="$(codesign -dvv "$TARGET" 2>&1)"
[[ "$signature" == *$'\nAuthority=Developer ID Application'* ]] \
  || { echo "error: $TARGET isn't signed with a Developer ID (Apple notarizes only those)" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/notarize.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
case "$TARGET" in
  *.app) UPLOAD="$WORK/$(basename "$TARGET" .app).zip"
         ditto -c -k --keepParent "$TARGET" "$UPLOAD" ;;
  *.dmg) UPLOAD="$TARGET" ;;
  *) echo "error: give an .app or a .dmg" >&2; exit 2 ;;
esac

echo "==> Notarizing $(basename "$TARGET") (keychain profile $NOTARY_PROFILE)"
xcrun notarytool submit "$UPLOAD" --keychain-profile "$NOTARY_PROFILE" --wait \
  --output-format json > "$WORK/result.json" || true
status="$(plutil -extract status raw -o - "$WORK/result.json" 2>/dev/null || echo "no answer")"
id="$(plutil -extract id raw -o - "$WORK/result.json" 2>/dev/null || true)"
echo "    Apple's answer: $status${id:+ (submission $id)}"
if [[ "$status" != "Accepted" ]]; then
  cat "$WORK/result.json" >&2 2>/dev/null || true
  if [[ -n "$id" ]]; then
    echo "--- Apple's log:" >&2
    xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
  fi
  echo "error: $(basename "$TARGET") was not notarized" >&2
  exit 1
fi

xcrun stapler staple -q "$TARGET"
xcrun stapler validate -q "$TARGET"
echo "==> Notarized and stapled: $TARGET"
