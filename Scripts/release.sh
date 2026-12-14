#!/usr/bin/env bash
# Publishes a release on GitHub (ADR 0012): builds StarSlash VERSION signed with the keychain's
# Developer ID, has Apple notarize the app and the disk image (both stapled), signs the image for
# the app's updates, and creates release vVERSION on the repository's Releases page with
# StarSlash-VERSION.dmg, its .sha256 and its .sig. Installed copies find it as the latest release.
#
#   Scripts/release.sh VERSION [--notes FILE]
#
#   VERSION        1.2.3, newer than the last release's tag
#   --notes FILE   what's new (Markdown), put above the install steps in the release's text
#
# Needs: a clean `main` that is pushed; GitHub's `gh` signed in (gh auth login); the update
# signing key in the keychain (Scripts/update-signing.sh), the one Branding.updatePublicKey is
# for; a "Developer ID Application" certificate in the keychain (SIGN_IDENTITY picks one of
# several) and notarytool's credentials (NOTARY_PROFILE, default starslash-notary; README ▸
# Releases). The tag is made by GitHub together with the release, so a failed run leaves nothing
# behind.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BRANDING="$ROOT/Sources/StarSlashCore/Support/Branding.swift"
branding_value() { sed -n "s/^[[:space:]]*public static let $1 = \"\([^\"]*\)\".*/\1/p" "$BRANDING" | head -n 1; }
PRODUCT="$(branding_value productName)"
REPO="$(branding_value releasesRepository)"
PUBLIC="$(branding_value updatePublicKey)"
fail() { echo "error: $*" >&2; exit 1; }

VERSION=""
NOTES=""
while (($#)); do
  case "$1" in
    --notes) NOTES="${2:?--notes needs a file}"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) fail "unknown option $1" ;;
    *) [[ -z "$VERSION" ]] || fail "one version only"; VERSION="$1"; shift ;;
  esac
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "give the version as 1.2.3 (see --help)"
[[ -z "$NOTES" || -f "$NOTES" ]] || fail "no notes file $NOTES"
TAG="v$VERSION"

# --- Is everything in place? -------------------------------------------------------------------
command -v gh >/dev/null || fail "GitHub's gh is needed: brew install gh, then gh auth login"
gh auth status >/dev/null 2>&1 || fail "gh isn't signed in: gh auth login"
[[ -n "$PUBLIC" ]] || fail "Branding.updatePublicKey is empty: Scripts/update-signing.sh create, then put its public key there"
[[ "$(Scripts/update-signing.sh public-key)" == "$PUBLIC" ]] \
  || fail "the keychain's update signing key isn't the one Branding.updatePublicKey is for"
identities="$(security find-identity -v -p codesigning)"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$(sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' <<<"$identities")"
  SIGN_IDENTITY="${SIGN_IDENTITY%%$'\n'*}"
fi
[[ -n "$SIGN_IDENTITY" && "$identities" == *"\"$SIGN_IDENTITY\""* ]] \
  || fail "no valid Developer ID Application certificate in the keychain (README ▸ Releases)"
export NOTARY_PROFILE="${NOTARY_PROFILE:-starslash-notary}"
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
  || fail "notarytool can't sign in with the keychain profile $NOTARY_PROFILE (README ▸ Releases)"
[[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || fail "release from main"
[[ -z "$(git status --porcelain)" ]] || fail "commit or put away the changes first"
git fetch -q --tags origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "main isn't the same as origin/main: push (or pull) first"
! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || fail "$TAG exists already"
latest="$(git tag --list 'v[0-9]*' | sed 's/^v//' | sort -V | tail -n 1)"
if [[ -n "$latest" ]] && [[ "$(printf '%s\n%s\n' "$latest" "$VERSION" | sort -V | tail -n 1)" != "$VERSION" || "$latest" == "$VERSION" ]]; then
  fail "$VERSION isn't newer than the last release, $latest"
fi

# --- Build, notarize, package, sign -----------------------------------------------------------
SIGN_IDENTITY="$SIGN_IDENTITY" VERSION="$VERSION" Scripts/build-app.sh
# The app is stapled before it goes into the image, so a copy dragged out opens offline too.
Scripts/notarize.sh "$ROOT/build/$PRODUCT.app"
Scripts/make-dmg.sh --notarize
DMG="$ROOT/build/$PRODUCT-$VERSION.dmg"
# Gatekeeper's own verdicts, as a downloaded copy gets them.
spctl --assess --type open --context context:primary-signature "$DMG" || fail "Gatekeeper refuses the disk image"
spctl --assess --type execute "$ROOT/build/$PRODUCT.app" || fail "Gatekeeper refuses the app"
Scripts/update-signing.sh sign "$DMG"
Scripts/update-signing.sh verify "$DMG"

# --- Publish ----------------------------------------------------------------------------------
NOTES_FILE="$(mktemp)"
trap 'rm -f "$NOTES_FILE"' EXIT
{
  if [[ -n "$NOTES" ]]; then cat "$NOTES"; echo; fi
  cat <<EOF
## Install

1. Download **${PRODUCT}-${VERSION}.dmg** below, open it and drag ${PRODUCT} to Applications. It
   is signed with a Developer ID and notarized by Apple, so it opens as any app you download.
2. Have ${PRODUCT} already? It updates itself: click **Update to ${VERSION}** in its status bar, or
   choose ${PRODUCT} ▸ Check for Updates….

macOS 15 or later, on a Mac with Apple Silicon. Export to PDF, Word and HTML needs Pandoc (and
LaTeX for PDF); the Export pane says what is missing, with the command to copy. More in the
README: [Install](https://github.com/${REPO}#install).

\`${PRODUCT}-${VERSION}.dmg.sha256\` is the disk image's SHA-256; \`.sig\` is the signature the app
checks before it installs an update.
EOF
} > "$NOTES_FILE"

gh release create "$TAG" "$DMG" "$DMG.sha256" "$DMG.sig" --repo "$REPO" --target "$(git rev-parse HEAD)" \
  --title "$PRODUCT $VERSION" --notes-file "$NOTES_FILE" --latest
git fetch -q --tags origin
echo "==> Released $PRODUCT $VERSION: https://github.com/$REPO/releases/tag/$TAG"
