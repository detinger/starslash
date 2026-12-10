# Obsidianite — colour & style reference

Extracted from this vault's active theme so the colours can be reused in another app.

| | |
|---|---|
| Theme | **Obsidianite** by Benny Guo (`@bennyxguo`) |
| Version | manifest says `2.0.2`, the CSS header says `2.1.0` |
| Source file | `.obsidian/themes/Obsidianite/theme.css` |
| Full copy | `obsi-style.css` (byte-identical copy, 1481 lines) |
| Mode | Dark (`"theme": "obsidian"` in `appearance.json`) — the theme ships dark only |
| Accent override | none (`accentColor` is empty) |
| CSS snippets | none |

> [!note] What is and isn't in here
> Everything below is read straight from the theme file, except the **Portable tokens** block, where the variable names are mine. Anything the theme does not define (muted text, hover backgrounds, modals, etc.) falls back to Obsidian's built-in dark theme and is **not** in this file.

## Core palette

Defined on `.theme-dark` (lines 46–82 of the CSS).

### Backgrounds

| Variable | Value | Used for |
|---|---|---|
| `--background-primary` | `#100e17` | Main editor / note background |
| `--background-primary-alt` | `#0d0b12` | Title bar, status bar, collapsed ribbon, notices |
| `--background-secondary` | `#191621` | Sidebars, code blocks, scrollbar track |
| `--background-secondary-alt` | `#0d0b12` | Deepest panels |
| `--code-background` | `#191621` | Alias of `--background-secondary` |
| `--editor-border-color` | `#101014` | Pane / ribbon / status bar borders |

### Text

| Variable | Value | Used for |
|---|---|---|
| `--text-normal` | `#bebebe` | Body text |
| `--text-accent` | `#0fb6d6` | Primary accent: H1, active items, tags, list bullets |
| `--text-sub-accent` | `#f4569d` | Secondary accent: heading underline, `§` on rules, frontmatter strings |
| `--text-dim` | `#45aaff` | Bright blue |
| `--text-faint` | `#7aa2f7` | Soft blue: status bar, link brackets, frontmatter keys |
| `--text-title-h1` | `#0fb6d6` | H1 (same as `--text-accent`) |
| `--text-title-h2` … `h5` | `#cbdbe5` | H2–H6 |
| `--text-link` | `#b4b4b4` | Link grey |
| `--text-a` / `--text-a-hover` | `#6bcafb` | Anchor blue |
| `--text-mark` | `#263d92` | Mark / selection blue |
| `--blockquote-border` | `#4aa8fb` | Blockquote blue |
| `--interactive-before` | `#5e6565` | Neutral grey |
| `--test-color` | `rgb(122, 162, 247)` = `#7aa2f7` | Same as `--text-faint` |

### Accent tints

Two base colours, used at different opacities: cyan `rgb(14, 210, 247)` = `#0ed2f7` and pink `rgb(244, 86, 157)` = `#f4569d`.

| Variable | Value | Used for |
|---|---|---|
| `--interactive-accent` | `rgba(14, 210, 247, 0.5)` | Buttons, checked task text |
| `--interactive-accent-hover` | `rgba(14, 210, 247, 0.8)` | Hover state, hovered file border |
| `--interactive-accent-rgb` | `#3dd7fb` | Lighter cyan (a hex despite the name) |
| `--bg-accent-55` | `rgba(14, 210, 247, 0.55)` | Internal link underline |
| `--bg-accent-25` | `rgba(14, 210, 247, 0.25)` | Active file border |
| `--tag-background` | `rgba(14, 210, 247, 0.15)` | Tag pill background |
| `--table-border-color` | `rgb(14, 210, 247, 0.15)` | Table borders |
| `--background-modifier-border` | `rgba(14, 210, 247, 0.05)` | Borders, scrollbar thumb, hover fill |
| `--bg-sub-accent-55` | `rgba(244, 86, 157, 0.55)` | External link underline |
| `--text-highlight-bg` | `rgba(244, 86, 157, 0.25)` | `==highlight==` background |

## Colours hard-coded in rules

These are not variables, but they shape the look as much as the palette does.

