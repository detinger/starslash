# 0004. Preview: swift-markdown AST → escaping HTML walker → bundled KaTeX/Mermaid in a restricted WKWebView

- Date: 2026-12-08
- Status: Accepted for P0 (revisit after the fixture corpus and performance measurements)

## Context

PLAN.md §4 asks for a live preview with math and Mermaid, parsing off the main thread with
~150 ms debounce and stale-result cancellation, a restricted WKWebView, no CDN, and source-line
mapping for synchronized scrolling. Options:

| Option | Notes |
|---|---|
| Pandoc per keystroke | Exact export dialect, but a process launch per render (tens to hundreds of ms), and Pandoc may not be installed |
| JavaScript Markdown parser in the WebView (markdown-it etc.) | Fast, but moves parsing and sanitizing into untrusted page context and loses a Swift AST for outline/statistics/scroll mapping |
| swift-markdown's own `HTMLFormatter` | Little control over escaping, source positions or math |
| **swift-markdown AST + custom walker** | Native, in-process, gives source ranges, outline and statistics; we control escaping |

Math renderer: KaTeX vs MathJax. KaTeX is smaller, synchronous and fast enough for live preview;
MathJax has broader LaTeX coverage.

## Decision

- Parse with swift-markdown (cmark-gfm: CommonMark + GFM tables, strikethrough, task lists) in
  `StarSlashCore` (`MarkdownPreviewRenderer`), off the main actor.
- Protect `$…$` / `$$…$$` math before parsing (`MathProtector`) and restore it as escaped TeX in
  `<span class="math inline|display">`; YAML front matter is split off and shown as a table.
- A custom `MarkupWalker` emits HTML, escaping all text and attribute values, filtering link
  schemes, and adding `data-line` attributes for scroll sync. It also yields the outline and
  document statistics.
- The WKWebView is created lazily and loads `preview.html` and assets from the app bundle via the
  app's URL scheme. Bundled KaTeX 0.19.1 and Mermaid 12.4.1 (`Resources/Preview/vendor`,
  checksummed in `ASSETS.lock`). The page CSP allows scripts only from bundled assets and denies
  network access.
- Debounce ~150 ms, cancel obsolete renders, apply only if the session revision still matches.

## Consequences

- Preview and export dialects differ: Pandoc-only constructs (footnotes, fenced divs, citations,
  `mdx.lua` behaviour, raw LaTeX) are not rendered faithfully in the preview. This is documented,
  covered by fixtures, and an on-demand "Pandoc check" can be added (PLAN §3).
- KaTeX does not support every LaTeX macro that xelatex accepts; unsupported math shows KaTeX's
  error rendering rather than failing silently.
- Exported HTML uses MathJax (as `mdx` does), so preview and HTML export math rendering can differ
  slightly.
- Raw HTML in Markdown currently passes through and relies on the CSP for containment; a stricter
  sanitizer is a possible follow-up if the fixture/security review asks for it.
- Updating KaTeX/Mermaid goes through `Scripts/fetch-preview-assets.sh` and a review of
  `ASSETS.lock` and THIRD_PARTY_NOTICES.md.
