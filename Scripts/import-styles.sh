#!/usr/bin/env bash
# Usage: Scripts/import-styles.sh [--rename OLD=NEW]... [LIBRARY]
#
# Copies the general export styles from an mdx style library (default ~/dotfiles/mdx) into
# Resources/Styles, the styles built into the app (ADR 0010). The library itself is only read.
#
# Left out: the personal styles (EXCLUDED below, e.g. `course`, the FIPU courses' style).
# Copied: the styles in SHIPPED below. Any other style in the library stops the import (its name
# is printed), so a new one is looked at before it ships.
# Renamed: a library style named after a company ships under a general name. The old names are
# given on the command line, so they are written down nowhere in this repository:
# `--rename OLD=NEW` renames the style's folder, the name in every file that has it (case kept:
# old → new, Old → New) and the Word reference files' footer relationship (rIdOldFooter →
# rIdStyleFooter). NEW must be in SHIPPED.
# Changed on the way, so the copies carry no institution's name: the footer text of every style
# ("FIPU") becomes the document's `footer:` (empty without one):
#   style.tex       \mdx@textbf{FIPU}  → \mdx@textbf{\mdxfooter}, with \providecommand\mdxfooter{}
#   style.css       content: "FIPU"    → content: var(--mdx-footer, "")
#   reference.docx  <w:t>FIPU</w:t>    → <w:t>{{footer}}</w:t> (filled in after Pandoc)
#   docx.json       "footer": "FIPU"   → "footer": "{{footer}}"
# Resources/Styles/starslash.lua (the filter that sets \mdxfooter and --mdx-footer) is the app's
# own and is not touched here. Fails when a pattern is not found, a SHIPPED style is missing, or
# "FIPU" or a renamed style's old name is left anywhere, so a changed library is looked at before
# its copy is checked in. Run by hand, never by a build.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Resources/Styles"
EXCLUDED=(course)
SHIPPED=(consultant corporate editorial latte nord notheme obsidianite swiss tokyo)

