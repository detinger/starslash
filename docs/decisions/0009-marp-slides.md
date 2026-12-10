# ADR 0009 — Marp slides: a bundled, pinned marp-core in the preview

- **Status:** Proposed (2026-12-09). Implemented: the preview, PDF and HTML export, custom themes.
- **Scope:** TODO "Marp slides"; PLAN §4 (preview) and §12 (untrusted inputs). Extends
  [ADR 0004](0004-preview-renderer.md) (bundled renderers in a restricted WKWebView).

## Context

People write slide decks as Markdown notes with `marp: true` in the front matter (Marp for
VS Code, `marp-cli`). Previewing such a note as an article is of little use: its `---` lines are
slide breaks, its directives (`theme`, `paginate`, `_class`, `![bg]` images, `<!-- fit -->`)
are what make it a deck. A deck shown here should look as it will in `marp-cli`.

The options were:

1. **marp-core in the preview.** Exactly Marp's output (Marpit, the built-in themes, math,
   highlighting). marp-core 4.4.0 ships CommonJS for Node only, with dependencies (Marpit,
   markdown-it, PostCSS, highlight.js, KaTeX, MathJax), so it has to be bundled for the page.
2. **A Marp-like renderer of our own** in Swift (split on `---`, a few directives, our own
   themes). No dependency, but every deck that uses more than the basics would look different
   from `marp-cli`, and the built-in themes would have to be copied anyway.
3. **`marp-cli` as an external program**, like Pandoc. Needs Node and a Chrome for every
   keystroke; too slow for a live preview and not installed on most Macs.

## Decision

Option 1, for the preview, PDF and HTML. Option 3 (PPTX and images through `marp-cli`) is not
planned: PDF and HTML are the exports that matter for decks (decided 2026-12-09).

- **Bundle.** `Scripts/preview-bundles/marp/` pins `@marp-team/marp-core` 4.4.0, its SVG
  polyfill 2.1.0 and `esbuild` 0.28.2 with a committed `package-lock.json`.
  `Scripts/fetch-preview-assets.sh` installs them with `npm ci --ignore-scripts` (no install
  scripts run) in a temporary folder, bundles `entry.js` into one file
  (`Resources/Preview/vendor/marp/marp.min.js`, about 3.9 MB, MathJax and highlight.js being most
  of it), and writes the license of every package in the bundle, read from esbuild's metafile, to
  `vendor/marp/LICENSES.txt` (it fails if a package has no license file). Checksums go into
  `ASSETS.lock` like KaTeX's and Mermaid's. The script is run by hand; builds and tests never run
  npm.
- **Loading.** preview.js loads the bundle only when a note has `marp: true`
  (`FrontMatter.isMarp`), as it loads Mermaid only for diagrams. The Swift side then sends the
  Markdown itself (`StarSlashPreview.slides`) instead of its own HTML; the outline, statistics and
  problems still come from the Swift renderer.
- **Isolation.** Slides are rendered into one shadow root, so the deck's theme CSS and
  preview.css do not touch each other. The page's CSP is unchanged: scripts only from
  `starslash://asset`, images only from the document's folder and `data:`, no network.
- **What is switched off.** `script: false` (marp-core would add an inline script; the browser
  helper is in the bundle instead). Emoji stay text (`twemoji` would load images from a CDN).
  `@import` of web fonts in the theme CSS (gaia and uncover use Google Fonts) is removed before
  the CSS is used, so the themes fall back to system fonts instead of reporting a CSP violation
  on every keystroke. Raw HTML follows marp-core's default allow-list (sanitised by `xss`), and
  the CSP still blocks any script.
- **No busy loop.** marp-core's browser helper re-applies WebKit's SVG polyfill (WebKit does not
  scale a slide's `foreignObject` content) on every animation frame for as long as the page lives.
  preview.js stops that loop at once and applies the polyfill itself after each render, on resize
  and when the app's zoom changes (the polyfill needs the page zoom, which the page cannot read,
  so the controller passes it: `configure({ zoom })`, `setZoom`). An idle deck costs no CPU.
