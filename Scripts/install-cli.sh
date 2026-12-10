#!/usr/bin/env bash
# Optional, user-owned installation of the `starslash` command (PLAN.md §11). No sudo.
#
#   Scripts/install-cli.sh [--app PATH] [--prefix DIR]     install (symlink DIR/bin/starslash)
#   Scripts/install-cli.sh --uninstall [--prefix DIR]      remove that symlink
#
#   --app PATH    the StarSlash.app to link to. Default: the first that exists of
#                 /Applications/StarSlash.app, ~/Applications/StarSlash.app, <repo>/build/StarSlash.app
#   --prefix DIR  install into DIR/bin (default: ~/.local, i.e. ~/.local/bin/starslash)
#
# The link points at StarSlash.app/Contents/Helpers/starslash, so updating the app updates the
# command. Moving or deleting the app leaves a dangling link: re-run this script, or uninstall.
# An existing file at the destination is never replaced unless it is already the same link.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRANDING="$ROOT/Sources/StarSlashCore/Support/Branding.swift"
branding_value() {
  sed -n "s/^[[:space:]]*public static let $1 = \"\([^\"]*\)\".*/\1/p" "$BRANDING" | head -n 1
}
PRODUCT_NAME="$(branding_value productName)"
CLI_NAME="$(branding_value cliName)"
[[ -n "$PRODUCT_NAME" && -n "$CLI_NAME" ]] || { echo "error: could not read Branding.swift" >&2; exit 1; }
HELPER_SUFFIX="$PRODUCT_NAME.app/Contents/Helpers/$CLI_NAME"

APP=""
PREFIX="$HOME/.local"
UNINSTALL=0
while (( $# )); do
  case "$1" in
    --app) APP="${2:?--app needs a path}"; shift 2 ;;
    --prefix) PREFIX="${2:?--prefix needs a directory}"; shift 2 ;;
    --uninstall) UNINSTALL=1; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "error: unknown option $1" >&2; exit 2 ;;
  esac
done

if [[ "$(id -u)" == 0 ]]; then
  echo "error: do not run this as root; it installs into your own user directories" >&2
  exit 1
fi

PREFIX="${PREFIX%/}"
BIN_DIR="$PREFIX/bin"
LINK="$BIN_DIR/$CLI_NAME"

if (( UNINSTALL )); then
  if [[ -L "$LINK" ]]; then
    target="$(readlink "$LINK")"
    if [[ "$target" == *"/$HELPER_SUFFIX" ]]; then
      rm "$LINK"
      echo "Removed $LINK (was -> $target)"
      exit 0
    fi
    echo "error: $LINK points to $target, which is not a $PRODUCT_NAME helper; leaving it alone" >&2
    exit 1
  elif [[ -e "$LINK" ]]; then
    echo "error: $LINK is not a symlink installed by this script; leaving it alone" >&2
    exit 1
  fi
  echo "Nothing to remove: $LINK does not exist"
  exit 0
fi

if [[ -z "$APP" ]]; then
  for candidate in "/Applications/$PRODUCT_NAME.app" "$HOME/Applications/$PRODUCT_NAME.app" "$ROOT/build/$PRODUCT_NAME.app"; do
    if [[ -d "$candidate" ]]; then APP="$candidate"; break; fi
  done
  [[ -n "$APP" ]] || { echo "error: no $PRODUCT_NAME.app found; pass --app PATH" >&2; exit 1; }
fi
APP="$(cd "$APP" && pwd -P)"
HELPER="$APP/Contents/Helpers/$CLI_NAME"
[[ -x "$HELPER" && -f "$HELPER" ]] || { echo "error: $HELPER is missing or not executable" >&2; exit 1; }

if [[ -L "$LINK" ]]; then
  current="$(readlink "$LINK")"
  if [[ "$current" == "$HELPER" ]]; then
    echo "Already installed: $LINK -> $HELPER"
    exit 0
  fi
  echo "error: $LINK already exists and points to $current" >&2
  if [[ "$current" == *"/$HELPER_SUFFIX" ]]; then
    echo "       (another $PRODUCT_NAME copy). Run with --uninstall first to switch." >&2
  else
    echo "       It is not a $PRODUCT_NAME command; remove or rename it yourself if you want to replace it." >&2
  fi
  exit 1
elif [[ -e "$LINK" ]]; then
  echo "error: $LINK already exists and is a different command; not overwriting it" >&2
  exit 1
fi

# Warn (do not fail) if another `starslash` would shadow or be shadowed on PATH.
existing="$(command -v "$CLI_NAME" 2>/dev/null || true)"

mkdir -p "$BIN_DIR"
ln -s "$HELPER" "$LINK"
echo "Installed $LINK -> $HELPER"

if [[ -n "$existing" && "$existing" != "$LINK" ]]; then
  echo "warning: another '$CLI_NAME' is already on your PATH at $existing; whichever comes first in PATH wins" >&2
fi
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "note: $BIN_DIR is not on your PATH. Add this line to ~/.zshrc:"
     echo "      export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac
echo "Uninstall with: $0 --uninstall${PREFIX:+ --prefix \"$PREFIX\"}"
