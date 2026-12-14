#!/usr/bin/env bash
# Builds StarSlash.app from the SwiftPM products and signs it ad hoc for local use.
#
#   Scripts/build-app.sh [--debug] [--skip-sign]
#
# Environment:
#   SCRATCH_PATH   SwiftPM build directory (default: .build)
#   VERSION        CFBundleShortVersionString (default: latest git tag "vX.Y.Z", else 0.0.1)
#   BUILD_NUMBER   CFBundleVersion (default: git commit count, else 1)
#   SIGN_IDENTITY  codesign identity (default: "-" = ad hoc). Scripts/release.sh gives the
#                  keychain's "Developer ID Application" one; notarization is Scripts/notarize.sh.
#   CHECK_BUNDLE_ID  only for checks: builds a copy with this identifier, so its defaults stay
#                  apart from the app's (default: Branding.bundleIdentifier)
#
# Output: build/StarSlash.app (rebuilt from scratch on every run; the script is idempotent).
#
# Layout (case-insensitive APFS cannot hold both "StarSlash" and "starslash" in one folder):
#   Contents/MacOS/StarSlash        GUI (SwiftPM product StarSlashApp, renamed)
#   Contents/Helpers/starslash      CLI (SwiftPM product starslash)
#   Contents/Resources/Preview/     Resources/Preview/** (template, JS, CSS, vendor KaTeX/Mermaid/Marp)
#   Contents/Resources/Styles/      Resources/Styles/** (the built-in export styles, mdx.lua, starslash.lua)
#   Contents/Resources/StarSlash.icns
#   Contents/Resources/THIRD_PARTY_NOTICES.md
#   Contents/Resources/*.bundle     SwiftPM resource bundles of dependencies (Ghostty terminfo etc.)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIGURATION=release
SIGN=1
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIGURATION=debug ;;
    --skip-sign) SIGN=0 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "error: unknown option $arg" >&2; exit 2 ;;
  esac
done

SCRATCH_PATH="${SCRATCH_PATH:-$ROOT/.build}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