- **PDF.** File ▸ Export Slides as PDF… loads the same page into a web view that is never shown
  (same CSP, scheme handler limited to the deck's folder), lays the slides out at their own size
  (`slidesForExport`, which first loads every image, CSS backgrounds included, and waits for
  fonts), and takes WebKit's PDF of each slide's rectangle (`WKPDFConfiguration.rect`), so text
  stays text. WebKit gives a point per CSS pixel; the pages are redrawn at 72/96, the size Marp and
  presentation programs use (960×540 pt for 16:9). The destination comes from a save panel, which
  asks before replacing a file (invariant 7).
- **HTML.** File ▸ Export Slides as HTML… renders the deck in the same unshown page with a second
  converter that includes marp-core's browser runtime inline (`slidesForHTML`; the preview's
  converter has none, since its CSP admits no inline script). The markup is parsed into an inert
  `<template>`, never shown or loaded: the runtime is taken out of the last slide, and every local
  `src`, `srcset` and CSS `url()` (images, fonts) becomes a placeholder. The app reads those files
  under the preview's access policy (the deck's folder, image and font types, 128 MB at most) into
  data URLs; anything else keeps its reference, and the user is told how many. `SlideDeckHTML`
  writes the page: the deck's CSS (remote `@import`s removed, as in the preview), the slides, then
  marp-core's runtime and the viewer (`Resources/Preview/slides-viewer.js`/`.css`: one slide at a
  time, keys, swipe, full screen, `#n`). Its CSP is `default-src 'none'` with the two scripts by
  SHA-256, inline styles, and `data:` images and fonts, so the file loads nothing from the network
  and runs no other script; `</script`, `<!--` and `</style` are escaped where they would end an
  element. Speaker notes (comments) are left out of a file meant to be shared. The page is what
  `marp-cli`'s HTML gives, less its bespoke template (presenter view, transitions).
- **Scroll sync.** Each slide carries the source line where it starts (from Marpit's slide tokens),
  so the editor and the preview follow each other as for other notes.

## Consequences

- About 3.9 MB more in the app bundle, read only when a deck is opened.
- Updating marp-core means changing the pins, running the script, reviewing `LICENSES.txt` and
  the bundle's size, and checking a deck in the app.
- Themes look as in `marp-cli` except for their web fonts.
- **Custom themes** (as `marp-cli --theme-set` takes them): the `.css` files in each workspace
  folder's `.starslash/marp-themes/`, and those its `.vscode/settings.json` lists for VS Code's
  Marp extension (`markdown.marp.themes`; local files inside the folder only, so no URL, no `..`
  or link out of it) (`MarpThemes`: regular files, not links, at most 32 of 1 MB,
  UTF-8), read as text with the deck's render and added to the converter's theme set
  (`setMarpThemes`; the converter is made again only when they change), for the preview, the
  PDF and the HTML. They are CSS in the deck's shadow root under the same CSP; their remote `@import`s are
  removed like the built-in themes'. A changed theme file re-renders the deck shown (the
  workspace's file events, `PreviewController.themesDidChange`); `url()`s in a theme resolve against the deck's folder, not the theme's.
- **Themes from the style library** (2026-12-10): each library style with a `docx.json` is a
  theme of the same name, made in memory (`MarpStyleThemes`: `@import 'default'`, with the
  style's colours, fonts, title and section rules set on the default theme's variables and
  elements; the library's own defaults for keys a `docx.json` leaves out). They come before the
  folders' themes, so a folder's theme of the same name wins. The theme cards (Preview Style and
  the Export pane, for a deck) show a sample deck's first slide in each theme, rendered as an
  export is (`SlideExporter.firstSlide`, `DeckThumbnails`). Choosing one writes `theme:` into
  the deck as one undoable edit, so other Marp tools read the same theme (without the library's
  themes they fall back to their default).
- **Handout** (2026-12-10): for a deck the Export pane writes its slides as PDF and HTML and a
  Word handout, through Pandoc and the library as a document is, from the deck's text without
  slide breaks, Marp's front matter keys and image keywords (`MarpHandout`), in the theme's style
  when the theme is a library style. Export Again repeats a deck's export the same way.
- **Open items:** presenter view.
