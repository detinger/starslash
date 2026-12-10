# Fixture corpus

Test documents for the preview renderer, the export pipeline and performance measurements
(PLAN.md §3, §8, §10). Tests in `Tests/StarSlashCoreTests/FixtureCorpusTests.swift` read these files
directly, so check the tests when you edit a fixture.

| File | Purpose |
|---|---|
| `standard.md` | Realistic bilingual (Croatian/English) document using every construct the app must handle: YAML front matter (`mdx-style: corporate`), headings (including a duplicate and one containing math), aligned tables, fenced code in several languages, an indented code block, inline/display math, a Mermaid diagram, footnotes, task lists, nested blockquotes, a Pandoc fenced div, a definition list, relative SVG/PNG images, links and emoji. |
| `images/diagram.svg`, `images/sahovnica.png` | Relative images referenced by `standard.md`. The PNG exists because DOCX/PDF export of SVG needs an extra converter (`rsvg-convert`). |
| `generated/large-100k.md`, `generated/large-1m.md` | Created by `Scripts/generate-large-fixtures.sh`; not committed. ~100 KB for the editing/preview latency targets, ~1 MB for degradation and preview throttling. Each part repeats the standard body under `# Dio N / Part N`, with footnote labels made unique and image paths rewritten to `../images/`. |

`standard.md` is UTF-8 without BOM and uses LF line endings; a test checks it round-trips through
`TextFileCodec` byte for byte. Encoding and line-ending variants (BOM, UTF-16, CRLF, CR, CP1250) are
generated inside `TextFileCodecTests` instead of being stored here, so editors and Git cannot
silently "fix" them.

## Preview dialect vs Pandoc

The preview parses CommonMark + GFM with swift-markdown (cmark-gfm). Export uses Pandoc's
`markdown` reader. They are different grammars; the preview does not claim to match export exactly
(PLAN.md §3). Known differences, verified against Pandoc 3.14:

### Pandoc-only syntax (shown as plain text in the preview)

- **Footnotes** — `[^label]` references and `[^label]: …` definitions; inline notes `^[…]`.
- **Fenced divs** — `::: {.callout}` … `:::`; the colon lines are visible in the preview.
- **Citations** — `[@key]`, `@key` (Pandoc with `--citeproc` and a bibliography).
- **Definition lists** — `Term` followed by `:   Definition`.
- **Table captions** — a `Table: …` line next to a table.
- **Attributes** — heading attributes `# Title {#id .class}` (the preview shows the braces *and* derives a different identifier), bracketed spans `[text]{.class}`, fenced-code attributes ```` ```{.python .numberLines} ````, raw blocks ```` ```{=html} ````.
- Superscript/subscript (`^x^`, `~x~`), line blocks (`| …`), example lists (`(@)`), fancy list markers (`a)`, `iv.`).
- YAML metadata blocks anywhere other than the start of the document.

### Same syntax, different result

- **Blank lines before blocks.** Pandoc requires a blank line before a heading, blockquote or list
  that follows a paragraph (`blank_before_header`, `blank_before_blockquote`); CommonMark does not.
  `text\n# Heading` is a heading in the preview but paragraph text in the export.
- **List nesting.** Pandoc wants nested content aligned with the first character after the marker
  (three spaces after `1. `); CommonMark is more permissive.
- **Loose vs tight lists.** swift-markdown does not expose list tightness; the preview treats a list as
  tight when no item has a second paragraph, so blank lines between single-paragraph items do not add
  `<p>` as they do in Pandoc.
- **Bare URLs** are not linked by either (the preview does not enable the GFM autolink extension;
  Pandoc `markdown` lacks `autolink_bare_uris`). Use `<https://…>`, as `standard.md` does.
- **Raw HTML** is passed through by both. The preview neutralises it with its Content-Security-Policy;
  DOCX export drops it.
- **Mermaid** renders as a diagram in the preview (`<pre class="mermaid">`); Pandoc sees an ordinary
  code block unless the export pipeline adds a filter.
- **Front matter** — the preview shows only flat `key: value` scalars in its front-matter table; lists
  and nested maps are passed to Pandoc unchanged. Both follow the rule that an opening `---` followed by
  a blank line is a thematic break, not front matter.
- **Smart punctuation** is on in both (curly quotes, `--` → en dash, `---` → em dash).

### Math

Math is not CommonMark. `MathProtector` replaces `$…$`/`$$…$$` with opaque tokens before parsing so
Markdown cannot mangle TeX (`$a_1 + b_1$`), then emits `<span class="math inline|display">` for KaTeX.
It follows Pandoc's `tex_math_dollars` rules: the opening `$` must be followed by a non-space, the
closing `$` preceded by a non-space and not followed by a digit (so `$5 and $6` is not math), `\$` is a
literal dollar, `\\$x$` is a backslash followed by math, and math cannot span a blank line. Code spans
and fenced code (including fences inside blockquotes) are skipped. Where the protector cannot see code
(indented code blocks, fences nested in list items), the renderer restores the original `$…$` text, so
code always shows its dollars literally; math in link URLs, titles and HTML tag attributes is likewise
kept literal. Known gap: an inline math span that crosses a line break inside such unseen code keeps
the container prefix (`> ` or indentation) of the second line.

### Heading identifiers

Preview anchors use Pandoc's `auto_identifiers` algorithm (lower-case; keep letters, digits, `_ - .`;
whitespace runs become one `-`; drop everything before the first letter; `section` when empty;
duplicates get `-1`, `-2`, …; math contributes its TeX source). All headings in `standard.md` produce
identical identifiers in the preview and in Pandoc. Exceptions: headings with explicit `{#id}`
attributes, and headings containing footnote references (Pandoc ignores the note, the preview keeps the
label text).