RENAMES=()
LIBRARY=""
while (($#)); do
  case "$1" in
    --rename) [[ $# -ge 2 && "$2" == ?*=?* ]] || { echo "--rename needs OLD=NEW" >&2; exit 1; }
              RENAMES+=("$2"); shift 2 ;;
    --rename=?*=?*) RENAMES+=("${1#--rename=}"); shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1 (see --help)" >&2; exit 1 ;;
    *) LIBRARY="$1"; shift ;;
  esac
done
LIBRARY="${LIBRARY:-$HOME/dotfiles/mdx}"

[[ -d "$LIBRARY/styles" && -f "$LIBRARY/mdx.lua" ]] || { echo "not an mdx style library: $LIBRARY" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 is needed" >&2; exit 1; }

# The name a library style ships under: its --rename target, else its own.
shipped_name() {
  local rename
  for rename in ${RENAMES[@]+"${RENAMES[@]}"}; do
    if [[ "${rename%%=*}" == "$1" ]]; then echo "${rename#*=}"; return; fi
  done
  echo "$1"
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/styles"
/bin/cp -f "$LIBRARY/mdx.lua" "$LIBRARY/template.html" "$WORK/"
unknown=()
for dir in "$LIBRARY"/styles/*/; do
  name="$(basename "$dir")"
  if [[ " ${EXCLUDED[*]} " == *" $name "* ]]; then echo "left out: $name"; continue; fi
  target="$(shipped_name "$name")"
  if [[ " ${SHIPPED[*]} " != *" $target "* ]]; then unknown+=("$name"); continue; fi
  [[ "$target" == "$name" ]] || echo "renamed: $name → $target"
  [[ ! -e "$WORK/styles/$target" ]] || { echo "two library styles ship as $target" >&2; exit 1; }
  mkdir "$WORK/styles/$target"
  for file in "$dir"*; do
    [[ -f "$file" ]] && /bin/cp -f "$file" "$WORK/styles/$target/"
  done
done
if ((${#unknown[@]})); then
  echo "Not shipped, renamed or left out: ${unknown[*]}." >&2
  echo "Rename each (--rename NAME=NEW, NEW one of: ${SHIPPED[*]}), or add it to SHIPPED or EXCLUDED." >&2
  exit 1
fi
for name in "${SHIPPED[@]}"; do
  [[ -d "$WORK/styles/$name" ]] || { echo "the library has no style that ships as $name" >&2; exit 1; }
done

python3 - "$WORK" ${RENAMES[@]+"${RENAMES[@]}"} <<'PY'
import pathlib, re, sys, zipfile

work = pathlib.Path(sys.argv[1])
RENAMED = dict(arg.split("=", 1) for arg in sys.argv[2:])  # --rename OLD=NEW
LEFT_OUT = [b"FIPU", *(old.upper().encode() for old in RENAMED)]

def renaming(text):
    # old → new, Old → New (any capitalised spelling)
    for old, new in RENAMED.items():
        text = re.sub(re.escape(old), lambda m: new.capitalize() if m.group(0)[0].isupper() else new, text, flags=re.IGNORECASE)
    return text

# The Word reference files' footer relationship, named after the style (rIdOldFooter).
FOOTER_RELATIONSHIP = re.compile(rf"rId(?:{'|'.join(map(re.escape, RENAMED))})Footer", re.IGNORECASE) if RENAMED else None

def renaming_xml(data):
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return data  # left to the check below
    if FOOTER_RELATIONSHIP:
        text = FOOTER_RELATIONSHIP.sub("rIdStyleFooter", text)
    return renaming(text).encode("utf-8")

for path in [work / "mdx.lua", work / "template.html", *(work / "styles").glob("*/*")]:
    if path.suffix in (".lua", ".html", ".tex", ".css", ".json", ".theme"):
        path.write_text(renaming(path.read_text(encoding="utf-8")), encoding="utf-8")

def replace(path, old, new, count=None):
    text = path.read_text(encoding="utf-8")
    found = text.count(old)
    if found == 0 or (count is not None and found != count):
        sys.exit(f"{path.relative_to(work)}: expected {count or 'some'} of {old!r}, found {found}")
    path.write_text(text.replace(old, new), encoding="utf-8")

for style in sorted((work / "styles").iterdir()):
    tex, css, js, docx = (style / n for n in ("style.tex", "style.css", "docx.json", "reference.docx"))
    footer_tex = r"\mdx@textbf{FIPU}"
    if tex.exists() and footer_tex in tex.read_text(encoding="utf-8"):
        replace(tex, footer_tex, r"\mdx@textbf{\mdxfooter}", 1)
        replace(tex, "\\newcommand\\mdx@footer{%",
                "% \\mdxfooter: the document's footer: (StarSlash's starslash.lua sets it).\n"
                "\\providecommand\\mdxfooter{}\n\\newcommand\\mdx@footer{%", 1)
        replace(tex, "Podnožje: FIPU lijevo", "Podnožje: footer: dokumenta lijevo", 1)
        text = tex.read_text(encoding="utf-8")
        tex.write_text(text.replace(" (FIPU / Corporate)", ""), encoding="utf-8")
    if css.exists() and 'content: "FIPU";' in css.read_text(encoding="utf-8"):
        replace(css, 'content: "FIPU";', 'content: var(--mdx-footer, "");', 1)
    if js.exists() and '"footer": "FIPU"' in js.read_text(encoding="utf-8"):
        replace(js, '"footer": "FIPU"', '"footer": "{{footer}}"', 1)
    if docx.exists():
        # Rewritten entry by entry with the same names, order and dates, so an unchanged style
        # gives the same bytes.
        out = docx.with_suffix(".new")
        with zipfile.ZipFile(docx) as src, zipfile.ZipFile(out, "w") as dst:
            for info in src.infolist():
                data = src.read(info)
                if re.fullmatch(r"word/(footer|header)\d*\.xml", info.filename):
                    data = data.replace(b"<w:t>FIPU</w:t>", b"<w:t>{{footer}}</w:t>")
                if info.filename.endswith((".xml", ".rels")):
                    data = renaming_xml(data)
                dst.writestr(info, data, compress_type=info.compress_type)
        out.replace(docx)

# Nothing of the institution or a renamed style's old name may be left, in any file or inside a Word file.
def found(data):
    return [word.decode() for word in LEFT_OUT if word in data.upper()]
left = []
for path in work.rglob("*"):
    if not path.is_file():
        continue
    if path.suffix == ".docx":
        with zipfile.ZipFile(path) as z:
            left += [f"{path.relative_to(work)}:{n} ({', '.join(found(z.read(n)))})" for n in z.namelist() if found(z.read(n))]
    elif found(path.read_bytes()):
        left.append(f"{path.relative_to(work)} ({', '.join(found(path.read_bytes()))})")
if left:
    sys.exit("Still named in: " + ", ".join(left))
PY

mkdir -p "$DEST"
rm -rf "$DEST/styles"
/bin/cp -f "$WORK/mdx.lua" "$WORK/template.html" "$DEST/"
/bin/cp -R "$WORK/styles" "$DEST/styles"
echo "Copied $(ls "$DEST/styles" | wc -l | tr -d ' ') styles from $LIBRARY into Resources/Styles; review the diff before committing."
