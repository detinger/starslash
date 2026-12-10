# ADR 0010 — Built-in export styles and a styles folder of the user's own

- **Status:** Accepted (2026-12-10).
- **Scope:** TODO "Sharing the app with others". Changes how
  [ADR 0003](0003-pdf-engine-and-mdx-styles.md) finds its `mdx` style library.

## Context

Every export used one `mdx`-layout style library, found at `~/dotfiles/mdx` (or
`$STARSLASH_STYLE_LIBRARY`). On another Mac there is none, so the app exported nothing there, and
the library holds personal styles: `course` (one institution's course materials) and the
institution's name ("FIPU") as the footer of every style, in `style.tex`, `style.css` and each
`reference.docx`.

## Decision

- **Styles in the app.** `Resources/Styles` holds the general styles (consultant, corporate,
  editorial, latte, nord, notheme, obsidianite, swiss, tokyo), `mdx.lua` and `template.html`, copied into
  `Contents/Resources/Styles` by `Scripts/build-app.sh`. They are made by
  `Scripts/import-styles.sh` from the library, by hand, reviewed and checked in (like the preview's
  vendored assets): the script leaves out `course`, turns the footer text into the document's
  `footer:` and fails when "FIPU" is left in any file or inside a Word file. Don't hand-edit them;
  change the library and import again.
- **A footer from the document.** `style.tex` shows `\mdxfooter` (provided empty), `style.css`
  shows `var(--mdx-footer, "")` in its `@page` margin box, and `reference.docx` has `{{footer}}`.
  The app's own filter, `Resources/Styles/starslash.lua` (not part of the library), runs after
  `mdx.lua` in every export and sets the first two from `footer:`; after Pandoc the app puts the
  text in place of `{{footer}}` in the Word file's headers and footers (`DocxFooter`), taking it
  from the document's custom properties, where Pandoc keeps `footer:` with the Markdown removed.
  Without `footer:` the footer is empty. Any style can opt in the same way; one that doesn't is
  unaffected.
- **The user's styles folder** on top of the built-in ones: a style there with a built-in one's
  name replaces it. It is `~/Library/Application Support/StarSlash/Styles` unless Settings ▸
  Export names another (`export.stylesFolder`); `$STARSLASH_STYLE_LIBRARY` and the command line's
  `--style-library` override the setting. Nothing else is looked for: `~/dotfiles/mdx` is used
  only once named there (decided 2026-12-10: the built-in styles by default, a personal folder by
  choice). The folder is an `mdx` library (`styles/`, its own `mdx.lua`, used for its styles) or a
  folder of style folders (the built-in `mdx.lua` and template are used for them).
- **No company names** (decided 2026-12-10): the library's two styles named after companies ship
  as corporate and consultant, and corporate is the default style. The old names are written
  down nowhere in the repository, the app included: the import script takes them as
  `--rename OLD=NEW` and renames the folder, the name in every file and the Word files' footer
  relationship; it stops, printing the name, at any library style that is not in its `SHIPPED`
  list, renamed or left out. A document that names an old style exports only once the user's
  folder that has it is chosen.
- **Read only.** The app never writes into either folder; Show in Finder makes the default
  folder when it isn't there yet.

## Consequences

- Exports work on a Mac with only Pandoc (and LaTeX for PDF); no style files are needed.
- A document that names a personal style (`mdx-style: course`) exports only once the folder that
  has it is chosen; until then the export says the style is unknown, as `mdx` does.
- The built-in styles change only through the import script, so they can drift from the
  library; importing again shows the difference in review.
- The command-line tool reads the setting from settings.json, so it uses the same styles as the
  app.
