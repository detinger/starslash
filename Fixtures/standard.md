---
title: "Godišnje izvješće o digitalnoj transformaciji / Annual Digital Transformation Report"
subtitle: Standardni ispitni dokument StarSlash
author: Ana Horvat
date: 2026-12-08
lang: hr-HR
mdx-style: corporate
keywords: [markdown, pandoc, izvoz, export]
---

# Uvod / Introduction

Ovo je **standardni ispitni dokument** za StarSlash. Pokriva _sve_ konstrukcije koje
pregled (preview) i izvoz (Pandoc) moraju ispravno prikazati: naslove, tablice, kod,
matematiku, dijagrame, fusnote i slike. Hrvatska slova: č ć ž š đ, Č Ć Ž Š Đ.

This is the **standard fixture** for StarSlash. It is deliberately bilingual so that
spell checking, hyphenation and Unicode handling are exercised together.[^bilingual]
Emoji should survive every round trip: 🚀 🇭🇷 👩‍💻 ✅.

> **Napomena:** dokument je namjerno dugačak i raznolik. Mijenjajte ga oprezno — testovi
> provjeravaju naslove i redove (data-line) u pregledu.

## Ciljevi / Goals

1. Otvoriti postojeću mapu bez obveznog „trezora” (vault).
2. Uređivati i spremati običan Markdown — *bez gubitka sadržaja*.
3. Export to HTML, DOCX and PDF with ~~one~~ several **styles**.
   - Nested bullet in an ordered list.
   - Druga razina s `inline code`.

### Popis zadataka / Task list

- [x] Parser za pregled (swift-markdown)
- [x] Zaštita matematike (MathProtector)
- [ ] Usporedba s Pandocom (compatibility check)
- [ ] Inline live editing

## Tablice / Tables

| Kvartal | Prihod (EUR) | Rast | Napomena |
|:--------|-------------:|:----:|----------|
| Q1      |    1.250.000 |  4 % | Početak projekta |
| Q2      |    1.410.500 | 13 % | *Novi* kupci u Zagrebu i Splitu |
| Q3      |    1.389.000 | −2 % | Ljetna sezona |
| Q4      |    1.720.250 | 24 % | `export` modul isporučen |

Table: Kvartalni rezultati / Quarterly results.

| Left | Center | Right |
|:-----|:------:|------:|
| a    |   b    |     c |
| čćž  |  šđ   |    🚀 |

## Kod / Code

Inline code with dollars stays literal: `price=$5; total=$a+$b`.

```swift
import Foundation

struct Document {
    var title: String
    var words: Int

    func summary() -> String {
        "\(title): \(words) riječi" // "<b>not html</b>"
    }
}
```

```python
def prosjek(vrijednosti: list[float]) -> float:
    """Izračunaj prosjek (average)."""
    return sum(vrijednosti) / len(vrijednosti) if vrijednosti else 0.0

print(f"Prosjek: {prosjek([1.5, 2.5, 3.0]):.2f} €")
```

```bash
#!/usr/bin/env bash
set -euo pipefail
for f in "$HOME"/Dokumenti/*.md; do
  pandoc "$f" -o "${f%.md}.docx" && echo "Gotovo: $f"
done
```

```json
{ "naslov": "Izvješće", "stranice": 42, "jezik": "hr", "html": "<script>alert(1)</script>" }
```

```yaml
export:
  format: docx
  style: corporate
  toc: true
```

```sql
SELECT grad, COUNT(*) AS broj
FROM kupci
WHERE drzava = 'HR' AND prihod > 1000
GROUP BY grad;
```

    Indented code block (four spaces): x=$a; y=$b — dollars must stay literal.

## Matematika / Mathematics

Inline math: $a_1 + b_1 = c_1$, Euler $e^{i\pi} + 1 = 0$ i razlomak $\frac{1}{2}$.
Prices are not math: the book costs $5 and the pen $6. An escaped dollar: \$100.

Display math (multi-line):

$$
\int_0^1 x^2 \, dx = \frac{1}{3}
\qquad
\sum_{k=1}^{n} k = \frac{n(n+1)}{2}
$$

Paragraph immediately after display math, used to check `data-line` mapping.

$$E = mc^2$$

### Formula u naslovu $x^2$

Naslov iznad sadrži matematiku; identifikator treba biti `formula-u-naslovu-x2`.

## Dijagram / Diagram

```mermaid
flowchart LR
    A[Uređivač / Editor] -->|spremi| B(Disk)
    B --> C{Pandoc}
    C -->|HTML| D[Pregled]
    C -->|DOCX| E[Word]
    C -->|PDF| F[Ispis]
```

## Slike / Images

![Dijagram toka rada](images/diagram.svg "Tok rada")

![Šahovnica (PNG)](images/sahovnica.png)

## Poveznice / Links

- Apsolutna: [Pandoc User's Guide](https://pandoc.org/MANUAL.html)
- Relativna: [README ispitnih datoteka](README.md)
- Sidro: [natrag na uvod](#uvod-introduction)
- Autolink: <https://example.com/putanja?upit=čćž>
- E-mail: <ana.horvat@example.com>

## Citati / Blockquotes

> Prvi stupanj citata.
>
> > Drugi stupanj — *nested quote* with `code`.
>
> Povratak na prvi stupanj.

## Pandoc proširenja / Pandoc extensions

::: {.callout .callout-note}
**Napomena / Note.** This is a Pandoc fenced div. The preview shows the `:::` lines as text;
Pandoc export turns it into a `<div class="callout callout-note">`.
:::

Pojam
:   Definicija pojma (definition list — Pandoc only).

Fusnota u tekstu.[^napomena] Another footnote reference.[^2]

Line with a hard break\
and its continuation.

<!-- HTML komentar: ne smije se prikazati / must not be shown -->

## Uvod / Introduction

Duplicate heading: its identifier must be `uvod-introduction-1` in both preview and export.

---

## Zaključak / Conclusion

Kraj dokumenta. *The end.* 🎉

[^bilingual]: Croatian and English paragraphs alternate throughout the document.
[^napomena]: Fusnote podržava Pandoc; pregled ih prikazuje kao običan tekst.
[^2]: Numbered footnote label.
