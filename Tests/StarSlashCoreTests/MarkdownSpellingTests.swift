import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownSpellingTests {
    /// Whether the word `word` (its first occurrence after `after`) would be left unmarked.
    func exempt(_ word: String, in text: String, after: String = "", frontMatter: Bool = false) -> Bool {
        let ns = text as NSString
        let start = after.isEmpty ? 0 : NSMaxRange(ns.range(of: after))
        let range = ns.range(of: word, range: NSRange(location: start, length: ns.length - start))
        precondition(range.location != NSNotFound, "\(word) not in text")
        return MarkdownSpelling.isExempt(range, in: ns, inFrontMatter: frontMatter)
    }

    @Test func notProse() {
        #expect(exempt("qwfp", in: "Run `qwfp --x` now"))
        #expect(exempt("slika", in: "![Opis](images/slika-1.png)"))
        #expect(exempt("zxcv", in: "See <https://example.org/zxcv> and"))
        #expect(exempt("asdf", in: "Visit https://example.org/asdf?q=1."))
        #expect(exempt("ime", in: "Pišite na ime.prezime@unipu.example ili"))
        #expect(exempt("smith", in: "As [@smith2020; -@doejr]"))
        #expect(exempt("notee", in: "Text[^notee] more"))
        #expect(exempt("frac", in: "Formula $\\frac{a}{b}$ here"))
        #expect(exempt("hatc", in: "Inline $hatc_{k,t}$ math"))
        #expect(exempt("frac", in: "    \\frac{1}{2}"))
        #expect(exempt("classe", in: "<span class=\"classe\">x</span>"))
        #expect(exempt("nbsp", in: "a&nbsp;b"))
        #expect(exempt("uvodd", in: "# Uvod {#uvodd .unnumbered}"))
        #expect(exempt("refz", in: "[1]: https://x.org/refz \"Title\""))
    }

    @Test func prose() {
        #expect(!exempt("Opsi", in: "![Opsi](images/a.png)"))
        #expect(!exempt("teskt", in: "Ovo je teskt s greškom."))
        #expect(!exempt("linkk", in: "[linkk](https://example.org)"))
        #expect(!exempt("mail", in: "mail me@x.org later"))
        #expect(!exempt("later", in: "mail me@x.org later"))
        #expect(!exempt("riječ", in: "Cijena $5 i riječ $6"))
    }

    @Test func frontMatter() {
        #expect(exempt("bibliography", in: "bibliography: refs.bib", frontMatter: true))
        #expect(exempt("refs", in: "bibliography: refs.bib", frontMatter: true))
        #expect(exempt("hr", in: "lang: hr", after: ":", frontMatter: true))
        #expect(exempt("gartnr", in: "mdx-style: gartnr", frontMatter: true))
        #expect(exempt("knjiznica", in: "  - knjiznica.bib", frontMatter: true))
        #expect(!exempt("Analza", in: "title: Analza plana", frontMatter: true))
        // Outside front matter the same line is prose.
        #expect(!exempt("gartnr", in: "mdx-style: gartnr"))
    }
}
