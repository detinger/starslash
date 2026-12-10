import Foundation
import Testing
@testable import StarSlashCore

@Suite struct CitationsTests {
    typealias C = Citations

    @Test func bibTeXEntries() {
        let bib = #"""
        % A comment with an @ sign: someone@example.com
        @string{acm = "ACM Press"}
        @preamble{"\newcommand{\noop}[1]{}"}

        @article{smith2020,
          author    = {Smith, John and Doe, Jane},
          title     = {A {Study} of \v{C}akavian --- and {\'S}tokavian},
          journal   = acm # " Journal",
          year      = 2020,
          note      = {Contact: smith@example.com}
        }

        @Book( horvat_2019 ,
          editor = "Horvat, Ana",
          title = "Ure{\dj}ivanje tekstova",
          date = {2019-05-03},
        )

        @misc{who2021, author = {{World Health Organization}}, title = {Report}, year = {2021}}
        @inproceedings{many, author = {A. Ková\v{c} and B. Bar and C. Baz}, title = {X}, year = {1999}}
        @comment{@article{hidden, title = {Not an entry}}}
        @article{damaged, title = {Never closed
        @article{after, author = {Jean de la Fontaine}, title = {Fables}, year = 1668}
        """#
        let entries = C.bibTeXEntries(in: bib)
        #expect(entries.map(\.key) == ["smith2020", "horvat_2019", "who2021", "many", "after"])
        guard entries.count == 5 else { return }
        #expect(entries[0] == C.Entry(key: "smith2020", authors: "Smith & Doe", year: "2020", title: "A Study of Čakavian — and Śtokavian", line: 5))
        #expect(entries[1] == C.Entry(key: "horvat_2019", authors: "Horvat", year: "2019", title: "Uređivanje tekstova", line: 13))
        #expect(entries[2].authors == "World Health Organization")
        #expect(entries[3].authors == "Kováč et al.")
        #expect(entries[4].authors == "Fontaine")
        #expect(entries.map(\.line) == [5, 13, 19, 20, 23])
    }

    @Test func latexToText() {
        #expect(C.latexToText(#"\"{o}\"a {\ss} \o{} \l{} \'{\i} \L x"#) == "öä ß ø ł í Łx")
        #expect(C.latexToText(#"\emph{Big} \& small~text, pp.~1--2"#) == "Big & small text, pp. 1–2")
        #expect(C.latexToText("Line\n  break") == "Line break")
    }

    @Test func cslJSONEntries() {
        let json = #"""
        [{"id": "doe2018", "type": "book", "title": "Notes",
          "author": [{"family": "Doe", "given": "J."}, {"literal": "Org"}, {"family": "Roe"}],
          "issued": {"date-parts": [[2018, 4]]}},
         {"id": "raw", "title": "Raw date", "editor": [{"family": "Ed"}], "issued": {"raw": "circa 1901"}},
         {"title": "No id"}]
        """#
        let entries = C.cslJSONEntries(in: Data(json.utf8))
        #expect(entries == [
            C.Entry(key: "doe2018", authors: "Doe et al.", year: "2018", title: "Notes"),
            C.Entry(key: "raw", authors: "Ed", year: "1901", title: "Raw date"),
        ])
    }

    @Test func cslYAMLEntries() {
        let yaml = """
        title: The document
        references:
        - id: knuth1984
          type: book
          author:
            - family: Knuth
              given: Donald
          title: "Literate Programming"
          issued:
            - year: 1984
          translator:
            - family: Nobody
        - id: two
          editor:
          - family: First
          author:
          - family: Real
          - literal: Org
          issued: 2001-02
        """
        let entries = C.cslYAMLEntries(in: yaml)
        #expect(entries == [
            C.Entry(key: "knuth1984", authors: "Knuth", year: "1984", title: "Literate Programming", line: 3),
            C.Entry(key: "two", authors: "Real & Org", year: "2001", title: "", line: 13),
        ])
    }

    @Test func keyContext() {
        #expect(C.keyContext(beforeCaret: "As [@") == C.KeyContext(start: 5, partial: ""))
        #expect(C.keyContext(beforeCaret: "As [see @smi") == C.KeyContext(start: 9, partial: "smi"))
        #expect(C.keyContext(beforeCaret: "[-@doe") == C.KeyContext(start: 3, partial: "doe"))
        #expect(C.keyContext(beforeCaret: "[@a; @b:c.d") == C.KeyContext(start: 6, partial: "b:c.d"))
        #expect(C.keyContext(beforeCaret: "@start") == C.KeyContext(start: 1, partial: "start"))
        #expect(C.keyContext(beforeCaret: "Čak @Čak") == C.KeyContext(start: 5, partial: "Čak"))
        // E-mail addresses, keys that start with punctuation, and no "@".
        #expect(C.keyContext(beforeCaret: "mail me@exa") == nil)
        #expect(C.keyContext(beforeCaret: "[@-x") == nil)
        #expect(C.keyContext(beforeCaret: "[smith") == nil)
        #expect(C.keyContext(beforeCaret: "(@) example") == nil)
        // As Pandoc reads citations: after punctuation, not after a letter, digit, "." or "\\".
        #expect(C.keyContext(beforeCaret: "(@sm") == C.KeyContext(start: 2, partial: "sm"))
        #expect(C.keyContext(beforeCaret: "\"@sm") == C.KeyContext(start: 2, partial: "sm"))
        #expect(C.keyContext(beforeCaret: "x.@a") == nil)
        #expect(C.keyContext(beforeCaret: "50%@a") == C.KeyContext(start: 4, partial: "a"))
        #expect(C.keyContext(beforeCaret: "\\@a") == nil)
        #expect(C.keyContext(beforeCaret: "ž@a") == nil)
    }

    @Test func uses() {
        let text = """
        ---
        author: me@example.com
        note: "@notACitation"
        ---

        As [@smith2020, p. 3] and @doe:2019. show; see [-@a_b; @c-d].
        Not: me@x.org, <https://x.com/@user>, `@code`, (@) example, x.@dot, \\@esc, [l](https://x.com/@inlink).
        As Pandoc reads them: ("@quoted", *@em*, x/@slash.), 50%@pct and https://x.com/@user
        ```
        @fenced
        ```
        Čak @Čakavac
        (@example) A numbered example, not a citation.
        """
        let uses = C.uses(in: text)
        #expect(uses.map(\.key) == ["smith2020", "doe:2019", "a_b", "c-d", "quoted", "em", "slash", "pct", "user", "Čakavac"])
        #expect(uses.map(\.line) == [6, 6, 6, 6, 8, 8, 8, 8, 8, 12])
        let first = uses[0]
        #expect(first.column == 5 && first.length == 10)
        let line = (text.components(separatedBy: "\n")[5] as NSString)
        #expect(line.substring(with: NSRange(location: uses[1].column - 1, length: uses[1].length)) == "@doe:2019")
    }

    @Test func keyAtOffset() {
        let text = "See [@smith2020, p. 3]; mail me@x.org\nnext" as NSString
        #expect(C.key(at: 5, in: text) == "smith2020")   // on the "@"
        #expect(C.key(at: 14, in: text) == "smith2020")  // last character
        #expect(C.key(at: 15, in: text) == nil)          // the comma
        #expect(C.key(at: 31, in: text) == nil)          // e-mail
        #expect(C.key(at: text.length, in: text) == nil)
        #expect(C.key(at: 2, in: "`@code`" as NSString) == nil)
    }

    @Test func searchPattern() throws {
        let regex = try NSRegularExpression(pattern: C.searchPattern(for: "smith.2020"))
        let text = "[@smith.2020] @smith.2020. @smith.2020a @smith.2020:x @smithx2020 @smith.2020;"
        let found = regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range.location)
        #expect(found == [1, 14, 66])
    }

    @Test func windowsLineEndingsAndByteOrderMark() {
        let yaml = "\u{FEFF}- id: first\r\n  title: One\r\n- id: second\r\n  title: Two\r\n"
        #expect(C.entries(in: Data(yaml.utf8), format: .cslYAML).map(\.key) == ["first", "second"])
        let bib = "\u{FEFF}@article{a,\r\n  title = {A long\r\n title here},\r\n  year = 2020\r\n}\r\n@book{b, title={B}}\r\n"
        let entries = C.entries(in: Data(bib.utf8), format: .bibtex)
        #expect(entries.map(\.key) == ["a", "b"])
        #expect(entries.first?.title == "A long title here")
        #expect(entries.map(\.line) == [1, 6])
    }

    @Test func aLineStartingWithAtInsideAValue() {
        let bib = "@misc{a,\n  abstract = {Follow us\n@lab_news for updates},\n  note = \"See\n@home page\",\n  title = {Kept}\n}\n@misc{b, title = {Next}}\n"
        #expect(C.bibTeXEntries(in: bib).map(\.key) == ["a", "b"])
        #expect(C.bibTeXEntries(in: bib).first?.title == "Kept")
    }

    @Test func deeplyNestedAccentsDoNotRecurseDeeply() {
        let nested = String(repeating: "\\'{", count: 5000) + "e" + String(repeating: "}", count: 5000)
        #expect(C.latexToText(nested).hasSuffix("e"))
        #expect(C.latexToText("\\'{\\'{e}}") == "é\u{301}".precomposedStringWithCanonicalMapping)
    }

    @Test func referencesBlockAlone() throws {
        let fm = try #require(FrontMatter.split("---\nreferences:\n- id: a\n  author:\n  - family: X\ntitle: My Paper\nauthor: Me\n---\n").0)
        let block = try #require(fm.block(for: "references"))
        #expect(C.cslYAMLEntries(in: block) == [C.Entry(key: "a", authors: "X", line: 2)])
        #expect(block.components(separatedBy: "\n").count == fm.raw.components(separatedBy: "\n").count)
        #expect(fm.block(for: "missing") == nil)
        #expect(fm.properties.first { $0.key == "references" }?.value == "1 entry")
    }

    @Test func frontMatterProperties() {
        let fm = FrontMatter.split("---\ntitle: Rad\nauthor:\n  - Ana\n  - Ivo\nbibliography: [a.bib, b.bib]\ntitle: Again\n---\n").0
        #expect(fm?.properties.map { "\($0.key)=\($0.value)" } == ["title=Rad", "author=Ana, Ivo", "bibliography=[a.bib, b.bib]"])
        #expect(fm?.line(of: "author") == 3)
        #expect(fm?.line(of: "bibliography") == 6)
        #expect(fm?.line(of: "missing") == nil)
    }

    @Test func completions() {
        let entries = [
            C.Entry(key: "smith2020", authors: "Smith & Doe", year: "2020", title: "A Study"),
            C.Entry(key: "doe2019", authors: "Doe", year: "2019", title: "Čakavian dialects"),
            C.Entry(key: "smith2020", authors: "Duplicate", year: "", title: ""),
            C.Entry(key: "bare"),
        ]
        let completions = C.Completions(entries)
        #expect(completions.count == 3)
        #expect(completions.completions(for: "") == ["bare", "doe2019  Doe 2019 · Čakavian dialects", "smith2020  Smith & Doe 2020 · A Study"])
        #expect(completions.completions(for: "smi").first.map(C.key(fromCompletion:)) == "smith2020")
        #expect(completions.completions(for: "cakav").first.map(C.key(fromCompletion:)) == "doe2019")
        #expect(C.key(fromCompletion: "doe2019  Doe 2019 · Čakavian") == "doe2019")
    }

    @Test func bibliographyFromFrontMatter() {
        let folder = URL(fileURLWithPath: "/w/paper")
        func files(_ yaml: String) -> [String] {
            C.bibliographyFiles(in: FrontMatter.split("---\n\(yaml)\n---\n\nText").0, documentFolder: folder).map(\.path)
        }
        #expect(files("bibliography: refs.bib") == ["/w/paper/refs.bib"])
        #expect(files("bibliography: \"../shared/My Library.bib\" # comment") == ["/w/shared/My Library.bib"])
        #expect(files("bibliography: [a.bib, '/abs/b.json']") == ["/w/paper/a.bib", "/abs/b.json"])
        #expect(files("title: X\nbibliography:\n  - a.bib\n  # note\n  - b.yaml\nlang: hr") == ["/w/paper/a.bib", "/w/paper/b.yaml"])
        #expect(files("bibliography:\n- a.bib\n- b.bib\nlang: hr") == ["/w/paper/a.bib", "/w/paper/b.bib"])
        #expect(files("title: No bibliography") == [])
        #expect(files("bibliography: \"refs #1.bib\" # comment") == ["/w/paper/refs #1.bib"])
        #expect(files("bibliography: [https://example.org/remote.bib, a.bib]") == ["/w/paper/a.bib"])
        #expect(C.bibliographyFiles(in: nil, documentFolder: folder) == [])
        // YAML's escapes in quoted values.
        #expect(files("bibliography: 'it''s.bib'") == ["/w/paper/it's.bib"])
        #expect(files(#"bibliography: "x\"y.bib""#) == [#"/w/paper/x"y.bib"#])
        #expect(files(#"bibliography: "članci.bib""#) == ["/w/paper/članci.bib"])
        #expect(files(#"bibliography: ['a, b.bib', "c].bib", d.bib]"#) == ["/w/paper/a, b.bib", "/w/paper/c].bib", "/w/paper/d.bib"])
        #expect(files("bibliography:\n  - 'it''s.bib'\n  - b.bib # comment") == ["/w/paper/it's.bib", "/w/paper/b.bib"])
    }

    /// Each case as Pandoc 3.14 reads it (`pandoc -t json`, the Cite ids).
    @Test func usesAgreeWithPandoc() {
        let cases: [(String, [String])] = [
            ("*x*@doe99", []), ("**x**@doe99", []), ("_x_@doe99", []), ("(*x*@doe99)", []),
            ("x*@doe99", ["doe99"]), ("*x* @doe99", ["doe99"]),
            (#"<span title="@doe99">t</span>"#, []), ("a <b>@doe99</b> c", ["doe99"]), ("x <@doe99> y", ["doe99"]),
            ("2 < 3 and @doe99 > 1", ["doe99"]),
            (#"$\mathbf{x}@W$"#, []), ("$a @doe99$", []), ("it costs $5 and @doe99 says $10", ["doe99"]),
            ("$ a @doe99 $", ["doe99"]), ("$a$@doe99", ["doe99"]), ("$$\na @x\n$$", []),
            ("<!-- TODO @doe99 -->", []), ("a <!-- @x --> b @y", ["y"]), ("<!--\n@x\n--> @y", ["y"]),
            ("cafe\u{301}@doe99", ["doe99"]), ("café@doe99", []), ("čovjek@x", []), ("@e\u{301}x", ["e"]),
            (#"\\@doe99"#, ["doe99"]), (#"\.@doe99"#, ["doe99"]), ("...@doe99", ["doe99"]), ("a...@doe99", ["doe99"]),
            ("x.@doe99", []), (#"x\@doe99"#, []), (#"\@doe99"#, []), ("e-mail me@doe99.com", []), ("@doe99's", ["doe99"]),
            ("[x]: <u> \"t @doe99\"\n\ntext", []), ("[^1]: A note citing @doe99.", ["doe99"]),
            ("(@good) An example.\n\nAs (@good) shows and @good too.", []),
            ("@good. An example.\n\nAs (@good) shows.", []), ("@good) An example.\n\nText @bad.", ["bad"]),
            ("text\n\n    @doe99 code", []), ("- item\n\n    @doe99 cont", ["doe99"]),
            ("text\n    @doe99 lazy", ["doe99"]), ("Term\n\n:   Definition\n\n    @doe99 more", ["doe99"]),
            // Dollars in code are not math, and $$ does not run past a blank line.
            ("Use `$HOME` (see @smith) and `$PATH`.", ["smith"]),
            ("```sh\necho $$\n```\n\nSee @smith.\n\n```sh\nkill $$\n```", ["smith"]),
            ("Price $$ a\n\nSee @smith.\n\nAnd $$ again.", ["smith"]),
            ("<pre>\n@a\n</pre>\n\nAfter @b.", ["b"]),
            ("Write `$$` to open display math, as @knuth1984 explains, and `$$` to close it.", ["knuth1984"]),
            ("Type `<!--`, then @a, and `-->`.", ["a"]), ("Type `<pre>`, then @a, and `</pre>`.", ["a"]),
            // Indented code inside list items and block quotes.
            ("- item\n\n      @x code", []), ("1. item\n\n       @x code", []), ("1. item\n\n      @x cont", ["x"]),
            ("> q @q\n>\n>     code @nq", ["q"]), ("> q @q\n>     lazy @l", ["q", "l"]), (">     code @nq", []),
            ("- a\n\n  - b\n\n        @x code", []), ("- a\n\n  - b\n\n      @x", ["x"]), ("- a\n\npara\n\n    @x code", []),
            ("-   item\n\n        @x", []), ("- item\n\n\t\t@x", []), ("> - item\n>\n>       @x", []), ("> - item\n>\n>     @x", ["x"]),
            ("- item\n\n  > q\n  >\n  >     @x", []), ("text\n\n> q\n\n    @x", []), ("- a\n\n      @x\n\n  @y", ["y"]),
            ("- a\n\n      @x\n  @y", ["y"]), ("10. a\n\n        @x", []), ("10. a\n\n       @x", ["x"]),
            (">q\n>\n>    @x", ["x"]), ("- a\n- b\n\n      @x", []), ("- a\n\n      @x\n\n      @z", []),
            ("> (@ex) An example.\n>\n> See (@ex) and @y.", ["y"]),
            ("- item\n\n> quote\n\n    @b", []), ("- item\n\n  > quote\n\n    @b", ["b"]),
            // `>` after a paragraph's line continues it; after code or a heading it starts a quote.
            ("- a @k0\n>\n>     g @k2", ["k0", "k2"]), ("        e @k0\n>       h @k1", []), ("# H\n>     @z", []),
            ("text\n---\n>     @w", []), ("> q\n>\n    @x", ["x"]), ("> q\n>\n\n    @y", []), ("    c\n>\n    @u", ["u"]),
            // A list cannot interrupt a paragraph.
            ("text @k0\n  - n @k1\n\n    c @k5", ["k0", "k1"]), ("- a\n  - b\n\n      @x", ["x"]),
            // A line after a quote's line is more of the quote, without its indentation.
            (">     g @k0\n1. b @k1\n\n    c @k3", ["k1"]), (">\n- a @k1\n10. t @k2\n  > r @k3\n\n      d @k5", ["k1", "k2", "k3"]),
            ("> (@q) Example.\n(@r) Lazy.\n\nSee @q, @r and @s.", ["s"]),
            ("> - m @k2\n\n>     g @k4", ["k2"]),
            ("text @a\r\n\r\n    @x code\r\n\r\n- item\r\n\r\n      @y code\r\n", ["a"]),
            // Code right after a heading or a rule; `===` under nothing is text.
            ("# H @k0\n      d @k1\ntext @k2", ["k0", "k2"]), ("***\n    @x", []), ("===\n>       h @k1", ["k1"]),
            ("* s @k0\n# H @k1\n>       h @k2", ["k0", "k1", "k2"]), ("text\n***\n    @x", ["x"]), ("a\nb\n---\n    @x", ["x"]),
            // A definition follows its term.
            (":   def @k0\n\n    c @k2", ["k0"]), ("Term\n:   def\n\n    @x", ["x"]),
            ("1. b @k0\n:   def @k2\n\n    t @k5", ["k0", "k2"]), ("q @k0\n:   def @k1\n:   def @k3\n\n      h @k6", ["k0", "k1", "k3", "k6"]),
            ("10. t @k0\n:   def @k2\n:   def @k3\n\n\tt @k5", ["k0", "k2", "k3", "k5"]),
            (">     g @k0\n* s @k1\n\n:   def @k3\n\n    c @k5", ["k1", "k3"]), ("- a\n\n:   def\n\n    @x", []),
            ("Term\n\n:   def\n\n    @x", ["x"]),
            // A tab after the marker reaches the next multiple of 4; example items keep 4-space lines.
            ("1.\tFirst @a\n\n\tMore @b", ["a", "b"]), ("-\tFirst @a\n\n\tMore @b\n\n\t    code @c", ["a", "b"]),
            ("* \tx @a\n\n    p @b\n\n        c @c", ["a", "b"]), ("-    four @a\n\n    para @b", ["a"]),
            ("(@good) Example @a\n\n    Comment @b\n\n        code @c", ["a", "b"]),
            // Fenced code in quotes and deep in list items, when closed.
            ("> ```\n> @x\n> ```\n\nAfter @y.", ["y"]), ("> ```\n> @x\n\nAfter @y.", ["x", "y"]),
            ("1.  item\n\n    ```\n    @x\n    ```\n\n    after @y", ["y"]), ("> ```\n@x\n> ```\n@z", ["z"]),
            ("> ~~~~\n> @x\n> ~~~\n> @w\n> ~~~~\n> @z", ["z"]),
            // Well-formed Roman numerals start list items (mix. too), other words do not.
            ("ii. item @a\n\n    more @b", ["a", "b"]), ("iv) item @a\n\n    more @b", ["a", "b"]),
            ("mix. foo @a\n\n    more @b", ["a"]), ("mix. w @a\n\n      d @b", ["a", "b"]), ("dim. w @a\n\n      d @b", ["a"]), ("vi. foo @a\n\n        code @b", ["a"]), ("XII. foo @a\n\n     more @b", ["a", "b"]),
            // A footnote's later paragraphs.
            ("[^1]: Note @a.\n\n    Second @b.\n\n        code @c\n\nText[^1].", ["a", "b"]),
            ("text @a\n[^1]: note @b\n\n    more @c\n\nRef[^1].", ["a", "b"]), ("[^1]: Note @a.\n\n\tTab @b.\n\nText[^1].", ["a", "b"]),
            ("- item\n\n  [^1]: Note @a.\n\n      more @b\n\nText[^1].", ["a", "b"]),
            ("  [^1]: in @a\n\n\tt @b\n\nRef[^1].", ["a", "b"]), ("- a @a\n  [^1]: in @b\n\n      d @c\n\nRef[^1].", ["a", "b"]), ("(@g) x @a\n\n        @c", ["a"]),
        ]
        for (text, keys) in cases {
            #expect(C.uses(in: text).map(\.key) == keys, "\(text)")
        }
        #expect(C.keyContext(beforeCaret: "cafe\u{301}@do")?.partial == "do")
        #expect(C.keyContext(beforeCaret: "...@do")?.partial == "do")
        #expect(C.keyContext(beforeCaret: "x.@do") == nil)
    }

    @Test func usesCiteproc() {
        func uses(_ yaml: String) -> Bool { C.usesCiteproc(FrontMatter.split("---\n\(yaml)\n---\n").0) }
        #expect(uses("bibliography: refs.bib"))
        #expect(uses("references:\n- id: a"))
        #expect(!uses("bibliography: refs.bib\nciteproc: false"))
        #expect(!uses("title: Plain"))
        #expect(!C.usesCiteproc(nil))
    }

    @Test func remoteResources() {
        func remote(_ yaml: String) -> [String] { C.remoteResources(in: FrontMatter.split("---\n\(yaml)\n---\n").0) }
        #expect(remote("bibliography: refs.bib\ncsl: http://127.0.0.1:8765/style.csl") == ["http://127.0.0.1:8765/style.csl"])
        #expect(remote("bibliography:\n- a.bib\n- HTTPS://x.org/b.bib\ncitation-abbreviations: ftp://x/abbr.json")
                == ["HTTPS://x.org/b.bib", "ftp://x/abbr.json"])
        #expect(remote("bibliography: refs.bib\ncsl: styles/apa.csl\ntitle: https://not.checked") == [])
        #expect(remote("csl: C:/styles/apa.csl\nbibliography: file:///w/refs.bib") == [])
        #expect(remote("csl: data:text/plain,x") == [])
    }
}
