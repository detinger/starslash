import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownPreviewRendererTests {
    private func html(_ markdown: String) -> String { MarkdownPreviewRenderer.render(markdown).html }

    /// The value of the first `data-line` attribute on the first element whose opening tag starts with `tagPrefix`.
    private func dataLine(_ html: String, _ tagPrefix: String) -> Int? {
        guard let start = html.range(of: tagPrefix) else { return nil }
        let tagEnd = html[start.lowerBound...].firstIndex(of: ">") ?? html.endIndex
        let tag = html[start.lowerBound..<tagEnd]
        guard let attr = tag.range(of: "data-line=\"") else { return nil }
        return Int(tag[attr.upperBound...].prefix { $0.isNumber })
    }

    /// Attribute identifiers for `](#` completion: in order, once, without the heading anchors.
    @Test func identifiersForLinkCompletion() {
        let rendered = MarkdownPreviewRenderer.render("# Uvod {#uvod}\n\n![G](g.png){#fig:graf}\n\n::: {#sec:a .note}\nx\n:::\n\n![H](h.png){#fig:graf}\n")
        #expect(rendered.identifiers == ["fig:graf", "sec:a"])
    }

    /// Pandoc's header attributes, checked against `pandoc -t html`.
    @Test func headingAttributes() {
        let rendered = MarkdownPreviewRenderer.render(
            "# Uvod {#uvod}\n\n# Tight{#tight}\n\n## Metode {#sec:metode .unnumbered}\n\n# Bez broja {-}\n\n"
            + "# Klasa {.cls key=\"a b\"}\n\n# Uvod\n\n# Not {attr}\n\n# Za {#č-ć}\n\nSetext {#setext}\n========\n")
        #expect(rendered.outline.map(\.title) == ["Uvod", "Tight", "Metode", "Bez broja", "Klasa", "Uvod", "Not {attr}", "Za", "Setext"])
        #expect(rendered.outline.map(\.anchor) == ["uvod", "tight", "sec:metode", "bez-broja", "klasa", "uvod-1", "not-attr", "č-ć", "setext"])
        #expect(rendered.html.contains(#"<h1 id="uvod" data-line="1">Uvod</h1>"#))
        #expect(rendered.html.contains(#">Klasa</h1>"#))
        #expect(rendered.html.contains(#">Not {attr}</h1>"#))
    }

    /// Pandoc's link attributes and implicit figures: the attribute block applies to the image or
    /// link instead of showing as text, and a lone captioned image is a figure.
    @Test func imageAndLinkAttributes() {
        let figure = html("![Graf *rasta*](g.png){#fig:g width=50%}\n")
        #expect(figure == #"<figure data-line="1" id="fig:g"><img src="g.png" alt="Graf rasta" style="width:50%"><figcaption>Graf <em>rasta</em></figcaption></figure>"# + "\n")
        #expect(html("![Cap](g.png)\n").contains("<figure data-line=\"1\"><img src=\"g.png\" alt=\"Cap\"><figcaption>Cap</figcaption></figure>"))
        // No caption, or not alone: an image in the text.
        #expect(html("![](g.png){width=300}\n") == #"<p data-line="1"><img src="g.png" alt="" width="300"></p>"# + "\n")
        #expect(html("Text ![i](i.png){width=2cm .wide} inline.\n")
                == #"<p data-line="1">Text <img src="i.png" alt="i" class="wide" style="width:2cm"> inline.</p>"# + "\n")
        #expect(html("A [link](x.md){#l .cls} here.\n") == #"<p data-line="1">A <a href="x.md" id="l" class="cls">link</a> here.</p>"# + "\n")
        // A width is only ever a length, never more CSS.
        #expect(!html(#"![i](i.png){width="1px;background:url(https://x.org/t.png)"} x"# + "\n").contains("url("))
        // Braces that are not attributes stay text.
        #expect(html("![i](i.png){not attributes} x\n").contains("{not attributes} x"))
        #expect(html("Set {#x} alone.\n").contains("Set {#x} alone."))
    }

    // MARK: Escaping and safety

    @Test func textIsEscaped() {
        let out = html("a < b & c > d")
        #expect(out.contains("a &lt; b &amp; c &gt; d"))
        // swift-markdown applies smart punctuation (as Pandoc's `smart` extension does).
        #expect(html("\"q\"").contains("\u{201C}q\u{201D}"))
        // Literal quotes in attributes are escaped.
        #expect(html("[a](x.md \"t \\\"q\\\"\")").contains("title=\"t &quot;q&quot;\""))
    }

    @Test func codeBlocksAreEscaped() {
        let out = html("```html\n<script>alert('x')</script>\n```")
        #expect(out.contains("<code class=\"language-html\">&lt;script&gt;alert('x')&lt;/script&gt;\n</code>"))
        #expect(!out.contains("<script>"))
        let inline = html("Use `<b>` & `<script>` here")
        #expect(inline.contains("<code>&lt;b&gt;</code> &amp; <code>&lt;script&gt;</code>"))
    }

    @Test func languageClassIsEscaped() {
        let out = html("```\"><x\ncode\n```")
        #expect(!out.contains("\"><x"))
    }

    @Test(arguments: [
        "[click](javascript:alert(1))",
        "[click](JavaScript:alert(1))",
        "[click](<java\tscript:alert(1)>)",
        "[click](&#106;avascript:alert(1))",
        "[click](vbscript:msgbox)",
        "[click](data:text/html;base64,PHNjcmlwdD4=)",
        "<javascript:alert(1)>",
        "[click][ref]\n\n[ref]: javascript:alert(1)",
    ])
    func dangerousLinksAreDropped(_ markdown: String) {
        let out = html(markdown)
        #expect(!out.contains("href"), "\(out)")
        #expect(!out.contains("<a"), "\(out)")
    }

    @Test func dangerousImageSourcesAreDropped() {
        let out = html("![alt text](javascript:alert(1))")
        #expect(!out.contains("<img"))
        #expect(out.contains("alt text"))
    }

    @Test func safeLinksAreKept() {
        let out = html("[a](https://example.com/?q=1&r=2) [b](mailto:x@y.hr) [c](docs/other.md#uvod) [d](#top) [e](../up.md \"Naslov\")")
        #expect(out.contains("<a href=\"https://example.com/?q=1&amp;r=2\">a</a>"))
        #expect(out.contains("<a href=\"mailto:x@y.hr\">b</a>"))
        #expect(out.contains("<a href=\"docs/other.md#uvod\">c</a>"))
        #expect(out.contains("<a href=\"#top\">d</a>"))
        #expect(out.contains("<a href=\"../up.md\" title=\"Naslov\">e</a>"))
    }

    @Test func relativeImages() {
        let out = html("![Logo *x*](images/logo.svg \"Naslov\")")
        #expect(out.contains("<img src=\"images/logo.svg\" alt=\"Logo x\" title=\"Naslov\">"))
        let math = html("![Graf $x^2$](images/graf.png)")
        #expect(math.contains("<img src=\"images/graf.png\" alt=\"Graf x^2\">"), "\(math)")
    }

    // MARK: Math

    @Test func mathSurvivesMarkdown() {
        let out = html("Inline $a_1 + b_1$ and *em*.\n\n$$\n\\frac{a}{b} < c\n$$")
        #expect(out.contains("<span class=\"math inline\">a_1 + b_1</span>"))
        #expect(!out.contains("<em>1 + b</em>"))
        #expect(out.contains("<em>em</em>"))
        #expect(out.contains("<span class=\"math display\">\n\\frac{a}{b} &lt; c\n</span>"))
        #expect(!out.contains("\u{E000}"))
    }

    @Test func dollarsThatAreNotMath() {
        let out = html("Prices: $5 and $6. Escaped: \\$x\\$.")
        #expect(out.contains("Prices: $5 and $6. Escaped: $x$."))
        #expect(!out.contains("class=\"math"))
    }

    @Test func mathInCodeStaysLiteral() {
        let fenced = html("```sh\nx=$a;y=$b\n```")
        #expect(fenced.contains("x=$a;y=$b"))
        let span = html("Run `x=$a;y=$b` now")
        #expect(span.contains("<code>x=$a;y=$b</code>"))
        let indented = html("Para\n\n    x=$a;y=$b\n")
        #expect(indented.contains("<pre data-line=\"3\"><code>x=$a;y=$b\n</code></pre>"), "\(indented)")
        let quoted = html("> ```\n> x=$a;y=$b\n> ```")
        #expect(quoted.contains("x=$a;y=$b"), "\(quoted)")
        #expect(!quoted.contains("class=\"math"))
        let nestedList = html("- item\n\n      x=$a;y=$b\n")
        #expect(nestedList.contains("<code>x=$a;y=$b\n</code>"), "\(nestedList)")
        let link = html("[t](https://example.com/$a$b \"$x$\")")
        #expect(link.contains("<a href=\"https://example.com/$a$b\" title=\"$x$\">t</a>"), "\(link)")
        let rawHTML = html("<abbr title=\"$x$\">X</abbr> and $y$")
        #expect(rawHTML.contains("<abbr title=\"$x$\">X</abbr> and <span class=\"math inline\">y</span>"), "\(rawHTML)")
        let htmlBlock = html("<div title=\"$a$\">\n$b$\n</div>")
        #expect(htmlBlock.contains("<div title=\"$a$\">\n<span class=\"math inline\">b</span>\n</div>"), "\(htmlBlock)")
    }

    @Test func mathInHeadingProducesPandocSlugAndReadableOutline() {
        let rendered = MarkdownPreviewRenderer.render("## Euler $e^{i\\pi}$ identitet")
        #expect(rendered.html.contains("id=\"euler-eipi-identitet\""), "\(rendered.html)")
        #expect(rendered.html.contains("<span class=\"math inline\">e^{i\\pi}</span>"))
        #expect(rendered.outline.first?.title == "Euler e^{i\\pi} identitet")
        #expect(rendered.outline.first?.anchor == "euler-eipi-identitet")
    }

    // MARK: Source line mapping

    @Test func dataLinesMatchSourceLines() {
        let source = """
        # Title

        Paragraph one
        continues here.

        - item
        - item 2

        > quote

        ```swift
        let x = 1
        ```

        | a | b |
        |---|---|
        | 1 | 2 |

        ---
        """
        let out = html(source)
        #expect(dataLine(out, "<h1") == 1)
        #expect(dataLine(out, "<p") == 3)
        #expect(dataLine(out, "<ul") == 6)
        #expect(dataLine(out, "<blockquote") == 9)
        #expect(dataLine(out, "<pre") == 11)
        #expect(dataLine(out, "<table") == 15)
        #expect(dataLine(out, "<hr") == 19)
    }

    @Test func dataLinesAccountForFrontMatterAndMultiLineMath() {
        let source = """
        ---
        title: Naslov
        mdx-style: corporate
        ---
        # Uvod

        $$
        a
        b
        $$

        Tekst $x
        y$ ovdje.

        ## Kraj
        """
        let rendered = MarkdownPreviewRenderer.render(source)
        let out = rendered.html
        #expect(dataLine(out, "<table class=\"front-matter\"") == 1)
        #expect(dataLine(out, "<h1") == 5)
        #expect(dataLine(out, "<h2") == 15)
        #expect(rendered.outline.map(\.line) == [5, 15])
        // Display-math paragraph starts at its opening $$, the next paragraph after the closing one.
        let paragraphs = out.components(separatedBy: "<p data-line=\"").dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }
        #expect(paragraphs == [7, 12])
    }

    // MARK: Blocks

    @Test func mermaidBecomesPreMermaid() {
        let out = html("Text\n\n```mermaid\ngraph TD\n  A-->B\n```")
        #expect(out.contains("<pre class=\"mermaid\" data-line=\"3\">graph TD\n  A--&gt;B\n</pre>"))
        #expect(!out.contains("language-mermaid"))
    }

    @Test func taskLists() {
        let out = html("- [x] done\n- [ ] todo\n\n- plain")
        #expect(out.contains("<ul class=\"task-list\""))
        #expect(out.contains("<input type=\"checkbox\" disabled checked> done"))
        #expect(out.contains("<input type=\"checkbox\" disabled> todo"))
    }

    /// A style's CSS right-aligns every last column; one of text is set left, as in the export.
    @Test func aLastColumnOfTextIsSetLeft() {
        let text = html("| Projekt | Ocjena |\n|---|---|\n| Oreški | Može se razmatrati kao prijava. |\n")
        #expect(text.contains("<th style=\"text-align:left\">Ocjena</th>"))
        #expect(text.contains("<td style=\"text-align:left\">Može se razmatrati kao prijava.</td>"))
        #expect(text.contains("<td>Oreški</td>"))
        let numbers = html("| Stavka | Iznos |\n|---|---|\n| Putovanja | 1.500 € |\n| Ostalo | — |\n")
        #expect(!numbers.contains("text-align"))
        // An alignment in the Markdown wins.
        let centred = html("| A | B |\n|---|:-:|\n| x | some words here |\n")
        #expect(centred.contains("<td style=\"text-align:center\">some words here</td>"))
    }

    @Test func numberCells() {
        #expect(NumberColumn.isNumber("1.500 €") == true)
        #expect(NumberColumn.isNumber("42,8 %") == true)
        #expect(NumberColumn.isNumber("12 kg") == true)
        #expect(NumberColumn.isNumber("Q3 2024") == true)
        #expect(NumberColumn.isNumber("ukupno 12") == false)
        #expect(NumberColumn.isNumber("Šuma") == false)
        #expect(NumberColumn.isNumber(" — ") == nil)
        #expect(NumberColumn.isNumber("") == nil)
        #expect(NumberColumn.holdsNumbers(["—", ""]) == false)
        #expect(NumberColumn.holdsNumbers(["7", "—"]) == true)
    }

    @Test func tablesWithAlignment() {
        let out = html("| L | C | R | N |\n|:--|:-:|--:|---|\n| 1 | 2 | 3 | 4 |")
        #expect(out.contains("<thead>\n<tr>\n<th style=\"text-align:left\">L</th>"))
        #expect(out.contains("<th style=\"text-align:center\">C</th>"))
        #expect(out.contains("<th style=\"text-align:right\">R</th>"))
        #expect(out.contains("<th>N</th>"))
        #expect(out.contains("<td style=\"text-align:center\">2</td>"))
        #expect(out.contains("<td>4</td>"))
    }

    @Test func orderedListStart() {
        let out = html("3. three\n4. four")
        #expect(out.contains("<ol start=\"3\""))
        #expect(out.contains("<li data-line=\"1\">three\n</li>"))
    }

    @Test func strikethroughEmphasisAndBreaks() {
        let out = html("~~old~~ **bold** *it*  \nnext")
        #expect(out.contains("<del>old</del> <strong>bold</strong> <em>it</em><br>\nnext"))
    }

    // MARK: Headings and outline

    @Test func pandocLikeSlugs() {
        let source = """
        # Hello World
        # Hello World
        # Hello World
        ## 1. Uvod u Čćžšđ
        ## C++ & Swift
        ## !!!
        ## ???
        ## Spaces   inside   here
        ## Dots.and_under-scores
        ## Emoji 🚀 heading
        ## `code` in heading
        """
        let anchors = MarkdownPreviewRenderer.render(source).outline.map(\.anchor)
        #expect(anchors == [
            "hello-world", "hello-world-1", "hello-world-2",
            "uvod-u-čćžšđ",
            "c-swift",
            "section", "section-1",
            "spaces-inside-here",
            "dots.and_under-scores",
            "emoji-heading",
            "code-in-heading",
        ])
    }

    @Test func outlineLevelsTitlesAndLines() {
        let rendered = MarkdownPreviewRenderer.render("# A\n\ntext\n\n## B *em*\n\n### C\n\nSetext\n======\n")
        #expect(rendered.outline.map(\.level) == [1, 2, 3, 1])
        #expect(rendered.outline.map(\.title) == ["A", "B em", "C", "Setext"])
        #expect(rendered.outline.map(\.line) == [1, 5, 7, 9])
        #expect(rendered.html.contains("<h2 id=\"b-em\" data-line=\"5\">B <em>em</em></h2>"))
    }

    // MARK: Front matter and statistics

    @Test func frontMatterTableIsEscaped() {
        let rendered = MarkdownPreviewRenderer.render("---\ntitle: <b>x</b>\nmdx-style: corporate\n---\nBody")
        #expect(rendered.frontMatter?.value(for: "mdx-style") == "corporate")
        #expect(rendered.html.hasPrefix("<table class=\"front-matter\" data-line=\"1\">"))
        #expect(rendered.html.contains("<th>title</th><td>&lt;b&gt;x&lt;/b&gt;</td>"))
        #expect(rendered.html.contains("<p data-line=\"5\">Body</p>"))
    }

    @Test func statistics() {
        let rendered = MarkdownPreviewRenderer.render("---\ntitle: not counted words here\n---\n# Naslov dokumenta\n\nOvo je kratki tekst, don't split. Čćž-đš 🚀\n")
        let stats = rendered.statistics
        // Naslov, dokumenta, Ovo, je, kratki, tekst, don't, split, Čćž-đš
        #expect(stats.words == 9)
        #expect(stats.headings == 1)
        #expect(stats.readingMinutes == 1)
        #expect(stats.characters == "# Naslov dokumenta\n\nOvo je kratki tekst, don't split. Čćž-đš 🚀\n".count)
        let empty = MarkdownPreviewRenderer.render("").statistics
        #expect(empty == DocumentStatistics(words: 0, characters: 0, headings: 0, readingMinutes: 0))
        let long = DocumentStatistics.compute(body: String(repeating: "riječ ", count: 1100)[...], headings: 0)
        #expect(long.words == 1100)
        #expect(long.readingMinutes == 5)
    }

    @Test func detailedStatistics() {
        let text = """
        ---
        title: Not counted
        ---
        # Uvod

        Jedan dva tri [@a; @b].

        ## Metoda

        Četiri pet.

        | A | B |
        |---|---|
        | x | y |

        # Zaključak

        ![Slika](s.png) šest
        """
        let rendered = MarkdownPreviewRenderer.render(text)
        #expect(rendered.outline.map(\.title) == ["Uvod", "Metoda", "Zaključak"])
        // Uvod: "Jedan dva tri a b" (5) + Metoda heading (1) + "Četiri pet" (2) + table (4) = 12.
        #expect(rendered.outline.map(\.words) == [12, 6, 4])
        let stats = rendered.statistics
        #expect(stats.tables == 1 && stats.images == 1 && stats.citations == 2)
        let body = FrontMatter.split(text).body
        #expect(stats.characters == body.count)
        #expect(stats.charactersWithoutSpaces == body.filter { !$0.isWhitespace }.count)
        #expect(DocumentStatistics.wordCount("Čćž-đš don't 🚀 x") == 3)
    }

    @Test func rawHTMLPassesThrough() {
        // Documented: the preview CSP, not the renderer, neutralises raw HTML.
        let out = html("<div class=\"note\">\n\nText\n\n</div>")
        #expect(out.contains("<div class=\"note\">"))
    }
}