| Element | Colours |
|---|---|
| **Bold** | Gradient text: `linear-gradient(62deg, #87c2fd 0%, #dcb9fc 100%)`, fallback `#7aa2f7` |
| *Italic* | `#bb9af7` |
| Inline code | Text `rgba(14, 210, 247, 0.9)` on `rgba(14, 210, 247, 0.05)` |
| Highlight | White `#fff` text on `rgba(244, 86, 157, 0.25)` |
| Links | Body-coloured text with a thick underline (cyan internal, pink external); text turns `#fff` on hover |
| H2–H6 underline | `linear-gradient(to right, #f4569d, #100e17, #100e17, #100e17)` |
| Horizontal rule | `linear-gradient(to right, transparent, #0fb6d6, transparent)` with a pink `§` in the middle |
| Blockquote | Text `#bdbdbd`, left border `3px rgba(14, 210, 247, 0.5)`, background `linear-gradient(135deg, rgba(32, 28, 41, 0.45), #100e17)` |
| Blockquote edge lines | `linear-gradient(90deg, rgba(13, 185, 215, 0.5), #13111a)` top, `… #15131c` bottom |
| Task checkbox | Border `#9e9e9e`; checked: filled `#0fb6d6` with a `#212121` tick |
| Settings toggle (on) | `rgba(14, 210, 247, 0.7)` |
| Code block | Background `#191621`, default text `#ccc`, selection `#5a5f80`, line numbers `#999` |
| Code language label | `#0fb6d6` text on `rgba(16, 14, 23, 0.86)` |

## Tag colours

Default tags are `#0fb6d6` on `rgba(14, 210, 247, 0.15)`. The theme also styles six specific tags (lines 117–180):

| Tag | Pill background | Pill text | Editor text |
|---|---|---|---|
| `#todo` | `#be2e5e` | `#fff` | `#ee6a96` |
| `#working-draft` | `#4d3ca6` | `#fff` | `#a897ff` |
| `#notes` | `#17b978` | `#fff` | `#45e0a2` |
| `#knowledge` | `#005792` | `#fff` | `#6cbdf3` |
| `#writing` | `#f95959` | `#fff` | `#ff7a7a` |
| `#ideas` | `#ffc93c` | `#000` | `#ffdc82` |

## Syntax highlighting

Dracula-based. The theme defines it twice: once for the editor (CodeMirror, lines 1110–1161) and once for reading view (Prism, lines 1265–1440).

| Token | Editor | Reading view |
|---|---|---|
| Comment | `#6272a4` | `#6272a4` |
| String | `#f1fa8c` | `#f1fa8c` |
| Number | `#bd93f9` | `#bd93f9` |
| Keyword | `#ff79c6` | `#ff79c6` |
| Operator | `#ff79c6` | `#8be9fd` |
| Variable | `#50fa7b` | `#50fa7b` |
| Function / def | `#50fa7b` | `#50fa7b` |
| Builtin | `#50fa7b` | `#ff79c6` |
| Property | `#66d9ef` | `#ffb86c` |
| Type / class name | `#ffb86c` | `#ffb86c` |
| Atom / boolean / constant | `#bd93f9` | `#ffb86c` |
| Tag | `#ff79c6` | `#dc68aa` |
| Attribute | `#50fa7b` | — |
| Attribute value | — | `#7ec699` |
| Meta | `#f8f8f2` | — |
| Punctuation | — | `#ffffff` |
| Entity | — | `#8be9fd` |
| At-rule | — | `#62ef75` |
| URL | — | `#66d9ef` |
| Selector / prolog | — | `#cfcfc2` |
| Char | — | `#ff879d` |
| Regex | — | `#50fa7b` |
| Deleted / namespace | — | `#e2777a` |
| Anything else | `#f4569d` | `#ff79c6` |

## Typography

| | |
|---|---|
| Body font | `'Rubik'`, then `'Glow Sans SC'`, then the system sans stack |
| Body size / weight | `18px` / `450` |
| Headings | Weight `600`; H1 `34px`, H2 `26px`, H3 `22px`, H4–H6 `18px` |
| Code font | `'OperatorMonoSSmLig-Book'`, then `PT Mono`, `Consolas`, `Monaco`, monospace |
| Tags | Code font, italic, `0.86rem`, weight `500` |
| Italic text | Rendered in the code font |

