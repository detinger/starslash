#!/usr/bin/env bash
# Generates large Markdown fixtures from Fixtures/standard.md for performance testing (PLAN.md §8, §10):
#   Fixtures/generated/large-100k.md  (~100 KB: key-to-display and preview latency targets)
#   Fixtures/generated/large-1m.md    (~1 MB: graceful degradation / preview throttling)
# Each part repeats the standard body under a numbered "# Dio N / Part N" heading. Footnote labels
# are made unique per part and image paths are rewritten so the documents export cleanly with Pandoc.
# Output is deterministic. Fixtures/generated/ is not committed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/Fixtures/standard.md"
OUT="$ROOT/Fixtures/generated"
mkdir -p "$OUT"

# Split front matter (first --- … --- block) from the body.
FRONT="$(awk 'NR==1 && $0=="---" {infm=1; print; next} infm {print; if ($0=="---") exit}' "$SOURCE")"
BODY="$(awk 'NR==1 && $0=="---" {infm=1; next} infm { if ($0=="---") infm=0; next } {print}' "$SOURCE")"

generate() {
    local target_bytes="$1" dest="$2" part=0 tmp
    tmp="$(mktemp "$OUT/.gen.XXXXXX")"
    {
        printf '%s\n' "$FRONT" | sed "s/^title: .*/title: \"StarSlash large fixture ($target_bytes bytes)\"/"
    } > "$tmp"
    while [ "$(wc -c < "$tmp")" -lt "$target_bytes" ]; do
        part=$((part + 1))
        {
            printf '\n# Dio %d / Part %d\n' "$part" "$part"
            printf '%s\n' "$BODY" \
                | sed -E "s/\[\^([A-Za-z0-9_-]+)\]/[^\1-p$part]/g" \
                | sed -E 's#\]\(images/#](../images/#g; s#\]\(README\.md\)#](../README.md)#g'
        } >> "$tmp"
    done
    chmod 644 "$tmp"
    mv "$tmp" "$dest"
    printf '%s: %d bytes, %d parts, %d lines\n' "${dest#"$ROOT"/}" "$(wc -c < "$dest")" "$part" "$(wc -l < "$dest")"
}

generate 100000 "$OUT/large-100k.md"
generate 1000000 "$OUT/large-1m.md"
