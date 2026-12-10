# 0003. PDF via Pandoc + LaTeX, styled by the user's `mdx` style library

- Date: 2026-12-08
- Status: Accepted (supersedes the WeasyPrint/CSS-PDF route proposed in PLAN.md §4 and §11)

## Context

PLAN.md proposed "CSS-based PDF" through Pandoc → WeasyPrint, with an optional LaTeX route. The
user already has a working publishing workflow, `mdx` (`~/dotfiles/mdx`): a Pandoc wrapper with a
shared Lua filter (`mdx.lua`), an HTML template and named styles, each a folder with
`style.tex` (PDF), `reference.docx` (Word), `style.css` (HTML) and optional `highlight.theme`,
`mermaid.json`, `template.html`. Documents are often mathematical and in Croatian.

Alternatives considered:

| Option | For | Against |
|---|---|---|
| Pandoc → WeasyPrint (HTML + print CSS) | One CSS for screen and print | Python + Pango runtime, not self-contained; weaker math (needs pre-rendered MathML/SVG); would duplicate the user's existing LaTeX styles |
| Typst (Pandoc → Typst) | Fast, single binary, good typography | New template language; the user's styles would have to be rewritten; Pandoc's Typst writer is less mature than its LaTeX writer |
| WebKit print / `createPDF` | No external dependency | Limited pagination control (running headers, footnotes, widows); quality not publication-grade |
| **Pandoc → xelatex/lualatex with the `mdx` styles** | Reuses the user's proven styles and filter; best math and Croatian hyphenation/typography; Pandoc's most mature PDF path | Large optional TeX dependency; CSS does not style PDF |

## Decision

- PDF export: Pandoc → `xelatex` by default (`lualatex` selectable; `$PDF_ENGINE` honoured as in
  `mdx`), with the style's `style.tex` and the shared `mdx.lua` filter.
- DOCX: Pandoc with the style's `reference.docx` (plus the page-background fix `mdx` applies).
  HTML: Pandoc standalone HTML with the style's `style.css`.
- Styles come from a library in the `mdx` layout: explicit path → `$STARSLASH_STYLE_LIBRARY` →
  `~/dotfiles/mdx`. StarSlash reads it and never modifies it. Style selection matches `mdx`:
  explicit → front matter `mdx-style:` → `$MDX_STYLE` → `corporate` (ADR 0010) → first.
- The preview uses the same style's `style.css`, so screen and HTML export look alike.
- WeasyPrint is dropped. A labelled WebKit "quick proof" PDF may be added later; it is not the
  publication route.

## Consequences

- PDF export requires Pandoc and a TeX distribution (MacTeX ~5 GB or BasicTeX plus packages).
  Neither is bundled; the app detects them (`ExecutableLocator`, including `/Library/TeX/texbin`
  for Dock launches) and reports missing tools with an actionable message. A future dependency
  panel shows versions.
- **CSS ≠ PDF styling.** Editing `style.css` changes the preview and HTML export, not the PDF;
  the PDF look lives in `style.tex`. The UI and docs must say so; the preview is not a PDF proof.
- StarSlash's export must stay compatible with the `mdx` script's conventions (metadata keys
  `mdx-style-dir`, `mdx-tex`; filter and template locations). Changes to `mdx` may need matching
  changes here.
- One deliberate addition to `mdx`'s arguments (2026-12-09): `--citeproc`, after the Lua filter,
  when the document's front matter names a `bibliography:` or has `references:` (and does not
  say `citeproc: false`). Without it Pandoc leaves `[@key]` as literal text; documents without a
  bibliography export exactly as before. With `--citeproc` Pandoc downloads a `csl:` (or
  `citation-style:`), `bibliography:` or `citation-abbreviations:` given as a web address, and
  the parent of a dependent style it has no local copy of; the app fetches nothing (AGENTS.md).
  So before a run with citeproc the app asks Pandoc's Markdown reader (`-t json` with a Lua
  filter that drops the body, which fetches nothing) for the metadata as citeproc will see it
  (every metadata block, YAML aliases, tags, block scalars, escapes, values read as Markdown and
  turned to text as Pandoc's `stringify` does), reads the style with an XML parser to find a
  dependent style's parent (also for the data folder's `default.csl`, which Pandoc uses when `csl`
  is absent or not text; `data:` URIs percent-decoded first and the parent's file name taken from
  the href as written, as Pandoc does), and the export refuses such
  a document with a message to use a local copy, while Preview with Pandoc and Copy as Rich Text
  leave citations unformatted and say why (`CiteprocResources`). Metadata or a style that cannot
  be read counts as a reason not to run citeproc. This costs one extra Pandoc parse, only for
  documents with citations.
- Lua filters and LaTeX run code from the style library; that library is user-chosen and trusted.
  Per-project filters/templates (later) need the explicit trust model in PLAN.md §12.
- PLAN.md's "CSS PDF" wording in §1, §4 and §8 should be read as "PDF via the chosen engine"
  (P0 gate item 4: HTML, DOCX and LaTeX PDF).