## Portable tokens

The theme scopes its variables to `.theme-dark` and Obsidian-only selectors, so `obsi-style.css` will not style another app by itself. This block restates the palette on `:root` with neutral names (the names are mine, the values are the theme's):

```css
:root {
  /* surfaces */
  --obsi-bg:            #100e17;
  --obsi-bg-deep:       #0d0b12;
  --obsi-bg-raised:     #191621;
  --obsi-border:        #101014;
  --obsi-border-subtle: rgba(14, 210, 247, 0.05);

  /* text */
  --obsi-text:          #bebebe;
  --obsi-text-heading:  #cbdbe5;
  --obsi-text-quote:    #bdbdbd;
  --obsi-text-link:     #6bcafb;
  --obsi-text-soft:     #7aa2f7;
  --obsi-text-bright:   #45aaff;
  --obsi-text-italic:   #bb9af7;
  --obsi-text-bold:     linear-gradient(62deg, #87c2fd 0%, #dcb9fc 100%);

  /* accents */
  --obsi-accent:        #0fb6d6;
  --obsi-accent-bright: #0ed2f7;
  --obsi-accent-light:  #3dd7fb;
  --obsi-accent-80:     rgba(14, 210, 247, 0.8);
  --obsi-accent-55:     rgba(14, 210, 247, 0.55);
  --obsi-accent-50:     rgba(14, 210, 247, 0.5);
  --obsi-accent-25:     rgba(14, 210, 247, 0.25);
  --obsi-accent-15:     rgba(14, 210, 247, 0.15);
  --obsi-pink:          #f4569d;
  --obsi-pink-55:       rgba(244, 86, 157, 0.55);
  --obsi-pink-25:       rgba(244, 86, 157, 0.25);
  --obsi-mark:          #263d92;

  /* tag colours */
  --obsi-tag-red:       #be2e5e;
  --obsi-tag-purple:    #4d3ca6;
  --obsi-tag-green:     #17b978;
  --obsi-tag-blue:      #005792;
  --obsi-tag-coral:     #f95959;
  --obsi-tag-yellow:    #ffc93c;

  /* syntax (Dracula) */
  --obsi-code-bg:       #191621;
  --obsi-code-text:     #cccccc;
  --obsi-code-comment:  #6272a4;
  --obsi-code-string:   #f1fa8c;
  --obsi-code-number:   #bd93f9;
  --obsi-code-keyword:  #ff79c6;
  --obsi-code-function: #50fa7b;
  --obsi-code-type:     #ffb86c;
  --obsi-code-property: #66d9ef;
  --obsi-code-operator: #8be9fd;

  /* type */
  --obsi-font-body:     'Rubik', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;
  --obsi-font-mono:     'OperatorMonoSSmLig-Book', 'PT Mono', Consolas, Monaco, monospace;
  --obsi-font-size:     18px;
  --obsi-font-weight:   450;
}
```

## Things that can make the app look different from this file

- **Obsidian defaults.** Any variable the theme leaves alone comes from Obsidian's built-in dark theme.
- **Code Styler plugin** is enabled (its "Default" theme is selected) and restyles code blocks, so the code colours on screen may not be the Dracula set above.
- **Colored Tags plugin** is enabled (palette `adaptive-soft`) and assigns its own colours to tags, so the tag colours on screen may not be the theme's.
- **File Color plugin** colours items in the file explorer from its own palette: `#e25050`, `#6fcea1`, `#ab7ec4`, `#4691e2`, `#ffae00`, `#1fbd00`, `#df2020`, `#a947d7`, `#1d5bbf`, `#b97b41`, `#65c153`, `#ffffff`, `#737373`.
- **Fonts.** If Rubik or Operator Mono are not installed, Obsidian falls back to the next font in each stack.
- **Unused light theme.** The CSS contains a commented-out `.theme-light` block (lines 19–44); it is not active.