# --- Branding: single source of truth is Branding.swift ------------------------------------
BRANDING="$ROOT/Sources/StarSlashCore/Support/Branding.swift"
branding_value() {
  local value
  value="$(sed -n "s/^[[:space:]]*public static let $1 = \"\([^\"]*\)\".*/\1/p" "$BRANDING" | head -n 1)"
  if [[ -z "$value" ]]; then
    echo "error: could not read Branding.$1 from $BRANDING" >&2
    exit 1
  fi
  printf '%s' "$value"
}
PRODUCT_NAME="$(branding_value productName)"
CLI_NAME="$(branding_value cliName)"
BUNDLE_ID="${CHECK_BUNDLE_ID:-$(branding_value bundleIdentifier)}"
for v in "$PRODUCT_NAME" "$CLI_NAME" "$BUNDLE_ID"; do
  [[ "$v" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "error: unexpected characters in branding value '$v'" >&2; exit 1; }
done

GUI_PRODUCT=StarSlashApp   # SwiftPM executable product names (Package.swift)
CLI_PRODUCT=starslash

# --- Version ----------------------------------------------------------------------------------
if [[ -z "${VERSION:-}" ]]; then
  VERSION="$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)"
  [[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || VERSION="0.0.1"
fi
if [[ -z "${BUILD_NUMBER:-}" ]]; then
  BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || true)"
  [[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || BUILD_NUMBER=1
fi
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "error: VERSION must look like 1.2.3" >&2; exit 2; }
[[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "error: BUILD_NUMBER must be numeric" >&2; exit 2; }

echo "==> $PRODUCT_NAME $VERSION ($BUILD_NUMBER), $BUNDLE_ID, $CONFIGURATION, scratch: $SCRATCH_PATH"

# --- Build ------------------------------------------------------------------------------------
SWIFT_FLAGS=(-c "$CONFIGURATION" --arch arm64 --scratch-path "$SCRATCH_PATH")
swift build "${SWIFT_FLAGS[@]}" --product "$GUI_PRODUCT"
swift build "${SWIFT_FLAGS[@]}" --product "$CLI_PRODUCT"
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"

for product in "$GUI_PRODUCT" "$CLI_PRODUCT"; do
  [[ -x "$BIN_DIR/$product" ]] || { echo "error: $BIN_DIR/$product was not built" >&2; exit 1; }
done
shopt -s nullglob
bundles=("$BIN_DIR"/*.bundle "$BIN_DIR"/*.resources)
shopt -u nullglob
# Dependency resource bundles (e.g. GhosttyKit_GhosttyTerminal.bundle: terminfo, shell
# integration) are copied to Contents/Resources/, where SwiftPM's Bundle.module accessor looks first
# (Bundle.main.resourceURL). Never put them at the bundle root: that breaks code signing.

# --- Assemble -----------------------------------------------------------------------------------
# The bundle is assembled and signed in a private temporary folder, then copied to build/.
# Reason: when the repository lives in an iCloud Drive / File Provider folder (e.g. ~/Documents
# with "Desktop & Documents" sync), the provider keeps adding com.apple.FinderInfo to bundle
# folders, which makes `codesign --verify` report "detritus" even though the signature is fine.
BUILD_DIR="$ROOT/build"
FINAL_APP="$BUILD_DIR/$PRODUCT_NAME.app"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/$CLI_NAME-app.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$PRODUCT_NAME.app"
CONTENTS="$APP/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Helpers" "$CONTENTS/Resources"

cp "$BIN_DIR/$GUI_PRODUCT" "$CONTENTS/MacOS/$PRODUCT_NAME"
cp "$BIN_DIR/$CLI_PRODUCT" "$CONTENTS/Helpers/$CLI_NAME"
chmod 755 "$CONTENTS/MacOS/$PRODUCT_NAME" "$CONTENTS/Helpers/$CLI_NAME"

# The template's leading <!-- ... --> comment documents the tokens; it is dropped from the output.
sed -e '/^<!--/,/^-->/d' \
    -e "s/@@PRODUCT_NAME@@/$PRODUCT_NAME/g" \
    -e "s/@@BUNDLE_ID@@/$BUNDLE_ID/g" \
    -e "s/@@VERSION@@/$VERSION/g" \
    -e "s/@@BUILD@@/$BUILD_NUMBER/g" \
    "$ROOT/Resources/App/Info.plist.template" > "$CONTENTS/Info.plist"
if grep -Eq '@@[A-Z_]+@@' "$CONTENTS/Info.plist"; then
  echo "error: unreplaced token in Info.plist" >&2; exit 1
fi
plutil -lint "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"

ICON=""
for candidate in "$ROOT/Resources/App/$PRODUCT_NAME.icns" "$ROOT/$PRODUCT_NAME.icns"; do
  if [[ -f "$candidate" ]]; then ICON="$candidate"; break; fi
done
if [[ -n "$ICON" ]]; then
  cp "$ICON" "$CONTENTS/Resources/$PRODUCT_NAME.icns"
else
  echo "warning: $PRODUCT_NAME.icns not found; the app will use the generic icon" >&2
fi

for bundle in "${bundles[@]}"; do
  ditto "$bundle" "$CONTENTS/Resources/$(basename "$bundle")"
done

# Shown read-only from About ▸ Acknowledgements.
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$CONTENTS/Resources/THIRD_PARTY_NOTICES.md"

if [[ -d "$ROOT/Resources/Preview" ]]; then
  rsync -a --delete --exclude '.DS_Store' "$ROOT/Resources/Preview/" "$CONTENTS/Resources/Preview/"
else
  echo "warning: Resources/Preview is missing; the preview will not have its assets" >&2
fi

if [[ -d "$ROOT/Resources/Styles/styles" ]]; then
  rsync -a --delete --exclude '.DS_Store' "$ROOT/Resources/Styles/" "$CONTENTS/Resources/Styles/"
else
  echo "warning: Resources/Styles is missing; the app will have no built-in export styles" >&2
fi

# Extended attributes (Finder info, quarantine) break code signatures.
xattr -cr "$APP"

# --- Sign ---------------------------------------------------------------------------------------
if (( SIGN )); then
  SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY" --options runtime)
  if [[ "$SIGN_IDENTITY" == "-" ]]; then SIGN_FLAGS+=(--timestamp=none); else SIGN_FLAGS+=(--timestamp); fi
  # Nested code first, then the bundle (no --deep: each piece is signed explicitly).
  codesign "${SIGN_FLAGS[@]}" --identifier "$BUNDLE_ID.cli" "$CONTENTS/Helpers/$CLI_NAME"
  codesign "${SIGN_FLAGS[@]}" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
  codesign --verify --strict "$CONTENTS/Helpers/$CLI_NAME"
else
  echo "warning: --skip-sign: the bundle is not signed and will not pass codesign --verify" >&2
fi

# --- Install into build/ ------------------------------------------------------------------------
mkdir -p "$BUILD_DIR"
rm -rf "$FINAL_APP"
ditto "$APP" "$FINAL_APP"
if (( SIGN )) && ! codesign --verify --deep --strict "$FINAL_APP" 2>/dev/null; then
  if xattr "$FINAL_APP" 2>/dev/null | grep -q 'com.apple.FinderInfo'; then
    echo "warning: $FINAL_APP verified before the copy, but its folder is managed by iCloud Drive/File" >&2
    echo "         Provider, which adds Finder info that \`codesign --verify\` rejects. The app runs locally;" >&2
    echo "         Scripts/make-dmg.sh strips it. To avoid it, keep the repository outside synced folders." >&2
  else
    echo "error: $FINAL_APP failed codesign --verify after copying" >&2
    exit 1
  fi
fi

echo "==> Built $FINAL_APP"
