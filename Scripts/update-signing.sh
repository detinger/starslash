#!/usr/bin/env bash
# The key the app's updates are signed with (ADR 0012): an Ed25519 key kept in your login
# keychain (service "starslash-update-signing"), never in the repository. The app has the public
# key built in (Branding.updatePublicKey) and installs only a disk image signed with this key.
#
#   Scripts/update-signing.sh create        make the key (once); prints the public key for Branding.swift
#   Scripts/update-signing.sh export        print the key, to move it to another Mac (keep it secret)
#   Scripts/update-signing.sh import        read a key (as `export` printed it) from standard input
#   Scripts/update-signing.sh public-key    print the keychain key's public key
#   Scripts/update-signing.sh sign FILE     write FILE.sig (base64 Ed25519 signature of FILE)
#   Scripts/update-signing.sh verify FILE   check FILE.sig against Branding.updatePublicKey
#
# Losing the key means installed copies can't take updates any more: they'd need the next version
# installed by hand, with a new public key in it. Keep a copy (`export`) somewhere safe.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRANDING="$ROOT/Sources/StarSlashCore/Support/Branding.swift"
branding_value() { sed -n "s/^[[:space:]]*public static let $1 = \"\([^\"]*\)\".*/\1/p" "$BRANDING" | head -n 1; }
SERVICE="starslash-update-signing"
ACCOUNT="$(branding_value bundleIdentifier)"
[[ -n "$ACCOUNT" ]] || { echo "error: could not read Branding.bundleIdentifier" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
tool() {
  if [[ ! -x "$WORK/UpdateSigning" ]]; then
    swiftc -O -o "$WORK/UpdateSigning" "$ROOT/Scripts/UpdateSigning.swift" 2>"$WORK/swiftc.log" \
      || { cat "$WORK/swiftc.log" >&2; echo "error: could not build Scripts/UpdateSigning.swift (is Xcode selected? see README)" >&2; exit 1; }
  fi
  "$WORK/UpdateSigning" "$@"
}
stored_key() { security find-generic-password -a "$ACCOUNT" -s "$SERVICE" -w 2>/dev/null; }
has_key() { security find-generic-password -a "$ACCOUNT" -s "$SERVICE" >/dev/null 2>&1; }
# Through `security -i`, so the key is on standard input, never in a process's arguments.
store_key() {
  [[ "$1" =~ ^[A-Za-z0-9+/=]+$ ]] || { echo "error: that isn't a key" >&2; exit 1; }
  printf 'add-generic-password -a %s -s %s -T /usr/bin/security -w %s\n' "$ACCOUNT" "$SERVICE" "$1" | security -i >/dev/null
  has_key || { echo "error: the key wasn't stored in the keychain" >&2; exit 1; }
}
need_key() { has_key || { echo "error: no update signing key in the keychain; run: $0 create (or import)" >&2; exit 1; }; }

case "${1:-}" in
  create)
    if has_key; then echo "error: there is a key already ($0 public-key shows it); not replacing it" >&2; exit 1; fi
    key="$(tool generate)"
    store_key "$key"
    echo "Stored the update signing key in the login keychain ($SERVICE)."
    echo "Public key, for Branding.updatePublicKey:"
    printf '%s' "$key" | tool public
    echo "Keep a copy of the key somewhere safe: $0 export"
    ;;
  export)
    need_key; stored_key ;;
  import)
    if has_key; then echo "error: there is a key already; not replacing it" >&2; exit 1; fi
    key="$(head -n 1 | tr -d '[:space:]')"
    printf '%s' "$key" | tool public >/dev/null || exit 1
    store_key "$key"
    echo "Stored. Public key: $(printf '%s' "$key" | tool public)"
    ;;
  public-key)
    need_key; stored_key | tool public ;;
  sign)
    file="${2:?sign needs a file}"; need_key
    stored_key | tool sign "$file" > "$file.sig"
    echo "Signed: $file.sig"
    ;;
  verify)
    file="${2:?verify needs a file}"
    public="$(branding_value updatePublicKey)"
    [[ -n "$public" ]] || { echo "error: Branding.updatePublicKey is empty" >&2; exit 1; }
    if tool verify "$file" "$(cat "$file.sig")" "$public"; then echo "Signature OK: $file"; else echo "error: $file.sig doesn't match Branding.updatePublicKey" >&2; exit 1; fi
    ;;
  *) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
