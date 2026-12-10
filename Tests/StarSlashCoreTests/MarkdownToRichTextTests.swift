import Foundation
import Testing
@testable import StarSlashCore

@Suite struct MarkdownToRichTextTests {
    static let hasPandoc = ExecutableLocator.find("pandoc") != nil
    typealias R = MarkdownToRichText

    @Test func sourceCarriesTheFrontMatter() {
        let document = "---\nbibliography: refs.bib\nlang: hr\n---\n\nPrvi [@a].\n\nDrugi."
        #expect(R.source(selection: "Drugi.", document: document) == "---\nbibliography: refs.bib\nlang: hr\n---\n\nDrugi.")
        #expect(R.source(selection: document, document: document) == document)
        #expect(R.source(selection: "Text", document: "No front matter") == "Text")
        // A selection that starts with a rule still gets the front matter; empty front matter is left out.
        #expect(R.source(selection: "---\n\nDrugi.", document: document) == "---\nbibliography: refs.bib\nlang: hr\n---\n\n---\n\nDrugi.")
        #expect(R.source(selection: "Text", document: "---\n---\n\nText") == "Text")
        // A rule, a line and a rule: Pandoc reads a table, not front matter.
        #expect(R.source(selection: "---\nA Heading\n---\nText [@a]", document: document)
                == "---\nbibliography: refs.bib\nlang: hr\n---\n\n---\nA Heading\n---\nText [@a]")
    }

    @Test func argumentsFetchNothing() {
        let args = R.arguments(citeproc: true)
        #expect(args.contains("--math-method=mathml") && args.last == "--citeproc")
        #expect(!args.contains { $0.contains("embed") })
        #expect(!R.arguments(citeproc: false).contains("--citeproc"))
    }

    @Test func imageSourcesBecomeFileURLs() {
        let folder = URL(fileURLWithPath: "/w/paper", isDirectory: true)
        let html = #"<img src="images/slika%201.png" alt="a"><img alt="b" src="https://x.org/i.png"><img src="data:image/png;base64,AA"><img src="../a&amp;b.png">"#
        #expect(R.absoluteImageSources(in: html, folder: folder) ==
            #"<img src="file:///w/paper/images/slika%201.png" alt="a"><img alt="b" src="https://x.org/i.png"><img src="data:image/png;base64,AA"><img src="file:///w/a&amp;b.png">"#)
    }

    @Test(.enabled(if: hasPandoc)) func convertsWithCitationsAndMath() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rich-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("@book{smith2020, author = {Smith, John}, title = {Knjiga}, year = 2020}".utf8)
            .write(to: dir.appendingPathComponent("refs.bib"))
        let document = "---\nbibliography: refs.bib\nlang: hr\n---\n\nUvod.\n\nTekst $x^2$ [@smith2020].\n"
        let markdown = R.source(selection: "Tekst $x^2$ [@smith2020].", document: document)
        let html = try await R.convert(markdown, documentURL: dir.appendingPathComponent("rad.md")).html
        #expect(html.contains("<math"))
        #expect(html.contains("Smith 2020"))
        #expect(html.contains("csl-entry"))
        #expect(!html.contains("Uvod"))
    }
}
